-- Craftseeker: trades loot counts with every other Craftseeker user: a hidden channel, the guild, the group, friends
local _, CS = ...
local Share = CS:NewModule("Share", "AceEvent-3.0", "AceTimer-3.0", "AceBucket-3.0")

local PREFIX = "Craftseeker"
local VERSION = "1"
local CHUNK = 200          -- addon messages carry 255 bytes; the rest is the header
local HELLO_EVERY = 900    -- announce our counts this often
local MAX_TIMES = 1000000  -- more corpses or tries than this in one record are made up
local MAX_SEEN = 300       -- the most times one install may have seen something in a zone
local MAX_PROVEN = 1000    -- proven recipes one install sends or we keep
local MAX_MISSES = 1000    -- sources one install tried and found nothing counted in, sent or kept
local MAX_FRIENDS = 10
local CHANNEL = "CraftseekerShare"
local REPLIES = 6          -- data replies per REPLY_WINDOW seconds, however many ask
local REPLY_WINDOW = 600
local PEERS_MAX = 8 * 1024 * 1024 -- bytes of memory all installs we keep may take: a few hundred players
local PEER_MAX = 3 * 1024 * 1024  -- and one of them: the longest text a real one sends takes less
local PEER_ROOM = 128 * 1024      -- bytes that must be free before a new one is asked for: nearly all take less
local PEER_SILENT = 7 * 86400     -- one that sent nothing new for this long may make room for a new one
-- Players without room for a whole copy are kept compact: the same data, as compressed text, about 4 KB each, so some
-- 2,600 fit. Updated daily as Drop Tables refreshes well-known mobs, or 15 s per copy held, so updates stay near 200 B/s
local LEAN_MAX = 10 * 1024 * 1024 -- bytes all compact copies may take: each read one holds some 50 KB of memory
local LEAN_ROOM = 16 * 1024       -- bytes that must be free before a new one is asked for
local LEAN_EVERY, LEAN_PER_COPY = 86400, 15
local leanCount = 0               -- compact copies held, at the last trim
local NEW_PER_SENDER = 3   -- installs a day one sender may bring that we've never seen
local incoming = {}        -- [install] = { stamp, n, parts = {}, at }
local INCOMING_TTL, INCOMING_MAX = 120, 20  -- unfinished transfers are dropped after this, and never more than this many
local asked = {}           -- [install] = stamp requested this session
local relayFetched = {}    -- [key] = { [stamp] = true }: relays that arrived this session, or how many came unreadable
Share.arriving = { queue = {}, stamps = {} } -- copies arrived and being read; stamps[key] = the newest of them
local UNREADABLE = 3       -- unreadable copies of one source and stamp before it is left alone for the session
local answered = {}        -- [sender] = GetTime() of our last data reply
local digested = {}        -- [install] = true once we sent them our digest this session
local roster, online      -- group members and online friends at the last look; nil until the first
local channelId, channelOk, pingToken
local replies = {}         -- GetTime() of recent data replies
local requests = {}        -- GetTime() of recent data requests
local REQUESTS = 3         -- data requests per minute: a busy channel answers with many hellos at once
local BROADCAST_EVERY = 1800 -- our data on the channel, for the opposite faction and other rulesets, at most this often
local lastBroadcast = -BROADCAST_EVERY
local greeted = {}         -- [install] = true once they heard our hello this session
local GREET_GAP = 300      -- our hello on the channel, answering the opposite faction, at most this often
local GREET_ECHO = 120     -- a direct hello this soon after our own broadcast is them answering it
local lastChannelHello, lastHello = -GREET_GAP, -GREET_ECHO
-- In a crowd on the channel only a few, by chance, answer a hello: everyone answering would send thousands of whispers
-- for one login, as multicast replies would if not scaled to the group's size (RTCP; Trickle, RFC 6206)
local ANSWERS = 12         -- players who greet each one heard, about: a newcomer sends its list to six and asks three a minute
local ASKERS = 24          -- and who ask them for their data: they answer six in ten minutes, the rest comes passed on
local CHANNEL_ANSWERS = 3  -- and who answer the opposite faction over the channel, where everyone hears each answer
local CROWD_FOR = 3600     -- seconds since their last hello that players of our faction still count as on the channel
local crowd, crowdSize, crowdAt = {}, 0, nil -- [install] = GetTime() of their last hello there
local CHANNEL_ASKED = 60   -- seconds an ask on the channel for someone's data serves everyone who hears it
local channelAsked = {}    -- [install] = GetTime() anyone last asked on the channel for their data
local addonVersion         -- this install's release, from the TOC
local newerSeen            -- a newer release someone runs, told once a session
-- What sharing heard and sent this session, for /cs status
local heard = { hellos = {}, installs = {}, opposite = {}, asked = {}, data = {}, replies = 0, broadcasts = 0,
    relayed = {}, relays = 0, digests = {}, elsewhere = {} }
local function Tally(t, key) t[key] = (t[key] or 0) + 1 end
local Deflate = LibStub("LibDeflate")

local function Enabled()
    return CS.data.settings.share
end

local function GroupType()
    if IsInRaid() then return "RAID" end
    if IsInGroup() then return "PARTY" end
end

local function Friends()
    local list, seen = {}, {}
    local count = C_FriendList.GetNumFriends() or 0
    for i = 1, CS.IsSecret(count) and 0 or count do
        local info = C_FriendList.GetFriendInfoByIndex(i)
        if info and not CS.IsSecret(info.name) and info.connected and info.name and info.name ~= "" then
            seen[info.name] = true
            list[#list + 1] = { "WHISPER", info.name }
        end
    end
    local bn = BNGetNumFriends() or 0
    for i = 1, CS.IsSecret(bn) and 0 or bn do
        for a = 1, C_BattleNet.GetFriendNumGameAccounts(i) or 0 do
            local g = C_BattleNet.GetFriendGameAccountInfo(i, a)
            if g and not CS.IsSecret(g.clientProgram, g.wowProjectID, g.isOnline, g.gameAccountID, g.characterName)
                and g.clientProgram == "WoW" and g.wowProjectID == WOW_PROJECT_ID and g.isOnline
                and type(g.gameAccountID) == "number" and not seen[g.characterName or ""] then
                list[#list + 1] = { "BN", g.gameAccountID }
            end
        end
    end
    while #list > MAX_FRIENDS do table.remove(list) end
    return list
end

-- Sending ---------------------------------------------------------------------

local function Send(chatType, target, msg, prio, onSent)
    CS.Transmit(PREFIX, chatType, target, msg, prio, onSent)
end

local GATHER_PROFS = { Skinning = true, Mining = true, Herbalism = true, Cultivation = true, Chest = true, Container = true,
    Disenchanting = true }

-- Zone names travel with the game's area ids ("w,zone:id,..."), so each client shows them in its own language; ours are
-- read from the game a few thousand a frame after login. Older versions skip the entry
local AREA_IDS = 20000
local areaOf = {}               -- [zone name in our language] = its lowest area id

local function ScanAreas(from)
    for id = from, math.min(from + 1999, AREA_IDS) do
        local ok, name = pcall(C_Map.GetAreaInfo, id)
        if ok and name and not CS.IsSecret(name) and name ~= "" and not areaOf[name] then areaOf[name] = id end
    end
    if from + 2000 <= AREA_IDS then C_Timer.After(0, function() ScanAreas(from + 2000) end) end
end

-- British and American English clients name everything alike
local function Language(locale)
    return locale == "enGB" and "enUS" or locale
end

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
local function NpcText(e)
    local fields = { Escape(e.n or ""), e.lo or 0, e.hi or 0,
        e.p and ("@%d:%d:%d"):format(e.p[1], e.p[2], e.p[3]) or "@" }
    for zone, n in pairs(e.z or {}) do fields[#fields + 1] = Escape(zone) .. ":" .. n end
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
    local kept, keptZones, keptPin = {}, {}, {}
    function CS.ReadNpc(text, reuse)
        if not text then return nil end
        local name, lo, hi, pin, zones, rank, faction = text:match("^([^,]*),([^,]*),([^,]*),([^,;]*)([^;]*);?([^,]*),?(.*)$")
        local z, at = reuse and wipe(keptZones) or {}, 1
        zones = zones or ""
        while true do
            local _, last, zone, n = zones:find(",([^,:]+):(%d+)", at)
            if not last then break end
            z[Unescape(zone) or ""] = tonumber(n)
            at = last + 1
        end
        z[""], z["?"] = nil, nil
        local e = reuse and kept or {}
        e.n, e.lo, e.hi, e.p, e.z, e.r, e.f = name and Unescape(name), Known(lo), Known(hi), ParsePin(pin, reuse and keptPin),
            z, Known(rank), Known(faction)
        return e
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
    for npc, c in pairs(src.counts or {}) do
        -- ours go out without what was skinned; other players' as they came, for the readers to clean
        local opened = c.opened or 0
        if own then opened = CS.LootedCorpses(opened, c.items) end
        if opened > 0 and (not own or c.items or CS:CountsEmpty(npc)) then
            local fields = { npc, opened }
            for item, n in pairs(c.items or {}) do
                if not (own and CS.SKINS[item]) then fields[#fields + 1] = item .. ":" .. n end
            end
            Add(fields)
        end
    end
    -- vendor prices as "v<npc>,item:copper:stack,...": older versions skip an entry that doesn't start with a number
    -- and what each depends on as "s<npc>,item:standing * 10 + Bartering rank:copper,..." (older versions skip it),
    -- and wares whose stock sells out as "u<npc>,item,..." (older versions skip it)
    local byNpc, standings, limited = {}, {}, {}
    for item, vendors in pairs(src.prices or {}) do
        for npc, p in pairs(own and vendors or CS.ReadPrices(vendors)) do
            byNpc[npc] = byNpc[npc] or { "v" .. npc }
            table.insert(byNpc[npc], item .. ":" .. p[1] .. ":" .. p[2])
            for at, copper in pairs(p.s or {}) do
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
    for _, fields in pairs(byNpc) do Add(fields) end
    for _, fields in pairs(standings) do Add(fields) end
    for _, fields in pairs(limited) do Add(fields) end
    -- what vendors ask besides money as "x<npc>,item:stack:i<item>:count:c<currency>:count,..." (older versions skip)
    local asks = {}
    for item, vendors in pairs(src.costs or {}) do
        for npc, c in pairs(vendors) do
            asks[npc] = asks[npc] or { "x" .. npc }
            local field = { item, c.stack }
            for i = 1, #c, 3 do field[#field + 1] = c[i] .. c[i + 1] .. ":" .. c[i + 2] end
            table.insert(asks[npc], table.concat(field, ":"))
        end
    end
    for _, fields in pairs(asks) do Add(fields) end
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
    for kind, book in pairs(src.gather or {}) do
        for id, e in pairs(book) do
            if (e.k or 0) > 0 and e.i and next(e.i) then
                local fields = { kind .. id, e.p or "", e.k, Escape(e.n or "") }
                for item, n in pairs(e.i) do fields[#fields + 1] = item .. ":" .. n end
                Add(fields)
            end
        end
    end
    -- object places as "o<object>,@map:x:y,zone:times,...", zone names escaped
    for id, places in pairs(src.objects or {}) do
        local pin = src.objectPins and src.objectPins[id]
        local fields = { "o" .. id, pin and ("@%d:%d:%d"):format(pin[1], pin[2], pin[3]) or "@" }
        for zone, n in pairs(places) do
            zones[zone] = true
            fields[#fields + 1] = Escape(zone) .. ":" .. n
        end
        Add(fields)
    end
    -- fishing as "h<item>,zone:catches,...", zone names escaped (older versions skip it)
    for item, places in pairs(src.fish or {}) do
        if next(places) then
            local fields = { "h" .. item }
            for zone, n in pairs(places) do
                zones[zone] = true
                fields[#fields + 1] = Escape(zone) .. ":" .. n
            end
            Add(fields)
        end
    end
    -- trainers as "t<npc>,recipe:copper,..." (older versions skip it)
    for npc, book in pairs(src.trainers or {}) do
        local fields = { "t" .. npc }
        for id, copper in pairs(book) do fields[#fields + 1] = id .. ":" .. copper end
        if #fields > 1 then Add(fields) end
    end
    -- and their prices by standing as "p<npc>,recipe:standing:copper,..." (older versions skip it)
    for npc, book in pairs(src.trainerPrices or {}) do
        local fields = { "p" .. npc }
        for id, prices in pairs(book) do
            for standing, copper in pairs(prices) do fields[#fields + 1] = id .. ":" .. standing .. ":" .. copper end
        end
        if #fields > 1 then Add(fields) end
    end
    -- quests as "q<quest>,name,giver,factions,item,...", for quests rewarding reagents or recipe items
    for id, q in pairs(src.quests or {}) do
        local fields = { "q" .. id, Escape(q.n or ""), q.g or 0, q.s or 0 }
        for item in pairs(q.i) do fields[#fields + 1] = item end
        Add(fields)
    end
    AddProven(hidden)
    -- creatures as "n<npc>,name,lo,hi,@map:x:y,zone:times,..."
    for npc, e in pairs(src.npcs or {}) do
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
    local misses, nMisses, areas, costs, limits = {}, 0, {}, {}, {}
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
                local id = tonumber(fields[i])
                if id and id > 0 and id < 2 ^ 31 and id == math.floor(id) and nProven < MAX_PROVEN and not proven[id] then
                    proven[id], nProven = true, nProven + 1
                end
            end
        end
        local gkind, gid = fields[1]:match("^([kgce])(%d+)$")
        local times = tonumber(fields[3])
        gid = tonumber(gid)
        if gkind and gid and GATHER_PROFS[fields[2]] and times and times > 0 and times <= MAX_TIMES
            and times == math.floor(times) then
            local e = { p = fields[2], k = times, n = fields[4] and Unescape(fields[4]), i = {} }
            for i = 5, #fields do
                local item, n = fields[i]:match("^(%d+):(%d+)$")
                item, n = tonumber(item), tonumber(n)
                if item and n and n <= times then e.i[item] = n end
            end
            gather[gkind][gid] = e
        end
        local missed = fields[1]:match("^z([kgce])$")
        if missed and (missed ~= "k" or GATHER_PROFS[fields[2]]) then
            for i = 3, #fields do
                local id, n = fields[i]:match("^(%d+):(%d+)$")
                id, n = tonumber(id), tonumber(n)
                if id and id > 0 and id < 2 ^ 31 and n > 0 and n <= MAX_TIMES and nMisses < MAX_MISSES then
                    local key = missed .. id .. (missed == "k" and ":" .. fields[2] or "")
                    if not misses[key] then misses[key], nMisses = n, nMisses + 1 end
                end
            end
        end
        local object = tonumber(fields[1]:match("^o(%d+)$"))
        if object then
            objectPins[object] = ParsePin(fields[2])
            objects[object] = ParseZones(fields, 3, MAX_SEEN)
        end
        local fished = tonumber(fields[1]:match("^h(%d+)$"))
        if fished then fish[fished] = ParseZones(fields, 2, MAX_SEEN) end
        local npc = tonumber(fields[1]:match("^n(%d+)$"))
        if npc and #fields >= 5 then
            local lo, hi = tonumber(fields[3]), tonumber(fields[4])
            local e = npcs[npc] or {}
            npcs[npc] = e
            e.n, e.lo = Unescape(fields[2]), lo and lo > 0 and lo <= 100 and lo % 1 == 0 and lo or nil
            e.hi, e.p, e.z = hi and hi > 0 and hi <= 100 and hi % 1 == 0 and hi or nil, ParsePin(fields[5]), ParseZones(fields, 6, MAX_SEEN)
        end
        local quest = tonumber(fields[1]:match("^q(%d+)$"))
        if quest and #fields >= 5 then
            local giver, sides = tonumber(fields[3]), tonumber(fields[4])
            local q = { n = Unescape(fields[2]), g = giver and giver > 0 and giver or nil,
                s = sides and sides >= 1 and sides <= 3 and sides or nil, i = {} }
            for i = 5, math.min(#fields, 20) do
                local item = tonumber(fields[i])
                if item and item > 0 then q.i[item] = true end
            end
            -- one whose name another language dropped still names its giver and rewards
            if q.s and next(q.i) then quests[quest] = q end
        end
        local trainer = tonumber(fields[1]:match("^t(%d+)$"))
        for i = 2, trainer and math.min(#fields, 400) or 0 do
            local id, copper = fields[i]:match("^(%d+):(%d+)$")
            id, copper = tonumber(id), tonumber(copper)
            if id and id < 2 ^ 31 and copper and copper < 1e8 then
                trainers[trainer] = trainers[trainer] or {}
                trainers[trainer][id] = copper
            end
        end
        local teacher = tonumber(fields[1]:match("^p(%d+)$"))
        for i = 2, teacher and math.min(#fields, 1200) or 0 do
            local id, standing, copper = fields[i]:match("^(%d+):([1-8]):(%d+)$")
            id, standing, copper = tonumber(id), tonumber(standing), tonumber(copper)
            if id and copper > 0 and copper < 1e8 then taught[#taught + 1] = { teacher, id, standing, copper } end
        end
        local ranked = tonumber(fields[1]:match("^f(%d+)$"))
        if ranked then
            local rank, faction = tonumber(fields[2]), tonumber(fields[3])
            npcs[ranked] = npcs[ranked] or { z = {} }
            npcs[ranked].r = rank and rank >= 1 and rank <= 4 and rank or nil
            npcs[ranked].f = faction and faction >= 1 and faction <= 3 and faction or nil
        end
        local vendor = tonumber(fields[1]:match("^v(%d+)$"))
        for i = 2, vendor and #fields or 0 do
            local item, copper, stack = fields[i]:match("^(%d+):(%d+):(%d+)$")
            item, copper, stack = tonumber(item), tonumber(copper), tonumber(stack)
            if item and copper and copper > 0 and copper < 1e8 and stack and stack >= 1 and stack <= 1000 then
                prices[item] = prices[item] or {}
                prices[item][vendor] = { copper, stack }
            end
        end
        local asker = tonumber(fields[1]:match("^x(%d+)$"))
        for i = 2, asker and #fields or 0 do
            local item, stack, rest = fields[i]:match("^(%d+):(%d+)(.*)$")
            item, stack = tonumber(item), tonumber(stack)
            local c, parts = { stack = stack }, 0
            rest = (rest or "x"):gsub(":([ic])(%d+):(%d+)", function(kind, id, count)
                id, count, parts = tonumber(id), tonumber(count), parts + 1
                if id > 0 and id < 2 ^ 31 and count > 0 and count < 1e7 then
                    c[#c + 1], c[#c + 2], c[#c + 3] = kind, id, count
                end
                return ""
            end)
            if item and item < 2 ^ 31 and stack >= 1 and stack <= 1000 and rest == "" and parts >= 1 and parts <= 3
                and #c == parts * 3 then
                costs[item] = costs[item] or {}
                costs[item][asker] = c
            end
        end
        local seller = tonumber(fields[1]:match("^s(%d+)$"))
        for i = 2, seller and #fields or 0 do
            local item, at, copper = fields[i]:match("^(%d+):([1-8][0-2]):(%d+)$")
            item, at, copper = tonumber(item), tonumber(at), tonumber(copper)
            if item and copper > 0 and copper < 1e8 then standings[#standings + 1] = { item, seller, at, copper } end
        end
        local stocked = tonumber(fields[1]:match("^u(%d+)$"))
        for i = 2, stocked and #fields or 0 do
            local item = tonumber(fields[i])
            if item then limits[#limits + 1] = { item, stocked } end
        end
        local npc, opened = tonumber(fields[1]), tonumber(fields[2])
        if npc and opened and opened > 0 and opened <= MAX_TIMES and opened == math.floor(opened) then
            local c = { opened = opened, items = {} }
            for i = 3, #fields do
                local item, n = fields[i]:match("^(%d+):(%d+)$")
                item, n = tonumber(item), tonumber(n)
                if item and n and n <= opened then c.items[item] = n end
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
        next(misses) and misses or nil, next(areas) and areas or nil, next(costs) and costs or nil
end

-- Zones sent with their area ids come in our language; other text in another or an unknown one is dropped, unless
-- keep(text) allows it: counts stay, and rows fall back to QuestieDB's or the built-in names
local function KeepNames(peer, keep, areas, pause)
    local same = Language(peer.locale) == Language(GetLocale())
    if same and not areas then return peer end
    keep = keep or function() return same end
    local function Zones(t)
        local out = {}
        for zone, n in pairs(t or {}) do
            local id = areas and areas[zone]
            local name = id and C_Map.GetAreaInfo(id)
            if not name or CS.IsSecret(name) or name == "" then name = keep(zone) and zone or nil end
            if name then out[name] = math.min((out[name] or 0) + n, MAX_SEEN) end
        end
        return out
    end
    for _, book in pairs(peer.gather or {}) do
        for _, e in pairs(book) do
            if e.n and not keep(e.n) then e.n = nil end
        end
        if pause then pause() end
    end
    for _, e in pairs(peer.npcs or {}) do
        if e.n and not keep(e.n) then e.n = nil end
        e.z = Zones(e.z)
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
-- functions themselves: the profiler's wrapped copies would count the frames between as their work
local ReadPeer
do
    local Parse, PackPeer = Share.Parse, Share.PackPeer
    function ReadPeer(text, peer, pause)
        local areas
        peer.counts, peer.prices, peer.objects, peer.objectPins, peer.npcs, peer.gather, peer.quests, peer.proven,
            peer.fish, peer.locale, peer.trainers, peer.trainerPrices, peer.misses, areas, peer.costs =
            (pause and Parse or Share.Parse)(text, pause)
        return (pause and PackPeer or Share.PackPeer)(KeepNames(peer, nil, areas, pause), pause)
    end
end

-- Installs 1.4.0 and earlier saved in shared move to peers, damaged ones left out; where both hold one, the newer stays.
-- From before shares named their language, an English client drops names with letters outside English
function Share.Compact()
    local shared, peers, locale = CS.data.shared, CS.data.peers, GetLocale()
    local function English(text) return not text:find("[\128-\255]") end
    local function Convert(peer)
        if not peer.locale and (locale == "enUS" or locale == "enGB") then KeepNames(peer, English) end
        return Share.PackPeer(peer)
    end
    for install, peer in pairs(shared) do
        local held = peers[install]
        if type(peer) == "table" and (not held or (tonumber(peer.stamp) or 0) > (held.stamp or 0)) and pcall(Convert, peer) then
            peers[install] = peer
        end
    end
    wipe(shared)
end

-- Loot-only copies: CS.data.lean[install] = { stamp, at, text, from or relayed }, never one we hold whole
local leanVersion, leanAt = 0, nil
local function LeanChanged()
    leanVersion, leanAt = leanVersion + 1, nil
    CS:CountsChanged(false, "shared")
end

-- Whether the built-in data's bake read this copy or a newer one: it keeps the saved files it reads, so only such a copy
-- may go to make room. Without one, a full room takes no more copies
local function Baked(install, l)
    local read = CS.BUILTIN_COPIES_READ
    return read ~= nil and (read[install] or -1) >= (l.stamp or 0)
end

local LeanFits
do
    local leanUsed, leanSpare
    function LeanFits(size, freeOnly)
        if not leanAt or GetTime() - leanAt > 60 then
            leanAt, leanUsed, leanSpare = GetTime(), 0, 0
            for install, l in pairs(CS.data.lean) do
                leanUsed = leanUsed + #l.packed
                -- the release holds its data, so even an active player's copy may go: each goes once per bake
                if Baked(install, l) then
                    leanSpare = leanSpare + #l.packed
                end
            end
        end
        return leanUsed - (freeOnly and 0 or leanSpare) + size <= LEAN_MAX
    end
end

-- Loot-only copies read for their details: { [install] = copy }, less their loot, which their entries keep as lists. Read
-- LEAN_MS of each frame, the last read standing meanwhile. One copy took 12 ms, so each pauses mid-read
local LEAN_MS = 3
local leanFull, leanFullFor, leanReading, leanShort, leanLight, leanNpcs, leanLightFor

-- A compact copy's loot as flat lists in its entry, so totals never read it again; names follow the client's language.
-- c: npc, opened, n, then n item and drops pairs; g: kind, id, profession, tries, name, n, then n pairs
local Lists, Kept
do
    local LOOT_FORMAT = 1
    function Lists(read)
        local c, g, nc, ng = {}, {}, 0, 0
        for npc, r in pairs(read.counts or {}) do
            local at = nc + 3
            c[nc + 1], c[nc + 2], c[at] = npc, r.opened or false, 0
            nc = at
            for item, drops in pairs(r.items or {}) do
                c[nc + 1], c[nc + 2] = item, drops
                nc, c[at] = nc + 2, c[at] + 1
            end
        end
        for kind, book in pairs(read.gather or {}) do
            for id, e in pairs(book) do
                local at = ng + 6
                g[ng + 1], g[ng + 2], g[ng + 3], g[ng + 4], g[ng + 5], g[at] = kind, id, e.p or false, e.k or false,
                    e.n or false, 0
                ng = at
                for item, drops in pairs(e.i or {}) do
                    g[ng + 1], g[ng + 2] = item, drops
                    ng, g[at] = ng + 2, g[at] + 1
                end
            end
        end
        return { v = LOOT_FORMAT, locale = GetLocale(), c = c, g = g, m = read.misses }
    end

    function Kept(l)
        local loot = l.loot
        return type(loot) == "table" and loot.v == LOOT_FORMAT and loot.locale == GetLocale()
    end
end

-- An install's counts, gathering and misses as a whole copy holds them. A compact copy's lists are spread into pool's
-- tables, which its next call refills: done with them before another, never across a pause. part "counts" or "gather"
-- spreads only that one and leaves the other empty: all 472 copies took 14 ms, their gathering alone 4
function Share.LootView(peer, pool, part)
    local loot = peer.loot
    if not loot then return peer.counts, peer.gather, peer.misses end
    local counts, gather = pool.counts, pool.gather
    if counts then
        wipe(counts)
        for _, book in pairs(gather) do wipe(book) end
    else
        counts, gather, pool.cr, pool.gr = {}, {}, {}, {}
        pool.counts, pool.gather = counts, gather
    end
    -- the part not asked for is walked from past its end
    local cr, gr, c, g, used = pool.cr, pool.gr, loot.c, loot.g, 0
    local i = part == "gather" and #c + 1 or 1
    while c[i] do
        used = used + 1
        local r = cr[used]
        if r then wipe(r.items) else r = { items = {} } cr[used] = r end
        r.opened = c[i + 1] or nil
        local last = i + 2 + 2 * c[i + 2]
        for j = i + 3, last, 2 do r.items[c[j]] = c[j + 1] end
        counts[c[i]] = r
        i = last + 1
    end
    used, i = 0, part == "counts" and #g + 1 or 1
    while g[i] do
        used = used + 1
        local e = gr[used]
        if e then wipe(e.i) else e = { i = {} } gr[used] = e end
        e.p, e.k, e.n = g[i + 2] or nil, g[i + 3] or nil, g[i + 4] or nil
        local last = i + 5 + 2 * g[i + 5]
        for j = i + 6, last, 2 do e.i[g[j]] = g[j + 1] end
        local book = gather[g[i]]
        if not book then
            book = {}
            gather[g[i]] = book
        end
        book[g[i + 1]] = e
        i = last + 1
    end
    return counts, gather, loot.m
end

-- A read copy's details as LeanDetails keeps them, its creatures' texts added to lines: [npc] = { "who<tab>text", ... }
local function AddLight(install, copy, copies, lines)
    copies[install] = { stamp = copy.stamp, from = copy.from, objects = copy.objects, objectPins = copy.objectPins,
        fish = copy.fish, prices = copy.prices, trainers = copy.trainers, trainerPrices = copy.trainerPrices,
        quests = copy.quests, proven = copy.proven, costs = copy.costs }
    local who = copy.from or install
    for npc, text in pairs(copy.npcs or {}) do
        lines[npc] = lines[npc] or {}
        table.insert(lines[npc], who .. "\t" .. text)
    end
end

local ReadLean
do
    local readFrom = {} -- [install] = the CS.data.lean entry its copy in leanFull was read from
    local lightOf       -- the leanFull the kept details were made from
    local preread = setmetatable({}, { __mode = "k" }) -- [entry] = its copy, read as it arrived

    -- A compact copy that arrived read: its entry's text reads the same, but for the order of some names
    function Share.PreRead(entry, copy)
        preread[entry] = copy
    end

    function ReadLean()
        if leanReading == leanVersion then return end
        local version, list, out, from, i, phase = leanVersion, {}, {}, {}, 0, "read"
        local last, lastFrom = leanFull or {}, readFrom
        -- then LeanDetails' details, unless kept for this version: in one go they took 21 ms of a frame
        local light = leanLightFor ~= version or not leanLight
        local copies, lines, npcs, names = {}, {}, {}, {}
        -- Details kept from the last read are redone only for the copies that changed since: redoing all of them took
        -- 40 ms and 6.7 MB for each copy that arrived. A creature's text is joined again only when a changed copy has it
        local baseLight, baseNpcs = leanLight, leanNpcs
        local since = light and baseLight and baseNpcs and leanFull and lightOf == leanFull
        local changed, dirty = {}, {}
        -- the copy being read: errors end it as pcall would, and it can pause, which pcall can't
        local stop, reader, readerAt, readerFrom
        local function Pause()
            if debugprofilestop() >= stop then coroutine.yield() end
        end
        leanReading = version
        for install in pairs(CS.data.lean) do list[#list + 1] = install end
        local function Done()
            leanFull, leanFullFor, leanReading, readFrom = out, version, nil, from
            if light then leanLight, leanNpcs, leanLightFor = copies, npcs, version end
            lightOf = light and out or nil
            -- only when something was built without this read
            if leanShort then
                leanShort = false
                CS:CountsChanged(false, "shared")
            end
        end
        local Step
        Step = CS.Profile("Compact copies", function()
            if leanReading ~= version then return end
            stop = debugprofilestop() + LEAN_MS
            repeat
                if reader then
                    local ok, copy = coroutine.resume(reader)
                    if not ok or coroutine.status(reader) == "dead" then
                        if ok then
                            if not Kept(readerFrom) then readerFrom.loot = Lists(copy) end
                            copy.counts, copy.gather, copy.misses = nil, nil, nil
                            out[readerAt], from[readerAt] = copy, readerFrom
                        end
                        reader = nil
                    end
                elseif phase == "read" then
                    i = i + 1
                    local install = list[i]
                    local l = install and CS.data.lean[install]
                    if not install then
                        phase, i = light and "details" or "done", 0
                    elseif l and not CS.data.peers[install] then
                        -- an entry is replaced, never changed: one read before is read again only when replaced
                        if lastFrom[install] == l and last[install] then
                            out[install], from[install] = last[install], l
                        elseif preread[l] then
                            local copy = preread[l]
                            preread[l] = nil
                            copy.stamp, copy.at, copy.from, copy.relayed = l.stamp, l.at, l.from, l.relayed
                            if not Kept(l) then l.loot = Lists(copy) end
                            copy.counts, copy.gather, copy.misses = nil, nil, nil
                            out[install], from[install] = copy, l
                        else
                            local text = Unpack(l.packed)
                            local peer = { stamp = l.stamp, at = l.at, from = l.from, relayed = l.relayed }
                            if text then
                                reader = coroutine.create(function() return ReadPeer(text, peer, Pause) end)
                                readerAt, readerFrom = install, l
                            end
                        end
                    end
                elseif phase == "details" then
                    i = i + 1
                    local install = list[i]
                    local copy = install and out[install]
                    if not install then
                        phase, i = since and "dirty" or "join", 0
                        if since then
                            -- copies gone or replaced: their creatures' texts change too
                            for old, c in pairs(last) do
                                if out[old] ~= c then changed[#changed + 1] = c end
                            end
                        else
                            for npc in pairs(lines) do names[#names + 1] = npc end
                        end
                    elseif not since then
                        if copy then AddLight(install, copy, copies, lines) end
                    elseif copy then
                        if copy == last[install] and baseLight[install] then
                            copies[install] = baseLight[install]
                        else
                            AddLight(install, copy, copies, {})
                            changed[#changed + 1] = copy
                        end
                    end
                elseif phase == "dirty" then
                    i = i + 1
                    local copy = changed[i]
                    if copy then
                        for npc in pairs(copy.npcs or {}) do dirty[npc] = true end
                    elseif not next(dirty) then
                        npcs, phase = baseNpcs, "done"
                    else
                        phase, i = "rejoin", 0
                        -- a new table: the creature cache tells what changed by comparing it with the last
                        for npc, text in pairs(baseNpcs) do npcs[npc] = text end
                        for npc in pairs(dirty) do names[#names + 1] = npc end
                    end
                elseif phase == "rejoin" then
                    -- in the order the full join takes
                    i = i + 1
                    local npc = names[i]
                    if npc then
                        local parts = {}
                        for _, install in ipairs(list) do
                            local copy = out[install]
                            local text = copy and copy.npcs and copy.npcs[npc]
                            if text then parts[#parts + 1] = (copy.from or install) .. "\t" .. text end
                        end
                        npcs[npc] = parts[1] and table.concat(parts, "\n") or nil
                    else
                        phase = "done"
                    end
                else
                    i = i + 1
                    local npc = names[i]
                    if npc then npcs[npc] = table.concat(lines[npc], "\n") else phase = "done" end
                end
                if phase == "done" then return Done() end
            until debugprofilestop() >= stop
            C_Timer.After(0, Step)
        end)
        Step()
    end
end

-- Compact copies whose loot is kept, by install. One without (saved by an older version, or in another language) is read
-- in the background, and the totals redone once it is
function Share.LeanLoot()
    local out, peers, missing = {}, CS.data.peers, false
    for install, l in pairs(CS.data.lean) do
        if not peers[install] then
            if Kept(l) then out[install] = l else missing = true end
        end
    end
    if missing then Share.LeanCopies() end
    return out
end

function Share.LeanCopies()
    if not next(CS.data.lean) then return {} end
    if leanFullFor ~= leanVersion then ReadLean() end
    if leanFullFor ~= leanVersion then leanShort = true end
    return leanFull or {}
end

-- All but their counts and gathering, by install, kept until they change; their creatures as one text each,
-- "who<tab>text" a line per player: a thousand players' texts apart would take megabytes
function Share.LeanDetails()
    local read = Share.LeanCopies()
    if (leanLightFor ~= leanVersion or not leanLight) and (leanFullFor == leanVersion or not next(CS.data.lean)) then
        local copies, lines = {}, {}
        for install, copy in pairs(read) do AddLight(install, copy, copies, lines) end
        leanNpcs = {}
        for npc, list in pairs(lines) do leanNpcs[npc] = table.concat(list, "\n") end
        leanLight, leanLightFor = copies, leanVersion
    end
    return leanLight or {}
end

function Share.LeanNpcs()
    Share.LeanDetails()
    return leanNpcs or {}
end

-- What all installs take, and how much of it a new one may push out: those silent for PEER_SILENT, and those only one
-- player vouched for. Digests ask for every source they name, so it is worked out once a minute and after each change
local usedAt, used, spare
local function Fits(size, freeOnly)
    if not usedAt or GetTime() - usedAt > 60 then
        usedAt, used, spare = GetTime(), 0, 0
        for install, peer in pairs(CS.data.peers) do
            peer.size = peer.size or Bytes(peer)
            used = used + peer.size
            if time() - (peer.at or 0) > PEER_SILENT or CS.data.solo["c:" .. install] then spare = spare + peer.size end
        end
    end
    return used - (freeOnly and 0 or spare) + size <= PEERS_MAX
end

do
    -- Whole copies in the order Trim makes them compact, and the bytes they take
    local function TrimOrder()
        local peers, now, list, total = CS.data.peers, time(), {}, 0
        for install, peer in pairs(peers) do
            peer.at, peer.size = peer.at or now, peer.size or Bytes(peer)
            list[#list + 1], total = install, total + peer.size
        end
        local solo = CS.data.solo
        table.sort(list, function(a, b)
            local sa, sb = solo["c:" .. a] ~= nil, solo["c:" .. b] ~= nil
            if sa ~= sb then return sa end
            return peers[a].at < peers[b].at
        end)
        return list, total
    end

    -- Compact texts made ahead, a few ms a frame, by the whole copy they were made from: copies are replaced, never changed
    local precompacted = setmetatable({}, { __mode = "k" })
    local unpackable = setmetatable({}, { __mode = "k" }) -- whole copies that failed to be made compact: tried once

    -- Before a whole copy of size is stored for keep, makes compact, with pauses, those its Trim will: in one go, a big one
    -- took 5 ms of a frame
    function Share.Precompact(keep, size, pause)
        local peers = CS.data.peers
        local list, total = TrimOrder()
        total = total + size - (peers[keep] and peers[keep].size or 0)
        for _, install in ipairs(list) do
            if total <= PEERS_MAX then return end
            local peer = peers[install]
            if install ~= keep and peer and not unpackable[peer] then
                -- its own coroutine stands in for pcall: one that fails is left to Trim, as before
                local co, ok, packed = coroutine.create(function() return Share.Compacted(peer, coroutine.yield) end)
                while not precompacted[peer] do
                    ok, packed = coroutine.resume(co)
                    if not ok or coroutine.status(co) == "dead" then
                        precompacted[peer] = ok and packed or nil
                        break
                    end
                    pause()
                end
                total = total - peer.size
            end
        end
    end

    -- Over PEERS_MAX, makes compact those only one player vouched for and those silent the longest, but never keep, the one
    -- just stored: relaying could otherwise slow every login and logout. However long silent, none goes before that
    function Share.Trim(keep)
        local peers, converted = CS.data.peers, false
        local list, total = TrimOrder()
        if total > PEERS_MAX then
            for _, install in ipairs(list) do
                if total <= PEERS_MAX then break end
                local peer = peers[install]
                if install ~= keep and not unpackable[peer] then
                    -- kept compact, so nothing of it goes; one that can't be stays whole, over the room
                    local ok, packed = precompacted[peer] ~= nil, precompacted[peer]
                    if not ok then ok, packed = pcall(Share.Compacted, peer) end
                    if ok and packed then
                        CS.data.lean[install] = { stamp = peer.stamp, at = peer.at, packed = packed, from = peer.from,
                            relayed = peer.relayed }
                        total, peers[install] = total - peer.size, nil
                        converted = true
                    else
                        unpackable[peer] = true
                    end
                end
            end
        end
        usedAt = nil
        if converted then Share.TrimLean() end
        CS:CountsChanged(false, "shared")
    end
end

-- Stores an install's copy. A new one needs room: free, or also what a new one may push out unless freeOnly. One too
-- large to be real is left out
local function StorePeer(install, peer, freeOnly)
    usedAt = nil
    if peer.size > PEER_MAX or not CS.data.peers[install] and not Fits(peer.size, freeOnly) then return false end
    CS.data.peers[install] = peer
    CS:LoadGathered(peer.gather)
    if CS.data.lean[install] then
        CS.data.lean[install] = nil
        LeanChanged()
    end
    Share.Trim(install)
    return true
end

-- Drops compact copies of those we hold whole, then over LEAN_MAX those only one player vouched for and those silent
-- the longest, but never keep: however long silent, none goes before the room is full, and none the bake hasn't read
function Share.TrimLean(keep)
    local lean, peers, list, total = CS.data.lean, CS.data.peers, {}, 0
    for install, l in pairs(lean) do
        if peers[install] or type(l.packed) ~= "string" then
            lean[install] = nil
        else
            list[#list + 1], total = install, total + #l.packed
        end
    end
    if total > LEAN_MAX then
        local solo = CS.data.solo
        table.sort(list, function(a, b)
            local sa, sb = solo["l:" .. a] ~= nil, solo["l:" .. b] ~= nil
            if sa ~= sb then return sa end
            return lean[a].at < lean[b].at
        end)
        for _, install in ipairs(list) do
            if total <= LEAN_MAX then break end
            if install ~= keep and Baked(install, lean[install]) then
                total, lean[install] = total - #lean[install].packed, nil
            end
        end
    end
    leanCount = 0
    for _ in pairs(lean) do leanCount = leanCount + 1 end
    LeanChanged()
end

-- Stores a compact copy of what we read in free room, or also in what a new one may push out unless freeOnly. packed,
-- if given, is what Share.Compacted(read) returns
local function StoreLean(install, read, copy, freeOnly, packed)
    copy.packed = packed or Share.Compacted(read)
    if CS.data.peers[install] or not copy.packed or #copy.packed > PEER_ROOM then return false end
    if not CS.data.lean[install] and not LeanFits(#copy.packed, freeOnly) then return false end
    CS.data.lean[install] = copy
    CS:LoadGathered(read.gather)
    Share.TrimLean(install)
    return true
end

-- Peers who log in later announce themselves and get ours back, so a repeat is only needed after new loot
function Share:HelloIfChanged()
    if CS.data.countsStamp ~= self.helloStamp then self:Hello() end
end

-- "A" or "H": whispers never cross factions, so the opposite faction asks and answers on the channel instead
local function MyFaction()
    return UnitFactionGroup("player") == "Horde" and "H" or "A"
end

-- Whether we are one of about `few` of our faction's players on the channel to answer: all of them while that many or
-- fewer are there. They are counted once a minute, which also forgets those gone and old asks
local function Chosen(few)
    local now = GetTime()
    if not crowdAt or now - crowdAt > 60 then
        crowdAt, crowdSize = now, 0
        for install, at in pairs(crowd) do
            if now - at > CROWD_FOR then crowd[install] = nil else crowdSize = crowdSize + 1 end
        end
        for install, at in pairs(channelAsked) do
            if now - at >= CHANNEL_ASKED then channelAsked[install] = nil end
        end
    end
    return crowdSize <= few or math.random() * crowdSize < few
end

-- Whether to greet a player whose hello we heard, and whether we may ask them for their data. Off the channel always
local function Answers(install, chatType, opposite, viaChannel)
    if chatType ~= "CHANNEL" then return true, true end
    if not opposite then
        if not crowd[install] then crowdSize = crowdSize + 1 end
        crowd[install] = GetTime()
    end
    local greet, ask = Chosen(viaChannel and CHANNEL_ANSWERS or ANSWERS), Chosen(viaChannel and CHANNEL_ANSWERS or ASKERS)
    -- an ask on the channel reaches the owner for everyone, so one heard lately serves us too
    if viaChannel and GetTime() - (channelAsked[install] or -CHANNEL_ASKED) < CHANNEL_ASKED then ask = false end
    return greet, ask
end

local function AskHeard(install)
    channelAsked[install] = GetTime()
end

local function HelloText()
    return "H" .. VERSION .. "," .. CS.data.install .. "," .. (CS.data.countsStamp or 0) .. "," .. MyFaction()
end

-- Release numbers only: a dev build's "@project-version@" is never sent and never nags
local function IsRelease(v)
    return type(v) == "string" and #v <= 16 and v:match("^%d+%.%d+[%.%d]*$") ~= nil
end

local function Newer(a, b)
    local pa, pb = {}, {}
    for n in a:gmatch("%d+") do pa[#pa + 1] = tonumber(n) end
    for n in b:gmatch("%d+") do pb[#pb + 1] = tonumber(n) end
    for i = 1, math.max(#pa, #pb) do
        if (pa[i] or 0) ~= (pb[i] or 0) then return (pa[i] or 0) > (pb[i] or 0) end
    end
    return false
end

-- Our ruleset, the hello, then our addon version, each extra in a message of its own: older installs skip a kind they
-- don't know. The ruleset goes first, so the hello is read knowing whether whispers can reach us.
local function Greet(chatType, target)
    local ruleset = CS.Ruleset()
    if ruleset then Send(chatType, target, ("M%s,%s,%d,%d"):format(VERSION, CS.data.install, CS.data.countsStamp or 0, ruleset)) end
    Send(chatType, target, HelloText())
    if IsRelease(addonVersion) then
        Send(chatType, target, "V" .. VERSION .. "," .. CS.data.install .. "," .. (CS.data.countsStamp or 0) .. "," .. addonVersion)
    end
end

function Share:Hello()
    if not Enabled() then return end
    self.helloStamp = CS.data.countsStamp
    lastHello = GetTime()
    if IsInGuild() then Greet("GUILD") end
    local group = GroupType()
    if group then Greet(group) end
    if channelOk then
        lastChannelHello = lastHello
        Greet("CHANNEL", channelId)
    end
    online = {}
    for _, f in ipairs(Friends()) do
        online[f[1] .. tostring(f[2])] = true
        Greet(f[1], f[2])
    end
end

-- Someone joined the group: one message to the group reaches them
function Share:RosterChanged()
    local group = GroupType()
    local now, joined = {}, false
    for i = 1, group and GetNumGroupMembers() or 0 do
        local name = GetRaidRosterInfo(i)
        if name and not CS.IsSecret(name) then
            now[name] = true
            if roster and not roster[name] then joined = true end
        end
    end
    roster = now
    if joined and Enabled() then Greet(group) end
end

-- A friend or Battle.net friend came online: tell just them
function Share:FriendsChanged()
    if not online or not Enabled() then return end
    local now = {}
    for _, f in ipairs(Friends()) do
        local key = f[1] .. tostring(f[2])
        now[key] = true
        if not online[key] then Greet(f[1], f[2]) end
    end
    online = now
end

-- Encoded replies by kind while countsStamp holds; one built within the stamp's own second may miss later news
local built = {}

-- After a reset nothing held, asked or sent before counts: whatever was wiped may be taken again
function Share:ForgetReplies()
    for _, list in ipairs({ built, relayFetched, asked, digested, Share.arriving.queue, Share.arriving.stamps }) do
        wipe(list)
    end
    usedAt = nil
    CS:GetModule("Listener").ForgetAsked()
end

-- Data goes out compressed ("Z") to peers that said they read it, plain ("D") to older versions
function Share:SendData(chatType, target, compressed)
    local kind = compressed and "Z" or "D"
    local stamp = CS.data.countsStamp or 0
    local reply = built[kind]
    if not (reply and reply.stamp == stamp and reply.at > stamp) then
        local data = self:Serialize()
        if compressed then data = Deflate:EncodeForWoWAddonChannel(Deflate:CompressDeflate(data)) end
        reply = { stamp = stamp, at = GetServerTime(), data = data }
        built[kind] = reply
    end
    local data = reply.data
    local n = math.max(1, math.ceil(#data / CHUNK))
    local head = kind .. VERSION .. "," .. CS.data.install .. "," .. stamp .. ","
    for i = 1, n do
        Send(chatType, target, head .. i .. "," .. n .. "," .. data:sub((i - 1) * CHUNK + 1, i * CHUNK), "BULK")
    end
end

-- Receiving -------------------------------------------------------------------

-- Where to answer: a whisper for guild and group messages, the same Battle.net account for those
local function ReplyTarget(chatType, sender, bnAccount)
    if chatType == "BN" then return "BN", bnAccount end
    return "WHISPER", sender
end

-- Relaying --------------------------------------------------------------------
-- What we hold of other players travels on, as other loot addons do it, so data reaches players who were
-- never online with its owner. "A" names one source and its stamp, "W" asks for what is newer, "Y" carries it. Each
-- source is kept apart and replaced, never added, so copies from several relays change nothing. Keys: "c:" a
-- Craftseeker install, "f:" another loot addon's player, "t:" a Drop Tables install. Older versions skip all three.
local ADVERT_EVERY, ADVERTS, ADVERTS_CHANNEL = 600, 4, 2
local SOLO_MAX = 20             -- sources no second player offered that one sender may place with us
local RELAY_CHUNK = 195         -- 255 less the longest header: a 10-digit stamp, a 22-character key, 1000 pieces
local relayAnswered, relayAnswers = {}, 0 -- [who .. key] = GetTime() of our last reply, and how many are kept
local CHANNEL_RELAY_GAP = 60    -- seconds between two sources we send on the channel for other rulesets
local lastChannelRelay = -CHANNEL_RELAY_GAP
local channelWaiting = { max = 10 } -- asked inside the gap, sent in turn; one local, the file nears Lua's 200
local leanSenders = {}          -- [who] = true once they named a loot-only copy: they send those
local advertNext = 1            -- rotation through what we hold, so every source gets named in turn

local function DTKills(e)
    local n = 0
    for _, m in pairs(e.b or {}) do n = n + m[1] end
    return n
end

-- Every Drop Tables install's stamp in one pass, for a batch that asks for many: set at its start, cleared at its end
local dtBatch

local function DTStamps()
    local sums = {}
    for _, origins in pairs(CS.data.bridges.dt) do
        for origin, e in pairs(origins) do sums[origin] = (sums[origin] or 0) + DTKills(e) end
    end
    for _, origins in pairs(CS.data.bridges.dtSkins) do
        for origin, e in pairs(origins) do sums[origin] = (sums[origin] or 0) + e.k end
    end
    return sums
end

-- A Drop Tables install's stamp is the sum of its kills and skins we hold
local function DTStamp(origin)
    if dtBatch then
        if dtBatch == true then dtBatch = DTStamps() end
        return dtBatch[origin] or 0
    end
    local n = 0
    for _, origins in pairs(CS.data.bridges.dt) do
        if origins[origin] then n = n + DTKills(origins[origin]) end
    end
    for _, origins in pairs(CS.data.bridges.dtSkins) do
        if origins[origin] then n = n + origins[origin].k end
    end
    return n
end

-- Whether a copy at stamp may hold what ours at held lacks. A Drop Tables install's sum of kills says how much a copy
-- holds, not which mobs: two players hold different mobs of it, so any difference is worth a swap, and StoreDT keeps
-- the bigger copy per mob, so after one swap each way both hold the same and the sums match
local function Wanted(key, stamp, held)
    if key:sub(1, 1) == "t" then return stamp ~= held end
    return stamp > held
end

-- A stamp that can be real: a date no clock gives yet, or a revision nobody reaches, would keep out all newer copies
local function Real(key, stamp)
    local kind = key:sub(1, 1)
    if kind == "c" or kind == "l" then return not CS.IsFuture(stamp) end
    return kind ~= "f" or stamp <= CS.FD_REV_MAX
end

-- A copy that arrived is never fetched again this session: two holders whose Drop Tables sums differ would otherwise
-- take turns. One asked for but never sent may still come from another holder
local function Fetched(key, stamp)
    local seen = relayFetched[key] and relayFetched[key][stamp]
    return seen == true or (seen or 0) >= UNREADABLE
end

local function HeldStamp(key)
    local kind, id = key:sub(1, 1), key:sub(3)
    if id == CS.data.install and (kind == "c" or kind == "l") then return CS.data.countsStamp or 0 end
    if kind == "c" or kind == "l" then
        -- one dated in the future was taken before such dates were refused: any real one replaces it. A whole copy
        -- holds all a loot-only one does
        local held = CS.data.peers[id] or kind == "l" and CS.data.lean[id]
        local stamp = held and held.stamp or 0
        return Real(key, stamp) and stamp or 0
    end
    -- the copy built into the release is as good as one we hold
    if kind == "f" then return CS.data.bridges.fdSaved[id] and CS.data.bridges.fdSaved[id].rev or CS:BakedRev(id) end
    return DTStamp(id)
end

-- In a crowd a newer copy of one we hold waits UPDATE_PER_PLAYER seconds per player there: a copy is some 13 pieces of
-- 255 bytes, so updates stay near 200 B/s, a quarter of the send rate all addons share, however many play
local UPDATE_PER_PLAYER = 17
local function Due(key)
    local kind, id = key:sub(1, 1), key:sub(3)
    if kind == "l" then
        local l = CS.data.lean[id]
        return not l or time() - (l.at or 0) >= math.max(LEAN_EVERY, leanCount * LEAN_PER_COPY)
    end
    if crowdSize <= ANSWERS then return true end
    local held = kind == "c" and CS.data.peers[id] or kind == "f" and CS.data.bridges.fdSaved[id]
    return not held or time() - (held.at or 0) >= crowdSize * UPDATE_PER_PLAYER
end

-- A hello from the channel, or whispered back by someone there: a friend's, the guild's and the group's never wait
local function Crowded(chatType, sender)
    return chatType == "CHANNEL" or chatType == "WHISPER" and not (online and online["WHISPER" .. tostring(sender)])
end

-- Every source we could relay, by key, in a fixed order
local function Sources()
    local keys, dt = {}, {}
    for install in pairs(CS.data.peers) do keys[#keys + 1] = "c:" .. install end
    for install in pairs(CS.data.lean) do
        if not CS.data.peers[install] then keys[#keys + 1] = "l:" .. install end
    end
    if CS.data.settings.fd then
        for origin in pairs(CS.data.bridges.fdSaved) do keys[#keys + 1] = "f:" .. origin end
    end
    if CS.data.settings.dt then
        for _, book in ipairs({ CS.data.bridges.dt, CS.data.bridges.dtSkins }) do
            for _, origins in pairs(book) do
                for origin in pairs(origins) do dt[origin] = true end
            end
        end
        for origin in pairs(dt) do keys[#keys + 1] = "t:" .. origin end
    end
    table.sort(keys)
    return keys
end

-- A key names a source we may take: well formed, not us, and from an addon we listen to
local function ValidKey(key)
    local kind, id = key:match("^([cftl]):(%w+)$")
    if kind == "c" or kind == "l" then
        return #id <= 16 and id:match("^%x+$") ~= nil and id ~= CS.data.install and id ~= CS.CLASHED_INSTALL
    end
    if kind == "f" then return #id <= 20 and CS.data.settings.fd and true or false end
    if kind == "t" then
        return #id == 16 and id:match("^%x+$") ~= nil and id ~= CS.data.dtInstall and CS.data.settings.dt and true or false
    end
    return false
end

-- Who offered each source this session, in digests and adverts. Two players offering one, or its owner, show it is
-- real: a made-up install then needs two accounts online together. Like Bitcoin's address table, a source only one
-- player vouches for counts against that player's SOLO_MAX and never pushes out one we hold.
local OFFERS = 4000 -- keys per table: a full one becomes the older, so made-up keys can't fill memory
local offers, olderOffers, offerCount = {}, {}, 0 -- [key] = who offered it, or true once two players or its owner did

local function OfferOf(key)
    key = key:gsub("^l:", "c:")
    local o = offers[key]
    if o == nil then o = olderOffers[key] end
    return o
end

local function Corroborated(key)
    return OfferOf(key) == true
end

local function Offered(key, who, install)
    key = key:gsub("^l:", "c:")
    local o = OfferOf(key)
    if key == "c:" .. install or (o ~= nil and o ~= who) then o = true else o = o or who end
    if offers[key] == nil then
        offerCount = offerCount + 1
        if offerCount > OFFERS then olderOffers, offers, offerCount = offers, {}, 1 end
    end
    offers[key] = o
    if o == true then CS.data.solo[key] = nil end
end

-- Solo sources by the player who brought them; one no longer held counts for nobody. Drop Tables sums are costly to
-- find, so their entries are checked at login only
local function SoloCounts()
    local by, solo = {}, CS.data.solo
    for key, who in pairs(solo) do
        local kind, id = key:sub(1, 1), key:sub(3)
        if (kind == "c" and not CS.data.peers[id]) or (kind == "f" and not CS.data.bridges.fdSaved[id])
            or (kind == "l" and not CS.data.lean[id]) then
            solo[key] = nil
        else
            by[who] = (by[who] or 0) + 1
        end
    end
    return by
end

-- Room for one more source of this kind that only one player vouches for: it pushes out none we hold
local function Room(kind)
    if kind == "c" then return Fits(PEER_ROOM, true) end
    if kind == "l" then return LeanFits(LEAN_ROOM, true) end
    return CS:GetModule("Listener").HasRoom(kind)
end

-- A few of the sources we hold, in turn, to guild, group and channel; whoever lacks one asks for it
function Share:Advertise()
    if not Enabled() then return end
    local keys = Sources()
    if #keys == 0 then return end
    local function Name(chatType, target, count)
        for i = 0, math.min(count, #keys) - 1 do
            local key = keys[(advertNext + i - 1) % #keys + 1]
            local stamp = HeldStamp(key)
            if stamp > 0 then
                Send(chatType, target, ("A%s,%s,%d,%s,%s"):format(VERSION, CS.data.install, stamp, key, MyFaction()))
            end
        end
    end
    if IsInGuild() then Name("GUILD", nil, ADVERTS) end
    local group = GroupType()
    if group then Name(group, nil, ADVERTS) end
    if channelOk then Name("CHANNEL", channelId, ADVERTS_CHANNEL) end
    advertNext = (advertNext + ADVERTS - 1) % #keys + 1
end

-- A Drop Tables install as text: "m<npc>,bucket:kills:lootable:opened,...", "i<npc>,bucket:item:drops,..." and
-- "s<npc>,skinned,item:drops,..."
local function SerializeDT(origin)
    local parts, size = {}, 0
    local function Add(fields)
        local entry = table.concat(fields, ",")
        if size + #entry + 1 > RELAY_MAX_TEXT then return end
        parts[#parts + 1] = entry
        size = size + #entry + 1
    end
    for npc, origins in pairs(CS.data.bridges.dt) do
        local e = origins[origin]
        if e then
            local m, items = { "m" .. npc }, { "i" .. npc }
            for bucket, b in pairs(e.b) do
                m[#m + 1] = ("%d:%d:%d:%d"):format(bucket, b[1], b[2], b[3])
                for item, drops in pairs(e.i[bucket] or {}) do items[#items + 1] = ("%d:%d:%d"):format(bucket, item, drops) end
            end
            Add(m)
            if #items > 1 then Add(items) end
        end
    end
    for npc, origins in pairs(CS.data.bridges.dtSkins) do
        local e = origins[origin]
        if e then
            local fields = { "s" .. npc, e.k }
            for item, drops in pairs(e.i or {}) do fields[#fields + 1] = item .. ":" .. drops end
            Add(fields)
        end
    end
    return table.concat(parts, ";")
end

-- Drop Tables text back, checked as Drop Tables checks its own: buckets 1 to 6, loot never above kills. Drop Tables'
-- whole shared database holds 2,372 mobs; one install past twice that is made up, and dropped whole
local DT_RELAY_MOBS = 5000
function Share.ParseDT(text)
    local mobs, skins, n = {}, {}, 0
    for entry in text:gmatch("[^;]+") do
        local fields = { strsplit(",", entry) }
        local kind, npc = fields[1]:match("^([mis])(%d+)$")
        npc = tonumber(npc)
        if kind == "m" and npc then
            local e = { b = {}, i = {} }
            for i = 2, #fields do
                local b, k, l, o = fields[i]:match("^(%d):(%d+):(%d+):(%d+)$")
                b, k, l, o = tonumber(b), tonumber(k), tonumber(l), tonumber(o)
                if b and b >= 1 and b <= 6 and l <= k and o <= l and k <= 1000000 then e.b[b] = { k, l, o } end
            end
            if next(e.b) and not mobs[npc] then
                n = n + 1
                if n > DT_RELAY_MOBS then return {}, {} end
            end
            if next(e.b) then mobs[npc] = e end
        elseif kind == "i" and npc and mobs[npc] then
            local e = mobs[npc]
            for i = 2, #fields do
                local b, item, drops = fields[i]:match("^(%d):(%d+):(%d+)$")
                b, item, drops = tonumber(b), tonumber(item), tonumber(drops)
                if b and e.b[b] and item and drops and drops >= 1 and drops <= e.b[b][3] * 100 then
                    e.i[b] = e.i[b] or {}
                    e.i[b][item] = drops
                end
            end
        elseif kind == "s" and npc then
            local k, items = tonumber(fields[2]), {}
            for i = 3, #fields do
                local item, drops = fields[i]:match("^(%d+):(%d+)$")
                item, drops = tonumber(item), tonumber(drops)
                if item and drops and k and drops <= k then items[item] = drops end
            end
            if k and k >= 1 and k <= 1000000 and next(items) then
                n = n + 1
                if n > DT_RELAY_MOBS then return {}, {} end
                skins[npc] = { k = k, i = items }
            end
        end
    end
    return mobs, skins
end


-- One source as text, in the shapes its receivers store
local function RelayText(key, pause)
    local kind, id = key:sub(1, 1), key:sub(3)
    if key == "c:" .. CS.data.install then return Share:Serialize(RELAY_MAX_TEXT, pause) end
    if kind == "c" then
        return CS.data.peers[id] and SerializeSource(CS.data.peers[id], false, RELAY_MAX_TEXT, pause)
    end
    if kind == "l" then
        if id == CS.data.install then return Share:Serialize(RELAY_MAX_TEXT, pause) end
        if CS.data.peers[id] then return SerializeSource(CS.data.peers[id], false, RELAY_MAX_TEXT, pause) end
        return CS.data.lean[id] and Unpack(CS.data.lean[id].packed)
    end
    if kind == "t" then return SerializeDT(id) end
    -- whole: the built-in records too, which a receiver on another release may lack
    local peer = CS:GetModule("Listener").FullFD(id)
    if not peer then return nil end
    local counts, gather = CS:GetModule("Listener").UnpackFD(peer)
    return SerializeSource({ counts = counts, gather = gather }, false, RELAY_MAX_TEXT, pause)
end

-- A copy we read, compressed as compact copies keep it
function Share.Compacted(peer, pause)
    return Pack(SerializeSource(peer, false, RELAY_MAX_TEXT, pause))
end

-- Sends one source, as text if already built (false: nothing); onSent runs once its last piece is out. Returns how
-- many pieces, or nil when there is nothing
function Share:SendRelay(chatType, target, key, onSent, text)
    if text == nil then text = RelayText(key) end
    local data = text and text ~= "" and Pack(text)
    if not data then return nil end
    local n = math.max(1, math.ceil(#data / RELAY_CHUNK))
    local head = ("Y%s,%s,%d,%s,"):format(VERSION, CS.data.install, HeldStamp(key), key)
    for i = 1, n do
        Send(chatType, target, head .. i .. "," .. n .. "," .. data:sub((i - 1) * RELAY_CHUNK + 1, i * RELAY_CHUNK), "BULK",
            i == n and onSent or nil)
    end
    return n
end

-- One source goes out at a time, so relays share the send rate fairly and never crowd out hellos and requests
local pushQueue, pushing = {}, nil
local PUSH_QUEUE = 1000

local function Gone(t, target)
    return t == "WHISPER" and CS.IsUnreachable(target)
end

-- A holder on another ruleset is asked over the channel, naming their install, and answers there for everyone
local function ViaChannel(h)
    return h.t == "WHISPER" and channelOk and h.install ~= nil and CS.IsElsewhere(h.target)
end

local function Reachable(h)
    return not Gone(h.t, h.target) or ViaChannel(h)
end

local pushWaits = false
local function PushNext()
    -- no new source starts in a lockdown: its pieces would only fill what is held back
    if pushQueue[1] and not pushing and CS.MessagingBlocked() then
        if not pushWaits then
            pushWaits = true
            C_Timer.After(5, function()
                pushWaits = false
                PushNext()
            end)
        end
        return
    end
    while not pushing and pushQueue[1] do
        local job = table.remove(pushQueue, 1)
        -- one already known gone is skipped: their pieces would be dropped unsent, and nothing would report back
        if not Gone(job.t, job.target) then
            pushing = job
            local built = false
            local function Done()
                if pushing ~= job then return end
                pushing = nil
                PushNext()
            end
            -- built a few ms a frame: our own data took up to 21 ms in one go. Sent only if still this one's turn
            CS:InFrames("Relay build", function(pause)
                local text = RelayText(job.key, pause)
                built = true
                if pushing ~= job then return end
                local n = Share:SendRelay(job.t, job.target, job.key, Done, text or false)
                -- a whisper to someone who left never reports back: move on after the time its pieces need
                if n then C_Timer.After(60 + n, Done) else Done() end
            end)
            -- a build that failed would hold every later one
            C_Timer.After(60, function() if not built then Done() end end)
        end
    end
end

-- Someone became unreachable: what was queued for them goes, and the source going out to them now stops
local function PushesGone()
    for i = #pushQueue, 1, -1 do
        if Gone(pushQueue[i].t, pushQueue[i].target) then table.remove(pushQueue, i) end
    end
    if pushing and Gone(pushing.t, pushing.target) then
        pushing = nil
        PushNext()
    end
end

local function Push(t, target, key)
    for _, job in ipairs(pushQueue) do
        if job.target == target and job.key == key then return end
    end
    if #pushQueue >= PUSH_QUEUE then return end
    pushQueue[#pushQueue + 1] = { t = t, target = target, key = key }
    PushNext()
end

-- A copy that arrived is read ARRIVE_MS of each frame, one at a time in order: a big one took 15 ms in one go.
-- Share.arriving.Read(key, stamp, read, store) runs read(pause), then store with what it returned, in one go
do
    local ARRIVE_MS = 3
    local queue, stamps, ticker = Share.arriving.queue, Share.arriving.stamps, nil

    local function Arrive()
        local a = queue[1]
        if not a then
            ticker:Cancel()
            ticker = nil
            return
        end
        a.stop = debugprofilestop() + ARRIVE_MS
        -- the coroutine stands in for pcall, which can't pause: an error ends this copy only
        local ok, err = coroutine.resume(a.co)
        if ok and coroutine.status(a.co) ~= "dead" then return end
        if queue[1] == a then table.remove(queue, 1) end
        if stamps[a.key] == a.stamp then stamps[a.key] = nil end
        if not ok then geterrorhandler()(err) end
    end

    function Share.arriving.Read(key, stamp, read, store)
        local a = { key = key, stamp = stamp }
        local function Pause()
            if debugprofilestop() >= a.stop then coroutine.yield() end
        end
        a.co = coroutine.create(function() store(read(Pause)) end)
        queue[#queue + 1] = a
        if stamp > (stamps[key] or 0) then stamps[key] = stamp end
        ticker = ticker or C_Timer.NewTicker(0, CS.Profile("Received copies", Arrive))
    end
end

-- A relayed source arrived whole: stored like its owner's own transfer, and only when newer than what we hold, checked
-- again once read. done() runs once one is stored. Paused, it calls the functions themselves, as ReadPeer does
do
    local Parse = Share.Parse
    function Share:StoreRelay(key, stamp, text, sender, install, solo, done)
        local kind, id = key:sub(1, 1), key:sub(3)
        -- an install's own uncut data may replace the cut copy its older-style reply left at the same stamp; a smaller
        -- Drop Tables copy may still hold mobs we lack
        local function Newer()
            local held = HeldStamp(key)
            return Real(key, stamp) and not (stamp < held and kind ~= "t") and not (stamp == held and id ~= install)
                and not (kind == "l" and CS.data.peers[id])
        end
        local function Stored()
            Tally(heard.relayed, kind)
            heard.lastAt = GetTime()
            if done then done() end
        end
        if not Newer() then return end
        if kind == "t" then
            CS:GetModule("Listener").StoreDT(id, Share.ParseDT(text))
            return Stored()
        end
        Share.arriving.Read(key, stamp, function(pause)
            if kind == "f" then
                local counts, _, _, _, _, gather = Parse(text, pause)
                return counts, gather
            end
            -- no "from": the data is the install's own, so two relays of it never pass for two players
            local read = ReadPeer(text, { stamp = stamp, relayed = sender, at = time() }, pause)
            if kind == "c" and Newer() then Share.Precompact(id, read.size, pause) end
            -- a compact one is read as we keep a whole copy, so its names are in our language
            return read, kind == "l" and Pack(SerializeSource(read, false, RELAY_MAX_TEXT, pause)) or nil
        end, function(read, more)
            if not Newer() then return end
            if kind == "c" then
                StorePeer(id, read, solo)
            elseif kind == "l" then
                local copy = { stamp = stamp, at = time(), relayed = sender }
                Share.PreRead(copy, read)
                StoreLean(id, read, copy, solo, more)
            else
                CS:GetModule("Listener").StoreFD(id, stamp, read, more)
            end
            Stored()
        end)
    end
end

-- "A": someone holds a source; they become one of its holders, asked in turn with the rest
function Share:RelayOffered(key, stamp, faction, install, chatType, sender, bnAccount)
    if not ValidKey(key) or (faction ~= "" and faction ~= MyFaction()) then return end
    if key:sub(1, 1) == "l" then leanSenders[sender or ("bn:" .. tostring(bnAccount))] = true end
    local t, target = ReplyTarget(chatType, sender, bnAccount)
    self:Offer(key, stamp, t, target, sender or ("bn:" .. tostring(bnAccount)), install)
    self:PullNext()
end

-- Channel answers go a gap apart; one asked for sooner waits its turn, its asker still waiting for it
function channelWaiting.Send(key)
    local q = channelWaiting
    if key then q[#q + 1] = key end
    if q.waits or not q[1] then return end
    if not channelOk then
        for i = #q, 1, -1 do q[i] = nil end
        return
    end
    local wait = lastChannelRelay + CHANNEL_RELAY_GAP - GetTime()
    if wait > 0 then
        q.waits = true
        return C_Timer.After(wait, function()
            q.waits = false
            q.Send()
        end)
    end
    lastChannelRelay = GetTime()
    Push("CHANNEL", channelId, table.remove(q, 1))
    q.Send()
end

-- "W": sources go out one at a time through the queue, which paces them; the same source to the same player once
-- per five minutes
function Share:RelayAsked(key, have, chatType, sender, bnAccount)
    local ours = key == "c:" .. CS.data.install or key == "l:" .. CS.data.install
    if (not ValidKey(key) and not ours) or not Wanted(key, HeldStamp(key), have) then return end
    local now = GetTime()
    local channel = chatType == "CHANNEL"
    -- one answer on the channel reaches everyone in it, so it goes once per five minutes per source, a minute apart
    if channel and (not channelOk or #channelWaiting >= channelWaiting.max) then return end
    local who = (channel and "CHANNEL" or sender or ("bn:" .. tostring(bnAccount))) .. key
    if now - (relayAnswered[who] or -999) < 300 then return end
    -- one per source asked for, all evening: the ones past their five minutes go now and then
    if not relayAnswered[who] then
        relayAnswers = relayAnswers + 1
        if relayAnswers > 500 then
            relayAnswers = 0
            for k, at in pairs(relayAnswered) do
                if now - at >= 300 then relayAnswered[k] = nil else relayAnswers = relayAnswers + 1 end
            end
        end
    end
    relayAnswered[who] = now
    heard.relays = heard.relays + 1
    if channel then return channelWaiting.Send(key) end
    local t, target = ReplyTarget(chatType, sender, bnAccount)
    Push(t, target, key)
end

-- Digests -------------------------------------------------------------------------
-- Like Details' guild sync: "S" lists every source we hold with its stamp, ours included. Whoever reads it asks for
-- each source the list holds newer, one at a time and each from one holder only, and answers with its own list once,
-- so both sides fill in. Digests start only with players answering us directly, so a crowded channel never floods
-- a newcomer.
local DIGESTS = 6               -- digests we send per REPLY_WINDOW seconds
local digestsSent = {}          -- GetTime() of recent digests

-- Every source we hold, ours first, by key: { key = stamp }, and the keys newest first. pause() between sources
local function Holdings(pause)
    local mine = CS.data.countsStamp or 0
    local stamps = { ["c:" .. CS.data.install] = mine, ["l:" .. CS.data.install] = mine }
    -- sorted as text, newest first: a compare function took most of the time
    local order = { ["c:" .. CS.data.install] = "0", ["l:" .. CS.data.install] = "0" }
    -- Drop Tables stamps in one pass, taken now: one walk of every mob per install took 20 ms
    local dt = DTStamps()
    for _, key in ipairs(Sources()) do
        local kind, id = key:sub(1, 1), key:sub(3)
        -- a copy may go while we wait for the next frame
        local held = kind == "c" and CS.data.peers[id] or kind == "l" and CS.data.lean[id]
            or kind == "f" and CS.data.bridges.fdSaved[id]
        stamps[key] = kind == "t" and (dt[id] or 0) or HeldStamp(key)
        order[key] = ("1%011.0f"):format(4e9 - (held and held.at or 0))
        pause()
    end
    local sorted = {}
    for key, stamp in pairs(stamps) do
        if stamp > 0 then sorted[#sorted + 1] = order[key] .. key end
    end
    table.sort(sorted)
    local keys = {}
    for i, s in ipairs(sorted) do keys[i] = s:sub(s:sub(1, 1) == "0" and 2 or 13) end
    return stamps, keys
end

-- Built a few ms a frame, as relays are: in one go it took up to 24 ms
function Share:SendDigest(t, target, install)
    local now = GetTime()
    while digestsSent[1] and now - digestsSent[1] > REPLY_WINDOW do table.remove(digestsSent, 1) end
    if digested[install] or #digestsSent >= DIGESTS then return false end
    digested[install] = true
    digestsSent[#digestsSent + 1] = now
    CS:InFrames("Digest build", function(pause)
        local stamps, keys = Holdings(pause)
        local parts = {}
        for i, key in ipairs(keys) do
            parts[i] = key .. ":" .. stamps[key]
            pause()
        end
        local data = Pack(table.concat(parts, ";"))
        if not data then return end
        local n = math.max(1, math.ceil(#data / RELAY_CHUNK))
        local head = ("S%s,%s,%d,"):format(VERSION, CS.data.install, CS.data.countsStamp or 0)
        for i = 1, n do
            pause()
            Send(t, target, head .. i .. "," .. n .. "," .. data:sub((i - 1) * RELAY_CHUNK + 1, i * RELAY_CHUNK), "BULK")
        end
        Tally(heard.digests, "sent")
    end)
    return true
end

-- Pulls ---------------------------------------------------------------------------
-- Each source to ask for keeps up to HOLDERS players who offered it, and each holder is asked for one source at a
-- time, up to PULLING holders at once: a holder sends at its own ChatThrottleLib rate, so asking several is faster
-- while nobody sends faster. As in libtorrent, a silent holder is given up on and the source goes to its next holder;
-- an unreachable holder's sources wait until they are back.
local jobs, jobOf = {}, {}      -- sources to ask for, in order, and by key: { key, holders = { h, ... }, active = h }
local active = {}               -- [who] = { job, h, at = GetTime() of the ask or its last piece, got = a piece came }
local holderInstall = {}        -- [who] = install, for holders whose digest we read
local reached = {}              -- [sender] = true once a whisper, guild or group message came from them this session
local sameRuleset = {}          -- [sender] = true once they said they play our ruleset this session
-- [install] = { sender, have }: counts asked of by whisper; a failed whisper means another ruleset or logged off, and
-- the ask goes to the channel, which reaches every ruleset
local requested = {}
local PULLS, HOLDERS, PULLING = 2000, 3, 6
local FIRST_WAIT, IDLE_WAIT, TRIES = 120, 60, 2
local REASK = 305               -- a holder answers one source once per five minutes (RelayAsked)
Share.snubbed = {}              -- [who] = GetTime() they last let an ask run out sending nothing; a field, no local left

local function RemoveJob(job)
    jobOf[job.key] = nil
    for i = #jobs, 1, -1 do
        if jobs[i] == job then
            table.remove(jobs, i)
            break
        end
    end
end

-- A player we don't hold and have no room for: fetching one would only push another out, to be fetched again later
local function NoRoom(key)
    local kind, id = key:sub(1, 1), key:sub(3)
    if kind == "c" then return not CS.data.peers[id] and not Fits(PEER_ROOM) end
    if kind == "l" then return not CS.data.lean[id] and not LeanFits(LEAN_ROOM) end
    if kind == "t" then return not CS:GetModule("Listener").HoldsDT(id) and not Room("t") end
    return kind == "f" and not CS.data.bridges.fdSaved[id] and not Room("f")
end

-- A holder offers a source: a new job, or one more holder for it
function Share:Offer(key, stamp, t, target, who, install)
    if not ValidKey(key) then return end
    if not Real(key, stamp) then return end
    Offered(key, who, install)
    local kind, id = key:sub(1, 1), key:sub(3)
    if kind == "c" and not CS.data.peers[id] and NoRoom(key) then
        if not leanSenders[who] then return end
        kind, key = "l", "l:" .. id
    end
    if kind == "l" and CS.data.peers[id] then return end
    -- the release already holds it: fetched, it would only push another out
    if kind == "l" and Baked(id, { stamp = stamp }) then return end
    if not Wanted(key, stamp, HeldStamp(key)) or not Due(key) or Fetched(key, stamp) or NoRoom(key) then return end
    local job = jobOf[key]
    if not job then
        if #jobs >= PULLS then return end
        job = { key = key, holders = {} }
        jobs[#jobs + 1], jobOf[key] = job, job
    end
    for _, h in ipairs(job.holders) do
        if h.who == who then
            h.stamp, h.t, h.target, h.install = stamp, t, target, install
            return
        end
    end
    if #job.holders < HOLDERS then
        job.holders[#job.holders + 1] = { who = who, t = t, target = target, stamp = stamp, tries = 0, install = install }
    end
end

function Share:Ask(job, h)
    h.askedAt = GetTime()
    job.active = h
    local channel = Gone(h.t, h.target)
    active[h.who] = { job = job, h = h, at = h.askedAt, channel = channel }
    local ask = ("W%s,%s,%d,%s"):format(VERSION, CS.data.install, HeldStamp(job.key), job.key)
    -- older versions read "key,install" as no key they hold, and stay silent
    if channel then
        Send("CHANNEL", channelId, ask .. "," .. h.install)
    else
        Send(h.t, h.target, ask)
    end
    Tally(heard.asked, "relay")
end

-- Sources held by one player are asked for first, then those two hold, then three, so the ones many hold stay for
-- the rest; each free holder takes the first it holds. A source only one player vouches for must fit their SOLO_MAX
-- and free room.
function Share:PullNext()
    local now, busy, solo, room, emptied, onChannel = GetTime(), 0, nil, {}, false, false
    local SNUB_FOR = 900 -- a snubbed holder busy elsewhere may be free again after a while
    local function Snubbed(who)
        local at = Share.snubbed[who]
        return at ~= nil and now - at < SNUB_FOR
    end
    -- snubbed holders take one ask at a time, so they never fill the slots the others answer in
    local snubbedBusy = 0
    for who, a in pairs(active) do
        busy = busy + 1
        onChannel = onChannel or a.channel
        if Snubbed(who) then snubbedBusy = snubbedBusy + 1 end
    end
    -- everyone on the channel hears each piece, so only one source is asked for there at a time
    local last, skipped = false, false
    local function Free(h)
        local snubbed = Snubbed(h.who)
        if not last and (h.silent and Gone(h.t, h.target) or snubbed) then
            skipped = true
            return false
        end
        return not active[h.who] and Reachable(h) and not (onChannel and Gone(h.t, h.target))
            and (not h.askedAt or now - h.askedAt >= REASK) and not (snubbed and snubbedBusy > 0)
    end
    dtBatch = true
    -- a second pass only when silent or snubbed holders were passed over; a silent one waits for a free channel there
    for pass = 1, 2 do
        if pass == 2 then
            if not skipped then break end
            last = true
        end
        for count = 1, HOLDERS do
            for _, job in ipairs(jobs) do
                if busy >= PULLING then break end
                if not job.active and #job.holders == count then
                    local free = false
                    for _, h in ipairs(job.holders) do free = free or Free(h) end
                    -- held stamps are looked up only for sources someone can be asked for now: Drop Tables sums are costly
                    if free then
                        local held = HeldStamp(job.key)
                        for n = #job.holders, 1, -1 do
                            local h = job.holders[n]
                            if not Wanted(job.key, h.stamp, held) or not Due(job.key) or Fetched(job.key, h.stamp)
                                or NoRoom(job.key) then
                                table.remove(job.holders, n)
                            end
                        end
                        emptied = emptied or not job.holders[1]
                        local trusted = held > 0 or Corroborated(job.key)
                        for _, h in ipairs(job.holders) do
                            local ok = trusted
                            if not ok and Free(h) then
                                local kind = job.key:sub(1, 1)
                                solo = solo or SoloCounts()
                                if room[kind] == nil then room[kind] = Room(kind) end
                                ok = (solo[h.who] or 0) < SOLO_MAX and room[kind]
                            end
                            if ok and Free(h) then
                                self:Ask(job, h)
                                busy = busy + 1
                                onChannel = onChannel or active[h.who].channel
                                if Snubbed(h.who) then snubbedBusy = snubbedBusy + 1 end
                                break
                            end
                        end
                    end
                end
                emptied = emptied or not job.holders[1]
            end
        end
    end
    -- sources no holder is left for, in one pass
    if emptied then
        local kept = {}
        for _, job in ipairs(jobs) do
            if job.holders[1] then kept[#kept + 1] = job else jobOf[job.key] = nil end
        end
        jobs = kept
    end
    dtBatch = nil
    self:PullTimer()
end

-- A check every ten seconds while anything waits: silent holders, and holders free again after REASK
function Share:PullTimer()
    local need = jobs[1] ~= nil or next(active) ~= nil
    if need and not self.pullTicker then
        self.pullTicker = self:ScheduleRepeatingTimer("PullTick", 10)
    elseif not need and self.pullTicker then
        self:CancelTimer(self.pullTicker)
        self.pullTicker = nil
    end
end

-- 120 seconds for the first piece, the holder may be serving others first; then 60 after each piece of any source
function Share:PullTick()
    local now = GetTime()
    for who, a in pairs(active) do
        if now - a.at > (a.got and IDLE_WAIT or FIRST_WAIT) then self:PullEnd(who, 1) end
    end
    self:PullNext()
end

-- A source for debug lines: whose data it is, by name where we know it
local function SourceText(key)
    local kind, id = key:sub(1, 1), key:sub(3)
    if kind == "c" or kind == "l" then
        local copy = CS.data.peers[id] or CS.data.lean[id]
        return copy and copy.from and CS:DebugPlayer(copy.from) .. "'s data" or "a Craftseeker user's data"
    end
    if kind == "t" then
        local name = CS:GetModule("Listener").DTSender(id)
        return name and CS:DebugPlayer(name) .. "'s counts" or "a player's counts"
    end
    return "another loot addon user's counts"
end

-- An ask ended without the source: after TRIES they are no holder of it any more
function Share:PullEnd(who, tries)
    local a = active[who]
    if not a then return end
    active[who], a.job.active = nil, nil
    a.h.tries = a.h.tries + tries
    -- silent through a whole wait: their other sources go to other holders first, as libtorrent does with a snubbed
    -- peer, until they send anything or a hello; asked anyway when nobody else is free
    if tries > 0 and not a.got and not a.channel then Share.snubbed[who] = GetTime() end
    if a.h.tries >= TRIES and a.channel and not a.got then
        -- our channel asks may not reach them: they stay, asked when no other channel ask can go
        a.h.tries, a.h.silent = 0, true
        CS:Debug("%s didn't send %s; asked again when the channel is free", CS:DebugSender(who), SourceText(a.job.key))
    elseif a.h.tries >= TRIES then
        for i, h in ipairs(a.job.holders) do
            if h == a.h then
                table.remove(a.job.holders, i)
                break
            end
        end
        CS:Debug("%s didn't send %s; its other holders are asked", CS:DebugSender(who), SourceText(a.job.key))
    end
end

-- The source arrived, from whichever holder: its job is done, and the holder asked for it is free
function Share:PullDone(key)
    local job = jobOf[key]
    if not job then return end
    if job.active then active[job.active.who] = nil end
    RemoveJob(job)
    self:PullNext()
end

-- Holders who became unreachable: their asks end with no try counted, their sources wait for them or go to other
-- holders, and their digest is taken again once they are back
function Share:HoldersGone()
    -- a whispered ask to someone now known to play another ruleset ends too; the channel asks them next
    for who, a in pairs(active) do
        if not Reachable(a.h) or Gone(a.h.t, a.h.target) and not a.channel then self:PullEnd(who, 0) end
    end
    for who, install in pairs(holderInstall) do
        if CS.IsUnreachable(who) then digested[install] = nil end
    end
    for install, r in pairs(requested) do
        if CS.IsUnreachable(r.sender) then
            requested[install] = nil
            self:AskOnChannel(install, r.have)
        end
    end
    PushesGone()
    self:PullNext()
end

-- Their counts asked for on the channel, naming their install; they broadcast to everyone at most once per
-- BROADCAST_EVERY, and every release since relays answers it
function Share:AskOnChannel(install, have)
    if not channelOk then return end
    channelAsked[install] = GetTime()
    Send("CHANNEL", channelId, ("Q%s,%s,%d,%s,z,d"):format(VERSION, CS.data.install, have, install))
    Tally(heard.asked, "channel")
end

-- Their digest arrived whole: they become a holder of each source they list newer than ours, and get ours once
function Share:DigestReceived(text, install, chatType, sender, bnAccount)
    local t, target = ReplyTarget(chatType, sender, bnAccount)
    local who = sender or ("bn:" .. tostring(bnAccount))
    holderInstall[who] = install
    if text:find("l:", 1, true) then leanSenders[who] = true end
    Tally(heard.digests, "received")
    -- read a few ms a frame: in one go it took up to 12 ms. Drop Tables stamps are taken once, as a batch would
    CS:InFrames("Digest read", function(pause)
        local dt = DTStamps()
        for key, stamp in text:gmatch("([cftl]:%w+):(%d+)") do
            dtBatch = dt
            self:Offer(key, tonumber(stamp), t, target, who, install)
            dtBatch = nil
            pause()
        end
        self:SendDigest(t, target, install)
        self:PullNext()
    end)
end

-- The pieces of one transfer, by slot and sender; the whole text once every piece is in. Two players write the same
-- source differently, and one who starts over after a while may too, so their pieces never join
local function Assemble(slot, who, stamp, kind, i, n, chunk)
    slot = slot .. "\0" .. who
    local now, inc = GetTime(), incoming[slot]
    if not inc or inc.stamp ~= stamp or inc.kind ~= kind or inc.n ~= n or now - inc.at > INCOMING_TTL then
        local open, oldest = 0, nil
        incoming[slot] = nil
        for key, other in pairs(incoming) do
            if now - other.at > INCOMING_TTL then
                incoming[key] = nil
            else
                open = open + 1
                if not oldest or other.at < incoming[oldest].at then oldest = key end
            end
        end
        if open >= INCOMING_MAX then incoming[oldest] = nil end
        inc = { stamp = stamp, n = n, parts = {}, got = 0, kind = kind, at = now }
        incoming[slot] = inc
    end
    if not inc.parts[i] then
        -- a transfer expires once it goes quiet, so a large one still arriving is never dropped
        inc.parts[i], inc.got, inc.at = chunk, inc.got + 1, now
    end
    if inc.got < inc.n then return nil end
    incoming[slot] = nil
    return table.concat(inc.parts)
end

function Share:OnMessage(msg, chatType, sender, bnAccount)
    if not Enabled() then return end
    local kind, version, install, stamp, rest = msg:match("^(%a)(%d+),(%x+),(%d+),?(.*)$")
    stamp = tonumber(stamp)
    -- our own ping coming back proves the channel carries addon messages
    if kind == "P" and chatType == "CHANNEL" and install == CS.data.install and stamp == pingToken then
        channelOk = true
        CS:Debug("sharing channel %s works (self-test passed)", CHANNEL)
        self:Hello()
        return
    end
    if not kind or version ~= VERSION or install == CS.data.install or not stamp then return end
    local peers = CS.data.peers
    -- Battle.net messages carry an account number, not a name
    local who = sender or ("bn:" .. tostring(bnAccount))
    if kind == "H" then
        -- hellos go out at login: a holder who left mid-ask may be back, as a reconnect clears libtorrent's snub
        Share.snubbed[who] = nil
        -- a same-faction hello on the channel from someone whispers reach, by this session or by ruleset: back online
        if chatType == "CHANNEL" and rest == MyFaction() and (reached[sender] or sameRuleset[sender]) then
            CS.Reachable(sender)
        end
        Tally(heard.hellos, chatType)
        heard.installs[install] = true
        local opposite = chatType == "CHANNEL" and rest ~= "" and rest ~= MyFaction()
        if rest ~= "" and rest ~= MyFaction() then heard.opposite[install] = true end
        -- whispers reach neither the opposite faction nor another ruleset: those go over the channel
        local viaChannel = opposite or (chatType == "CHANNEL" and CS.IsUnreachable(sender))
        local now = GetTime()
        local greet, ask = Answers(install, chatType, opposite, viaChannel)
        -- they have newer counts than we stored: ask once per stamp, a few peers a minute, and one we don't hold only
        -- while there is room
        while requests[1] and now - requests[1] > 60 do table.remove(requests, 1) end
        local have = HeldStamp("c:" .. install)
        -- one being read in counts as held
        if ask and stamp > math.max(have, Share.arriving.stamps["c:" .. install] or 0) and Real("c:", stamp)
            and ValidKey("c:" .. install) and asked[install] ~= stamp and #requests < REQUESTS
            and (not Crowded(chatType, sender) or Due("c:" .. install)) and not NoRoom("c:" .. install) then
            asked[install] = stamp
            requests[#requests + 1] = now
            if viaChannel then
                self:AskOnChannel(install, have)
            else
                local t, target = ReplyTarget(chatType, sender, bnAccount)
                -- ",z": we read compressed data; ",d": we read relays, so send yours uncut as one
                Send(t, target, "R" .. VERSION .. "," .. CS.data.install .. "," .. have .. ",z,d")
                Tally(heard.asked, t == "BN" and "Battle.net" or "whisper")
                if t == "WHISPER" and chatType == "CHANNEL" then requested[install] = { sender = sender, have = have } end
                -- and tell them about ours, so both sides catch up
                if greet then
                    Greet(t, target)
                    greeted[install] = true
                end
            end
        end
        -- a player answering us directly: our digest, so each side asks the other for what it lacks
        if (chatType == "WHISPER" or chatType == "BN") and not digested[install] then
            local t, target = ReplyTarget(chatType, sender, bnAccount)
            self:SendDigest(t, target, install)
        end
        -- hellos go out only at login and after new loot, so a peer already online would never hear about ours
        if not greeted[install] and greet then
            if (chatType == "WHISPER" or chatType == "BN") and now - lastHello < GREET_ECHO then
                greeted[install] = true
            elseif not viaChannel then
                greeted[install] = true
                Greet(ReplyTarget(chatType, sender, bnAccount))
            elseif channelOk and now - lastChannelHello > GREET_GAP then
                greeted[install], lastChannelHello = true, now
                Greet("CHANNEL", channelId)
            end
        end
    elseif kind == "M" then
        -- their ruleset, sent before their hello: another one is reached over the channel only; the same one means a
        -- failed whisper was them logging off
        local theirs, ours = tonumber(rest), CS.Ruleset()
        if theirs and ours and sender then
            CS.SetRuleset(sender, theirs ~= ours)
            sameRuleset[sender] = theirs == ours or nil
            heard.elsewhere[install] = theirs ~= ours or nil
        end
    elseif kind == "V" then
        -- a newer release in someone's hands: one line a session, held until combat ends
        if not newerSeen and IsRelease(rest) and IsRelease(addonVersion) and Newer(rest, addonVersion) then
            newerSeen = rest
            if UnitAffectingCombat("player") then
                self:RegisterEvent("PLAYER_REGEN_ENABLED", "TellNewerVersion")
            else
                self:TellNewerVersion()
            end
        end
    elseif kind == "Q" then
        -- asked on the channel for our data: everyone listening gets it, so once per BROADCAST_EVERY at most
        local target = rest:match("^(%x+)")
        local now = GetTime()
        if chatType == "CHANNEL" and target then AskHeard(target) end
        if chatType == "CHANNEL" and target == CS.data.install and channelOk and (CS.data.countsStamp or 0) > stamp
            and now - lastBroadcast > BROADCAST_EVERY then
            lastBroadcast = now
            heard.broadcasts = heard.broadcasts + 1
            CS:Debug("sending our counts on the channel, for players a whisper can't reach")
            -- ",d": the asker reads relays, so ours goes uncut as one; older askers get the cut broadcast
            if rest:find(",d", 1, true) then
                Push("CHANNEL", channelId, "c:" .. CS.data.install)
            else
                self:SendData("CHANNEL", channelId, true)
            end
        end
    elseif kind == "R" then
        -- everyone on the channel may ask at once: a few replies per ten minutes, one per player per five
        local now = GetTime()
        while replies[1] and now - replies[1] > REPLY_WINDOW do table.remove(replies, 1) end
        if (CS.data.countsStamp or 0) > stamp and now - (answered[who] or -999) > 300 and #replies < REPLIES then
            answered[who] = now
            replies[#replies + 1] = now
            local t, target = ReplyTarget(chatType, sender, bnAccount)
            heard.replies = heard.replies + 1
            CS:Debug("sending our counts to %s (%s)", CS:DebugSender(who), chatType)
            -- ",d": they read relays, so ours goes uncut as one; older versions get the cut reply
            if rest:find(",d", 1, true) then
                Push(t, target, "c:" .. CS.data.install)
            else
                self:SendData(t, target, rest == "z")
            end
        end
    elseif kind == "A" then
        local key, faction = rest:match("^([^,]+),?(%a*)$")
        if key and key ~= "c:" .. install then self:RelayOffered(key, stamp, faction, install, chatType, sender, bnAccount) end
    elseif kind == "W" then
        -- on the channel only the holder it names answers
        local key, holder = rest:match("^([^,]+),?(%x*)$")
        if key and (chatType ~= "CHANNEL" or holder == CS.data.install) then
            self:RelayAsked(key, stamp, chatType, sender, bnAccount)
        end
    elseif kind == "Y" then
        local key, i, n, chunk = rest:match("^([^,]+),(%d+),(%d+),(.*)$")
        i, n = tonumber(i), tonumber(n)
        if not key or not i or not n or n > RELAY_MAX_PARTS or i < 1 or i > n or not ValidKey(key) then return end
        -- any piece from a holder shows they are still sending
        if active[who] then active[who].at, active[who].got = GetTime(), true end
        Share.snubbed[who] = nil
        local text = Assemble("y" .. key, who, stamp, kind, i, n, chunk)
        if not text then return end
        text = Unpack(text)
        if not text then
            -- unreadable: the holder we asked is one no more, and the next is asked; one we didn't ask changes nothing
            local h = jobOf[key] and jobOf[key].active
            if h and h.who == who then
                local seen = relayFetched[key] or {}
                relayFetched[key] = seen
                if seen[h.stamp] ~= true then seen[h.stamp] = (seen[h.stamp] or 0) + 1 end
                self:PullEnd(who, TRIES)
                self:PullNext()
            end
            return
        end
        -- a source only this sender vouches for: within their share, and only into free room
        local solo = HeldStamp(key) == 0 and not Corroborated(key) and key ~= "c:" .. install
        if solo and not ((SoloCounts()[who] or 0) < SOLO_MAX and Room(key:sub(1, 1))) then
            if jobOf[key] and jobOf[key].active and jobOf[key].active.who == who then self:PullEnd(who, TRIES) end
            self:PullNext()
            return
        end
        relayFetched[key] = relayFetched[key] or {}
        relayFetched[key][stamp] = true
        self:StoreRelay(key, stamp, text, sender, install, solo, function()
            if solo and HeldStamp(key) > 0 then CS.data.solo[key] = who end
        end)
        if key:sub(1, 2) == "c:" then requested[key:sub(3)] = nil end
        self:PullDone(key)
    elseif kind == "S" then
        local i, n, chunk = rest:match("^(%d+),(%d+),(.*)$")
        i, n = tonumber(i), tonumber(n)
        if not i or not n or n > 200 or i < 1 or i > n then return end
        local text = Assemble("s" .. install, who, stamp, kind, i, n, chunk)
        text = text and Unpack(text)
        if text then self:DigestReceived(text, install, chatType, sender, bnAccount) end
    elseif kind == "D" or kind == "Z" then
        local i, n, chunk = rest:match("^(%d+),(%d+),(.*)$")
        i, n = tonumber(i), tonumber(n)
        if not i or not n or n > 200 or i < 1 or i > n then return end
        local text = Assemble(install, who, stamp, kind, i, n, chunk)
        if text then
            -- this older format is cut short, and others asking for it reach us too: never over an equal or newer copy
            if not Real("c:", stamp) or stamp <= math.max(HeldStamp("c:" .. install), Share.arriving.stamps["c:" .. install] or 0)
                or not ValidKey("c:" .. install) or NoRoom("c:" .. install)
                or not peers[install] and not CS.AllowNewPeer(sender or tostring(bnAccount), NEW_PER_SENDER) then return end
            -- older versions compress with LibDeflate; the game's own decompression reads it, limited as relays are,
            -- where LibDeflate in Lua has no output limit and one crafted piece could stall the game
            if kind == "Z" then
                text = Unpack(text)
                if not text then return end
            end
            Tally(heard.data, chatType)
            heard.lastAt = GetTime()
            CS:Debug("counts received from %s (%s)", CS:DebugSender(who), chatType)
            CS.data.solo["c:" .. install], requested[install] = nil, nil  -- its owner sent it: vouched for
            Share.arriving.Read("c:" .. install, stamp, function(pause)
                return ReadPeer(text, { stamp = stamp, from = sender, at = time() }, pause)
            end, function(read)
                if stamp > HeldStamp("c:" .. install) then StorePeer(install, read) end
            end)
        end
    end
end

function Share:TellNewerVersion()
    self:UnregisterEvent("PLAYER_REGEN_ENABLED")
    CS:Print(("version %s is out, you have %s."):format(newerSeen, addonVersion))
end

function Share:CHAT_MSG_ADDON(_, prefix, msg, chatType, sender)
    if CS.IsSecret(prefix, msg, chatType, sender) or prefix ~= PREFIX or type(msg) ~= "string" then return end
    if chatType ~= "CHANNEL" then
        CS.Reachable(sender)
        reached[sender] = true
    end
    self:OnMessage(msg, chatType, sender)
end

function Share:BN_CHAT_MSG_ADDON(_, prefix, msg, _, bnAccount)
    if CS.IsSecret(prefix, msg, bnAccount) or prefix ~= PREFIX or type(msg) ~= "string" then return end
    self:OnMessage(msg, "BN", nil, bnAccount)
end

-- Lines for /cs status: whether the channel works, and what was heard and sent this session. Labels gold, numbers white
local GOLD, WHITE = "|cffffd100", "|cffffffff"
local function N(n) return WHITE .. n .. "|r" end
local ROUTES = { BN = "Battle.net", WHISPER = "whisper", CHANNEL = "channel", PARTY = "party", RAID = "raid",
    GUILD = "guild", INSTANCE_CHAT = "instance", ["BATTLE.NET"] = "Battle.net" }
local SOURCES = { c = { "player", "players" }, f = { "loot addon user", "loot addon users" },
    t = { "Drop Tables user", "Drop Tables users" } }

-- "3 channel, 2 guild": routes by their game names, sources by what they are
local function Breakdown(t, names)
    local out = {}
    for key, n in pairs(t) do
        local name = names and (names[key] or { "other", "other" })
            or ROUTES[key:upper()] or ROUTES[key] or key:lower():gsub("_", " ")
        if type(name) == "table" then name = n == 1 and name[1] or name[2] end
        out[#out + 1] = N(n) .. " " .. name
    end
    table.sort(out)
    return #out > 0 and table.concat(out, ", ") or "none"
end

local function Count(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
end

local function Sum(t)
    local n = 0
    for _, v in pairs(t) do n = n + v end
    return n
end

-- "3 min ago": when data last came in
local function Ago(at)
    local s = GetTime() - at
    if s < 60 then return "just now" end
    if s < 3600 then return N(math.floor(s / 60)) .. " min ago" end
    return N(math.floor(s / 3600)) .. " h ago"
end

-- /cs status: whether sharing works and what it brought. Like other sync addons' status, a label and a short
-- fragment per line, no sentences: a wrapped line loses the indent in a chat frame. Zero counts stay out.
-- full adds the debug lines without the setting, for /cs report
function Share:Status(full)
    -- a command in gold, as /cs help shows commands
    local state = not Enabled() and "Off, " .. GOLD .. "/cs share|r turns it on"
        or channelOk == false and "On, but the channel carries no addon data this session; guild, group and friends still share"
        or not channelId and "On, joining channel"
        or channelOk and ("On, channel %s"):format(N(channelId))
        or ("On, testing channel %s"):format(N(channelId))
    local function L(label) return GOLD .. label .. ":|r " end
    local opposite, elsewhere = Count(heard.opposite), Count(heard.elsewhere)
    local direct, via = Sum(heard.data), Sum(heard.relayed)
    local sent = heard.replies + heard.broadcasts + heard.relays
    local wait = BROADCAST_EVERY - (GetTime() - lastBroadcast)
    local peers, lean = Count(CS.data.peers), Count(CS.data.lean)
    local lines = {
        L("Sharing") .. state .. ", " .. (MyFaction() == "H" and "Horde" or "Alliance"),
        L("Players") .. N(Count(heard.installs)) .. " heard"
            .. (opposite > 0 and (", %s on opposite faction"):format(N(opposite)) or "")
            .. (elsewhere > 0 and (", %s on another ruleset"):format(N(elsewhere)) or ""),
        L("Saved") .. N(peers) .. (peers == 1 and " player's data" or " players' data")
            .. (lean > 0 and ", " .. N(lean) .. " more kept compact" or ""),
        L("Session") .. N(direct + via) .. " received, " .. N(sent) .. " sent"
            .. (heard.lastAt and ", last " .. Ago(heard.lastAt) or "")
            .. (wait > 0 and heard.broadcasts > 0 and (", next broadcast in %s min"):format(N(math.ceil(wait / 60))) or ""),
    }
    local away = 0
    for _, job in ipairs(jobs) do
        local near = false
        for _, h in ipairs(job.holders) do near = near or Reachable(h) end
        if not near then away = away + 1 end
    end
    if #jobs > 0 then
        lines[#lines + 1] = L("Waiting") .. (away == 0 and N(#jobs) .. " to fetch"
            or away == #jobs and N(away) .. ", players out of reach"
            or N(#jobs) .. ", " .. N(away) .. " with players out of reach")
    end
    if #pushQueue > 0 then lines[#lines + 1] = L("Sending") .. N(#pushQueue) end
    if full or CS.data.settings.debug then
        local asks, asking = {}, 0
        for _ in pairs(active) do asking = asking + 1 end
        local own = (heard.asked.whisper or 0) + (heard.asked["Battle.net"] or 0)
        if own > 0 then asks[#asks + 1] = N(own) .. " own data" end
        if heard.asked.relay then asks[#asks + 1] = N(heard.asked.relay) .. " others' data" end
        if heard.asked.channel then asks[#asks + 1] = N(heard.asked.channel) .. " channel" end
        lines[#lines + 1] = L("Heard") .. Breakdown(heard.hellos)
        lines[#lines + 1] = L("Asked") .. (#asks > 0 and table.concat(asks, ", ") or "none")
        lines[#lines + 1] = L("Received") .. N(direct) .. " own data, " .. N(via) .. " others' data"
        if via > 0 then lines[#lines + 1] = L("Others' data") .. Breakdown(heard.relayed, SOURCES) end
        lines[#lines + 1] = L("Syncs") .. N(heard.digests.received or 0) .. " in, " .. N(heard.digests.sent or 0) .. " out"
        lines[#lines + 1] = L("Asking") .. N(asking) .. " now"
    end
    return lines
end

-- The hidden channel reaches Craftseeker users who share no guild, group or friends list
function Share:JoinChannel()
    if not Enabled() or channelId or channelOk == false then return end
    CS.JoinHidden(CHANNEL, function() self:ChannelJoined() end)
end

function Share:ChannelJoined()
    channelId = CS.ChannelNumber(CHANNEL)
    if not channelId then return end
    CS.HideChannel(CHANNEL)
    local token = math.random(100000, 999999)
    pingToken = token
    -- the wait starts once the ping leaves: messaging lockdown can hold it back for a whole boss fight
    Send("CHANNEL", channelId, "P" .. VERSION .. "," .. CS.data.install .. "," .. token, nil, function()
        self:ScheduleTimer("ChannelChecked", 20, token)
    end)
end

-- No ping back: this client doesn't carry addon messages there, so the channel is left until the next login
function Share:ChannelChecked(token)
    if token ~= pingToken or channelOk or not channelId then return end
    CS:Debug("sharing channel %s carries no addon messages; left until the next login", CHANNEL)
    channelOk, channelId = false, nil
    CS.LeaveHidden(CHANNEL)
end

-- The settings checkbox and /cs share: leave at once; join and announce at most once a minute, so flipping the switch
-- never floods the channel, the guild, the group or friends
local APPLY_GAP = 60
local lastOn = -APPLY_GAP
function Share:Apply()
    if self.pendingOn then
        self:CancelTimer(self.pendingOn)
        self.pendingOn = nil
    end
    if Enabled() then
        local wait = lastOn + APPLY_GAP - GetTime()
        if wait > 0 then
            self.pendingOn = self:ScheduleTimer("Apply", wait)
            return
        end
        lastOn = GetTime()
        self:JoinChannel()
        self:Hello()
    else
        -- turned off and on again, the channel gets another try
        CS.LeaveHidden(CHANNEL)
        channelId, channelOk = nil, nil
    end
end

function Share:GROUP_JOINED()
    roster = nil
    self:ScheduleTimer("Hello", 5)
end

function Share:OnEnable()
    -- the id several installs were given mixed their counts: ours moves to a new one, and none held under it stays
    if not CS.data.install or CS.data.install == CS.CLASHED_INSTALL then CS.data.install = CS.NewInstallID() end
    CS.data.peers[CS.CLASHED_INSTALL], CS.data.lean[CS.CLASHED_INSTALL] = nil, nil
    -- a date from a clock that was far ahead: others refuse it
    if CS.IsFuture(CS.data.countsStamp or 0) then CS:News() end
    Share.Trim()
    Share.TrimLean()
    CS.PruneUnreachable()
    for key in pairs(CS.data.solo) do
        if HeldStamp(key) == 0 then CS.data.solo[key] = nil end
    end
    -- the hook runs inside a chat filter: the work waits for the next frame, once per burst of errors
    CS.onUnreachable = function()
        if self.goneQueued then return end
        self.goneQueued = true
        C_Timer.After(0, function()
            self.goneQueued = false
            self:HoldersGone()
        end)
    end
    CS.onReachable = function() self:PullNext() end
    addonVersion = C_AddOns.GetAddOnMetadata("Craftseeker", "Version")
    C_Timer.After(10, function() ScanAreas(1) end)
    C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
    self:RegisterEvent("CHAT_MSG_ADDON")
    self:RegisterEvent("BN_CHAT_MSG_ADDON")
    self:RegisterEvent("GROUP_JOINED")
    self:RegisterBucketEvent("GROUP_ROSTER_UPDATE", 3, "RosterChanged")
    self:RegisterBucketEvent({ "FRIENDLIST_UPDATE", "BN_FRIEND_INFO_CHANGED" }, 5, "FriendsChanged")
    self:RosterChanged()
    self:ScheduleTimer("JoinChannel", 8)
    self:ScheduleTimer("Hello", 30)
    self:ScheduleRepeatingTimer("HelloIfChanged", HELLO_EVERY)
    self:ScheduleTimer("Advertise", 60)
    self:ScheduleRepeatingTimer("Advertise", ADVERT_EVERY)
end
