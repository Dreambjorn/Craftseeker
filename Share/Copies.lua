-- Craftseeker sharing: the copies of other installs we keep, whole or compact, and the room they take
local _, CS = ...
local Share = CS:GetModule("Share")
local private = Share.private

local Pack, Unpack, KeepNames, Bytes, ReadPeer = private.Pack, private.Unpack, private.KeepNames, private.Bytes,
    private.ReadPeer

local PEERS_MAX = 8 * 1024 * 1024 -- bytes of memory all installs we keep may take: a few hundred players
local PEER_MAX = 3 * 1024 * 1024  -- and one of them: the longest text a real one sends takes less
local PEER_ROOM = 128 * 1024      -- bytes that must be free before a new one is asked for: nearly all take less
local PEER_SILENT = 7 * 86400     -- one that sent nothing new for this long may make room for a new one
-- Players without room for a whole copy are kept compact: the same data, as compressed text, about 4 KB each, so some
-- 2,600 fit. Updated daily, or 15 s per copy held, so updates stay near 200 B/s
local LEAN_MAX = 10 * 1024 * 1024 -- bytes all compact copies may take: each read one holds some 50 KB of memory
local LEAN_ROOM = 16 * 1024       -- bytes that must be free before a new one is asked for
local LEAN_EVERY, LEAN_PER_COPY = 86400, 15
local leanCount = 0               -- compact copies held, at the last trim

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
-- in the frame share, the last read standing meanwhile. One copy took 12 ms, so each pauses mid-read
local leanFull, leanFullFor, leanReading, leanShort, leanLight, leanNpcs, leanLightFor

-- A compact copy's loot as flat lists in its entry, so totals never read it again; names follow the client's language.
-- c: npc, opened, n, then n item and drops pairs; g: kind, id, profession, tries, name, n, then n pairs
local Lists, Kept, Enough, Slim
do
    local LOOT_FORMAT, NAMES_FORMAT = 1, 0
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

    -- Whether the built-in data stands in for this copy's loot, as CS:Installs picks it
    local function Spare(install, l)
        local b = CS.BUILTIN_INSTALLS and CS.BUILTIN_INSTALLS[install]
        return b ~= nil and (l.stamp or 0) <= b[1]
    end

    -- Whether an entry holds all its loot is asked for: its lists, or the names alone where the built-in data stands in
    function Enough(install, l)
        local loot = l.loot
        return Kept(l) or type(loot) == "table" and loot.v == NAMES_FORMAT and loot.locale == GetLocale() and Spare(install, l)
    end

    -- Lists nothing reads leave the entry, but for the nodes' and chests' names DropWrongNames looks at: of 404 copies
    -- they took 2 MB of the saved file and 9 MB of memory. A release without that install has the text read again
    function Slim(install, l)
        if not Kept(l) or not Spare(install, l) then return end
        local g, names, i = l.loot.g, {}, 1
        while g[i] do
            if g[i] == "g" and g[i + 4] then
                for _, v in ipairs({ "g", g[i + 1], false, false, g[i + 4], 0 }) do names[#names + 1] = v end
            end
            i = i + 6 + 2 * g[i + 5]
        end
        l.loot = { v = NAMES_FORMAT, locale = l.loot.locale, c = {}, g = names }
    end
end

-- A read copy also kept as the game's CBOR: decoding 482 took 38 ms, reading their texts 1.7 s. The text is read again once
-- anything its reading depends on changes: that code, the built-in data it uses, the language, the client. Not with each
-- release, as most bring new counts only. READ_FORMAT forces it by hand
local Saved, Save
do
    local READ_FORMAT = 5
    -- of the reading code: the data repository's tools/read_rules.py writes it, its tests check it
    local READ_RULES = "968c44f6de"
    -- reading code that gives every copy as an earlier one did goes by that one's: no client reads them all again
    local SAME_AS = { ["968c44f6de"] = "ff833fee00" }
    local function Key()
        return table.concat({ READ_FORMAT, SAME_AS[READ_RULES] or READ_RULES, CS.READ_DATA or "?", GetLocale(),
            (select(2, GetBuildInfo())) }, ":")
    end
    local function Decode(data)
        return C_EncodingUtil.DeserializeCBOR(C_EncodingUtil.DecompressString(data))
    end

    function Save(l, copy)
        -- read while the game named no zones, it would lack them for good
        if not C_Map.GetAreaInfo(1) then return end
        local ok, data = pcall(C_EncodingUtil.SerializeCBOR, copy)
        data = ok and data and C_EncodingUtil.CompressString(data)
        l.read = data and { key = Key(), data = data } or nil
    end

    -- the copy, or nil when its text must be read: none kept, an old one, or one that won't decode
    function Saved(l)
        local read = l.read
        if type(read) ~= "table" or read.key ~= Key() or type(read.data) ~= "string" then return nil end
        local ok, copy = pcall(Decode, read.data)
        if ok and type(copy) == "table" then return copy end
        l.read = nil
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
    local head = loot.nameless and 4 or 5 -- the built-in installs' lists hold no names
    while g[i] do
        used = used + 1
        local e = gr[used]
        if e then wipe(e.i) else e = { i = {} } gr[used] = e end
        e.p, e.k, e.n = g[i + 2] or nil, g[i + 3] or nil, head == 5 and g[i + 4] or nil
        local last = i + head + 2 * g[i + head]
        for j = i + head + 1, last, 2 do e.i[g[j]] = g[j + 1] end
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

-- A read copy's details as LeanDetails keeps them, its creatures' texts added to lines: [npc] = pieces of its
-- "who<tab>text" lines, to join; whole lines made first took a sixth longer. Without lines, the details alone; pause is
-- called as it goes: one copy's texts took 10.9 ms
local function AddLight(install, copy, copies, lines, pause)
    copies[install] = { stamp = copy.stamp, from = copy.from, objects = copy.objects, objectPins = copy.objectPins,
        fish = copy.fish, prices = copy.prices, trainers = copy.trainers, trainerPrices = copy.trainerPrices,
        quests = copy.quests, proven = copy.proven, costs = copy.costs, learned = copy.learned }
    if not lines then return end
    local head, n = (copy.from or install) .. "\t", 0
    local nextHead = "\n" .. head
    for npc, text in pairs(copy.npcs or {}) do
        local list = lines[npc]
        if list then
            local at = #list
            list[at + 1], list[at + 2] = nextHead, text
        else
            lines[npc] = { head, text }
        end
        n = n + 1
        if pause and n % 64 == 0 then pause() end
    end
end

-- Each runs whole for one copy, unpaused, so /cs profiler shows them apart
local UnpackOne, SavedOne, SaveOne, ListsOne = CS.Profile("Copy unpack", Unpack), CS.Profile("Copy decode", Saved),
    CS.Profile("Copy save", Save), CS.Profile("Copy lists", Lists)
local ReadOne, WalkOne = CS.Profile("Copy read", coroutine.resume), CS.Profile("Copy walks", coroutine.resume)

local ReadLean
do
    local readFrom = {} -- [install] = the CS.data.lean entry its copy in leanFull was read from
    local lightOf       -- the leanFull the kept details were made from
    local preread = setmetatable({}, { __mode = "k" }) -- [entry] = its copy, read as it arrived

    -- A compact copy that arrived read: its entry's text reads the same, but for the order of some names
    function Share.PreRead(entry, copy)
        preread[entry] = copy
    end

    -- A compact copy as read, with its loot: nil while entry l isn't the one read
    function private.LeanWhole(install, l)
        local copy = leanFull and readFrom[install] == l and leanFull[install]
        if not copy or not Kept(l) then return nil end
        local whole = setmetatable({}, { __index = copy })
        whole.counts, whole.gather, whole.misses = Share.LootView(l, {})
        return whole
    end

    function ReadLean()
        if leanReading == leanVersion then return end
        local version, list, out, from, i, phase = leanVersion, {}, {}, {}, 0, "read"
        local last, lastFrom = leanFull or {}, readFrom
        -- then LeanDetails' details, unless kept for this version: in one go they took 21 ms of a frame
        local light = leanLightFor ~= version or not leanLight
        local copies, lines, npcs, names = {}, {}, {}, {}
        -- Details kept from the last read are redone only for the copies that changed since: redoing all of them took
        -- 40 ms and 6.7 MB for each copy that arrived. A creature's text is joined again only when a copy changed it
        local baseLight, baseNpcs = leanLight, leanNpcs
        local since = light and baseLight and baseNpcs and leanFull and lightOf == leanFull
        local changed, dirty = {}, {}
        -- the copy being read: errors end it as pcall would, and it can pause, which pcall can't
        local stop, reader, readerAt, readerFrom, piece
        local function Pause()
            if debugprofilestop() >= stop then coroutine.yield() end
        end
        -- work over a whole list, run before the next step and paused as it goes: copying every creature's text in
        -- one step took 12 ms. Its tables are this read's own, or ones no one changes meanwhile
        local function Piece(fn)
            local n = 0
            piece = coroutine.create(function()
                fn(function()
                    n = n + 1
                    if n % 256 == 0 then Pause() end
                end)
            end)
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
            -- more of it while the player waits on the compendium's first index, which waits for these
            stop = CS:FrameShare("compact copies", CS.indexHurry)
            if not stop then return C_Timer.After(0, Step) end
            repeat
                if piece then
                    local ok, err = WalkOne(piece)
                    if not ok or coroutine.status(piece) == "dead" then
                        piece = nil
                        if not ok then geterrorhandler()(err) end
                    end
                elseif reader then
                    local ok, copy = ReadOne(reader)
                    if not ok or coroutine.status(reader) == "dead" then
                        if ok then
                            if not Enough(readerAt, readerFrom) then
                                readerFrom.loot = ListsOne(copy)
                                Slim(readerAt, readerFrom)
                            end
                            copy.counts, copy.gather, copy.misses = nil, nil, nil
                            readerFrom.damaged = readerFrom.damaged or copy.damaged
                            SaveOne(readerFrom, copy)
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
                            if not Enough(install, l) then
                                l.loot = ListsOne(copy)
                                Slim(install, l)
                            end
                            copy.counts, copy.gather, copy.misses = nil, nil, nil
                            SaveOne(l, copy)
                            out[install], from[install] = copy, l
                        else
                            -- the kept form lacks counts, so only beside kept loot lists
                            local copy = Enough(install, l) and SavedOne(l)
                            if copy then
                                copy.stamp, copy.at, copy.from, copy.relayed = l.stamp, l.at, l.from, l.relayed
                                out[install], from[install] = copy, l
                            else
                                local text = UnpackOne(l.packed)
                                local peer = { stamp = l.stamp, at = l.at, from = l.from, relayed = l.relayed }
                                if text then
                                    reader = coroutine.create(function() return ReadPeer(text, peer, Pause) end)
                                    readerAt, readerFrom = install, l
                                end
                            end
                        end
                    end
                elseif phase == "details" then
                    i = i + 1
                    local install = list[i]
                    local copy = install and out[install]
                    if not install then
                        phase, i = since and "dirty" or "join", 0
                        Piece(function(pause)
                            if since then
                                -- copies gone: their creatures' texts change too
                                for old, c in pairs(last) do
                                    if not out[old] then changed[#changed + 1] = { was = c } end
                                    pause()
                                end
                            else
                                for npc in pairs(lines) do
                                    names[#names + 1] = npc
                                    pause()
                                end
                            end
                        end)
                    elseif not since then
                        if copy then
                            piece = coroutine.create(function() AddLight(install, copy, copies, lines, Pause) end)
                        end
                    elseif copy then
                        if copy == last[install] and baseLight[install] then
                            copies[install] = baseLight[install]
                        else
                            AddLight(install, copy, copies)
                            changed[#changed + 1] = { now = copy, was = last[install] }
                        end
                    end
                elseif phase == "dirty" then
                    i = i + 1
                    local c = changed[i]
                    if c then
                        -- a creature both copies hold alike keeps its text: 83% of those in the copies that arrive
                        local now, was = c.now and c.now.npcs or {}, c.was and c.was.npcs or {}
                        local renamed = c.now and c.was and c.now.from ~= c.was.from
                        for npc, text in pairs(now) do
                            if renamed or was[npc] ~= text then dirty[npc] = true end
                        end
                        for npc in pairs(was) do
                            if not now[npc] then dirty[npc] = true end
                        end
                    elseif not next(dirty) then
                        npcs, phase = baseNpcs, "done"
                    else
                        phase, i = "rejoin", 0
                        -- a new table: the creature cache tells what changed by comparing it with the last
                        Piece(function(pause)
                            for npc, text in pairs(baseNpcs) do
                                npcs[npc] = text
                                pause()
                            end
                            for npc in pairs(dirty) do
                                names[#names + 1] = npc
                                pause()
                            end
                        end)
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
                    if npc then npcs[npc] = table.concat(lines[npc]) else phase = "done" end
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
            if Enough(install, l) then out[install] = l else missing = true end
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

-- Whether the compact copies were read this session, an older read counting too; starts the read if they weren't
function Share.LeanRead()
    if not next(CS.data.lean) then return true end
    if leanFullFor ~= leanVersion then ReadLean() end
    return leanFull ~= nil
end

-- All but their counts and gathering, by install, kept until they change; their creatures as one text each,
-- "who<tab>text" a line per player: a thousand players' texts apart would take megabytes
function Share.LeanDetails()
    local read = Share.LeanCopies()
    if (leanLightFor ~= leanVersion or not leanLight) and (leanFullFor == leanVersion or not next(CS.data.lean)) then
        local copies, lines = {}, {}
        for install, copy in pairs(read) do AddLight(install, copy, copies, lines) end
        leanNpcs = {}
        for npc, list in pairs(lines) do leanNpcs[npc] = table.concat(list) end
        leanLight, leanLightFor = copies, leanVersion
    end
    return leanLight or {}
end

-- Whether they hold every copy as it is now, none still to be read
function Share.LeanCurrent()
    return not next(CS.data.lean) or leanFullFor == leanVersion and leanLightFor == leanVersion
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
                            relayed = peer.relayed, damaged = peer.damaged }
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

-- Drops the node and chest names known to be wrong from the copies we hold, whole and compact: versions before 1.9.0
-- could save a healed player's name for one. Run at login, before anything adds the copies up. The first time the game's
-- "Unknown" for creatures and class trainers' spells taken for recipes go too: what arrives since comes without them, and
-- it takes reading every text
function Share.DropWrongNames()
    local first = not CS.data.copiesCleaned
    CS.data.copiesCleaned = true
    for _, peer in pairs(CS.data.peers) do
        if first then CS:DropSpellNamed(peer) end
        for npc, text in pairs(first and peer.npcs or {}) do
            local name, rest = text:match("^([^,]*)(,.*)$")
            if name and not CS.RealName(name) then peer.npcs[npc] = rest end
        end
        for id, e in pairs(peer.gather and peer.gather.g or {}) do
            if e.n and CS:IsWrongObjectName(id, e.n) then e.n = nil end
        end
    end
    for install, l in pairs(CS.data.lean) do
        -- its lists tell whether its text has one: reading every text would take seconds
        local g, wrong, i = Enough(install, l) and l.loot.g or {}, false, 1
        while g[i] do
            if g[i] == "g" and g[i + 4] and CS:IsWrongObjectName(g[i + 1], g[i + 4]) then g[i + 4], wrong = false, true end
            i = i + 6 + 2 * g[i + 5]
        end
        local text = (wrong or first) and Unpack(l.packed)
        wrong = wrong or text and text:find("," .. UNKNOWNOBJECT .. ",", 1, true)
        local clean = wrong and text and Share.WithoutWrongNames(text) or text
        clean = first and clean and Share.WithoutSpellNamed(clean) or clean
        -- its kept reading goes with the old text
        if clean ~= text then l.packed, l.read = Pack(clean) or l.packed, nil end
        Slim(install, l)
    end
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

-- for Relay, which reads and clears through these what changes here
function private.GetNumCompactCopies() return leanCount end
function private.InvalidateRoomUsage() usedAt = nil end
private.PEER_ROOM, private.LEAN_ROOM, private.LEAN_EVERY, private.LEAN_PER_COPY = PEER_ROOM, LEAN_ROOM, LEAN_EVERY,
    LEAN_PER_COPY
private.Baked, private.Fits, private.LeanFits, private.StorePeer, private.StoreLean = Baked, Fits, LeanFits, StorePeer,
    StoreLean
