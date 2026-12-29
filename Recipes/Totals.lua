-- Craftseeker recipes: drop and gathering rates summed from every source, built in the background
local _, CS = ...
local private = CS.private
local AceEvent = private.AceEvent

-- An install's counts, gathering and misses; the Share files load after this one
local function LootView(peer, pool, part)
    return CS:GetModule("Share").LootView(peer, pool, part)
end

local sharedTotals, sharedFrom, fdTotals, fdFrom, dtTotals, dtFrom, dtGrowth, dtCopies
local ownTotals, ownFrom, ownBuiltFor
local totalsFor = {} -- [source] = the version it was built for
local everything = 0  -- changes of everything at once (CountsChanged with no source): the shared sums add up again
local SOURCES = { "shared", "fd", "dt" }

-- The installs baked into this release (BUILTIN_INSTALLS) as compact copies hold theirs, read through LootView: unpacked
-- into tables they took 46 MB more
local baked, bakedFrom
function CS:BakedInstalls()
    if baked and bakedFrom == self.BUILTIN_INSTALLS then return baked end
    baked, bakedFrom = {}, self.BUILTIN_INSTALLS
    for install, t in pairs(self.BUILTIN_INSTALLS or {}) do
        baked[install] = { stamp = t[1], loot = { c = t[2], g = t[3], nameless = true } }
    end
    return baked
end

-- The creatures built-in installs gathered from (kind "k"), or nodes ("g"), into set
function CS:AddBakedGathered(kind, set)
    for _, b in pairs(self:BakedInstalls()) do
        local g, i = b.loot.g, 1
        while g[i] do
            if g[i] == kind then set[g[i + 1]] = true end
            i = i + 5 + 2 * g[i + 4]
        end
    end
end

local NONE = {}

-- Every other Craftseeker player's copy, whole or loot-only, by install; a loot-only one with its details only
local copies, copiesFor
function CS:Copies()
    local lean = self:GetModule("Share").LeanDetails()
    if not next(lean) then return self.data.peers end
    local version = self.sourceVersion and self.sourceVersion.shared or 0
    if copies and copiesFor == version then return copies end
    copies, copiesFor = {}, version
    for install, peer in pairs(self.data.peers) do copies[install] = peer end
    for install, l in pairs(lean) do copies[install] = copies[install] or l end
    return copies
end

-- The copies that hold each item in these books, read once before the compendium asks it of every reagent: walking them
-- all each time took a third of its build. Forgotten after it, as the lists take a megabyte
local HELD_BOOKS = { "fish", "prices", "costs" }
local holders
local function HoldersKept(self, all)
    return holders ~= nil and holders.copies == all
        and holders.version == (self.sourceVersion and self.sourceVersion.shared or 0)
end

-- Adds a copy to those that hold an item, once
local function AddHolder(book, itemID, peer)
    local list = book[itemID]
    if not list then
        list = {}
        book[itemID] = list
    end
    if list[#list] ~= peer then list[#list + 1] = peer end
end

function CS:ReadHolders(pause)
    local all = self:Copies()
    if HoldersKept(self, all) then return end
    local h = { copies = all, version = self.sourceVersion and self.sourceVersion.shared or 0,
        quests = {}, objects = {}, vendors = {} }
    -- listed first: a copy may arrive while this pauses
    local list = {}
    for _, peer in pairs(all) do list[#list + 1] = peer end
    for _, name in ipairs(HELD_BOOKS) do h[name] = {} end
    for _, peer in ipairs(list) do
        for _, name in ipairs(HELD_BOOKS) do
            for itemID in pairs(peer[name] or {}) do AddHolder(h[name], itemID, peer) end
        end
        for _, q in pairs(peer.quests or {}) do
            for itemID in pairs(q.i) do AddHolder(h.quests, itemID, peer) end
        end
        for id in pairs(peer.objects or {}) do AddHolder(h.objects, id, peer) end
        for id in pairs(peer.objectPins or {}) do AddHolder(h.objects, id, peer) end
        pause()
    end
    holders = h
end

function CS:ForgetHolders()
    holders = nil
end

-- The same for quests' rewards and catches alone, kept until a copy changes: reading them takes as long as one walk over
-- all copies, which every page asked for, and 170 KB
local fewHolders
local function FewHolders(self, all)
    local version = self.sourceVersion and self.sourceVersion.shared or 0
    local h = fewHolders
    if h and h.copies == all and h.version == version then return h end
    h = { copies = all, version = version, quests = {}, fish = {} }
    for _, peer in pairs(all) do
        for itemID in pairs(peer.fish or NONE) do AddHolder(h.fish, itemID, peer) end
        for _, q in pairs(peer.quests or NONE) do
            for itemID in pairs(q.i) do AddHolder(h.quests, itemID, peer) end
        end
    end
    fewHolders = h
    return h
end

function CS:HoldersRead()
    return holders ~= nil
end

-- For a loop over the copies that may hold an item in a book, in Copies' order: all of them for prices, costs and
-- objects unless ReadHolders ran
function CS:Holding(book, itemID)
    local all = self:Copies()
    if HoldersKept(self, all) then return ipairs(holders[book][itemID] or NONE) end
    if book == "quests" or book == "fish" then return ipairs(FewHolders(self, all)[book][itemID] or NONE) end
    return pairs(all)
end

-- The vendors in the copies' price texts of an item, a set not to change: read once while the copies are listed, as the
-- compendium asks twice an item. Players' texts repeat, and each is read once
function CS:HeldVendors(itemID)
    local kept = HoldersKept(self, self:Copies()) and holders.vendors
    if kept and kept[itemID] then return kept[itemID] end
    local out, read = {}, {}
    for _, peer in self:Holding("prices", itemID) do
        local text = peer.prices and peer.prices[itemID]
        if text and not read[text] then
            read[text] = true
            self.ReadPriceNpcs(text, out)
        end
    end
    if kept then kept[itemID] = out end
    return out
end

-- A compact copy's text for a creature, the first player's, or nil
function CS:LeanNpc(npc)
    return (self:GetModule("Share").LeanNpcs()[npc] or ""):match("^[^\n]*\t([^\n]*)")
end

-- Every other Craftseeker install once, so none count twice: its copy, whole or loot-only, or the baked one when that is
-- as new or newer, as the bake fills in what passed-on copies lost, or we never heard from it. Ours is counted apart, live.
-- Also the same by install
function CS:Installs()
    local out, by, held, me = {}, {}, {}, self.data.install
    for install, peer in pairs(self.data.peers) do held[install] = peer end
    for install, l in pairs(self:GetModule("Share").LeanLoot()) do held[install] = held[install] or l end
    local bakedNow = self:BakedInstalls()
    for install, peer in pairs(held) do
        local b = bakedNow[install]
        local pick = b and (peer.stamp or 0) <= b.stamp and b or peer
        out[#out + 1], by[install] = pick, pick
    end
    for install, b in pairs(bakedNow) do
        if install ~= me and not held[install] then out[#out + 1], by[install] = b, b end
    end
    return out, by
end

-- own: only this account's loot changed; source: "shared", "fd" or "dt" when only that one did; counted: its totals
-- already follow (CountFD)
function CS:CountsChanged(own, source, counted)
    self.countsVersion = (self.countsVersion or 0) + 1
    -- this account's own counts changed (or everything did): own indexes rebuild on their own version
    if own or not source then self.ownVersion = (self.ownVersion or 0) + 1 end
    if not own and not source then everything = everything + 1 end
    if not own then
        self.sourceVersion = self.sourceVersion or { shared = 0, fd = 0, dt = 0 }
        for _, s in ipairs(SOURCES) do
            if not source or (s == source and not counted) then self.sourceVersion[s] = self.sourceVersion[s] + 1 end
        end
        -- other players' proofs can list recipes anew
        if not source or source == "shared" then
            self:TallyProofsAheadSoon()
            self:RefillVisibilitySoon()
        end
    end
    AceEvent:SendMessage("CRAFTSEEKER_COUNTS")
end

-- True once per change of a source: the caller rebuilds what it keeps for it. A transfer brings other players' counts
-- a record at a time, so a source rebuilds at most every REBUILD_GAP seconds, and a redraw follows the last change.
local REBUILD_GAP = 10
local builtAt, redrawPending = {}, false
local Refresh -- rebuilds a sum already built in the background, with the warm-up below

local function Stale(self, built, source)
    local v = self.sourceVersion and self.sourceVersion[source] or 0
    if built[source] == v then return false end
    local at = builtAt[built] or {}
    builtAt[built] = at
    local now = GetTime()
    if at[source] and now - at[source] < REBUILD_GAP then
        if not redrawPending then
            redrawPending = true
            C_Timer.After(REBUILD_GAP - (now - at[source]) + 0.1, function()
                redrawPending = false
                AceEvent:SendMessage("CRAFTSEEKER_COUNTS")
            end)
        end
        return false
    end
    built[source], at[source] = v, now
    return true
end

local function Total(t, npc)
    local e = t[npc]
    if not e then
        e = { opened = 0, own = 0, items = {} }
        t[npc] = e
    end
    return e
end

-- What n of another player's tries or finds count for, out of all their tries of that source: 300 tries at most, so
-- nobody outweighs everyone else. Never rounded, so a rare find keeps its rate
local PLAYER_WEIGHT = 300
local function Weigh(n, tries)
    return tries > PLAYER_WEIGHT and n * PLAYER_WEIGHT / tries or n
end

-- Scraps, leathers and hides, which only skinning gives. Not all leather goods: Raptor Hide and Deviate Scale drop too.
-- Of 590 finds of these as loot (build 71139), all but 3 were on creatures players skin for that same item
local SKINS = {}
for _, item in ipairs({ 2934, 2318, 2319, 4234, 4304, 8170, 783, 4232, 4235, 8169, 8171, 249427, 249428 }) do
    SKINS[item] = true
end
CS.SKINS = SKINS

-- Corpses really looted in a record that may hold skinned ones too: 1.4.0 and earlier knew Skinning by its English name
-- only. Skinning gives one of SKINS 98% of the time (41,000 skinnings), so each find is one corpse
function CS.LootedCorpses(opened, items)
    local skins, most = 0, 0
    for item, n in pairs(items or {}) do
        if SKINS[item] then skins = skins + n elseif item ~= CS.CLAM_CORPSES then most = math.max(most, n) end
    end
    return skins > 0 and math.max(opened - skins, most) or opened
end

-- What is left of a sum once every part is out is rounding, far below the least one find can weigh (300 / 1,000,000)
local NOTHING = 1e-6

-- An install's creature records, but for those the bake found impossible beside everyone else's. They are kept and passed
-- on all the same, and the next bake judges them anew
local function Records(counts, install)
    local aside = install and (CS.BUILTIN_SET_ASIDE or NONE)[install]
    if not aside then return pairs(counts) end
    return function(_, npc)
        local c
        repeat npc, c = next(counts, npc) until not aside[npc]
        return npc, c
    end
end

-- sign -1 takes another player's counts out again; install: whose they are, nil for ours
local function AddCounts(into, from, counts, install, sign)
    local own = not install
    sign = sign or 1
    for npc, c in Records(counts, install) do
        local e, opened = Total(into, npc), CS.LootedCorpses(c.opened or 0, c.items)
        local tries = own and 0 or opened -- our own count in full
        e.opened = e.opened + sign * Weigh(opened, tries)
        if own then e.own = e.own + opened end
        e.name = e.name or c.name
        for item, drops in pairs(c.items or {}) do
            if not SKINS[item] then
                local n = (e.items[item] or 0) + sign * Weigh(drops, tries)
                if sign > 0 or n > NOTHING then
                    e.items[item] = n
                    from[item] = from[item] or {}
                    from[item][npc] = true
                else
                    e.items[item] = nil
                    local npcs = from[item]
                    if npcs then
                        npcs[npc] = nil
                        if not next(npcs) then from[item] = nil end
                    end
                end
            end
        end
        if sign < 0 and e.opened <= NOTHING and not next(e.items) then into[npc] = nil end
    end
end

-- The fields before the items of a record in Listener.lua's lists, the last how many items follow, two numbers each
CS.FD_HEAD = { creatures = 4, gathered = 6 }

-- One record of those lists into its totals, or out of them with sign -1
local function CountCreature(list, i, sign, totals, from)
    local npc, k, last = list[i], list[i + 2], i + 2 + 2 * list[i + 3]
    for j = i + 4, last, 2 do
        if SKINS[list[j]] then
            -- few records hold skins
            local items = {}
            for at = i + 4, last, 2 do items[list[at]] = list[at + 1] end
            k = CS.LootedCorpses(k, items)
            break
        end
    end
    local e = Total(totals, npc)
    e.opened = e.opened + sign * Weigh(k, k)
    for j = i + 4, last, 2 do
        local item = list[j]
        local drops = SKINS[item] and 0 or (e.items[item] or 0) + sign * Weigh(list[j + 1], k)
        local npcs = from[item]
        if drops > NOTHING then
            e.items[item] = drops
            if not npcs then
                npcs = {}
                from[item] = npcs
            end
            npcs[npc] = true
        else
            e.items[item] = nil
            if npcs then
                npcs[npc] = nil
                if not next(npcs) then from[item] = nil end
            end
        end
    end
    if e.opened <= NOTHING then totals[npc] = nil end
end

-- A player built into this release (BUILTIN_PLAYERS), as one we'd hold, or nil. Its records count where we hold none
-- of our own (Listener.lua)
-- into: a table to fill instead, read up to the nil after this list's end
local function ReadList(text, into)
    local list, n = into or {}, 0
    for v in text:gmatch("[^,]+") do
        n = n + 1
        list[n] = tonumber(v) or v
    end
    list[n + 1] = nil
    return list
end

function CS:BakedRev(origin)
    local b = self.BUILTIN_PLAYERS and self.BUILTIN_PLAYERS[origin]
    return b and b[1] or 0
end

function CS:BakedPlayer(origin)
    local b = self.BUILTIN_PLAYERS and self.BUILTIN_PLAYERS[origin]
    return b and { rev = b[1], creatures = ReadList(b[2]), gathered = ReadList(b[3]) } or nil
end

-- The sums below build into new tables that nothing reads until they are done. pause comes from the warm-up
-- (CS:WarmUp): it may hold the work to the next frame, and answers true once the work is no longer wanted
local PAUSE_EVERY = 16 -- records between looks at the clock

-- The built-in players' finished sums (BUILTIN_PLAYER_SUMS), only with the players they were made of. Adding all 2,144
-- up at each login took half of the warm-up
local function Summed(self)
    local sums = self.BUILTIN_PLAYER_SUMS
    return sums and sums.of == self.BUILTIN_PLAYERS and sums or nil
end

-- Each record of every other loot addon player once, through count: the built-in ones, and ours in their place where
-- we hold one. With summed the built-in ones are counted already, so those ours replace are taken out. field is 2 for
-- creatures, 3 for gathered. The lists are taken first, and anything changing them meanwhile goes through CountFD or
-- FDChanged, so a paused walk gives up. Returns true, or nil when given up
local function EachPlayer(self, kind, field, count, pause, summed)
    local head, held, n = self.FD_HEAD[kind], self.data.bridges.fdSaved, 0
    -- one table refilled for each built-in list: a new one each took 30 MB of garbage a session
    local lists, overs, buffer = {}, {}, {}
    for origin, b in pairs(self.BUILTIN_PLAYERS or {}) do
        local at, own = #lists + 1, held[origin] and held[origin][kind]
        if not summed or own and own[1] then lists[at], overs[at] = b[field], own end
    end
    local builtins = #lists
    for _, peer in pairs(held) do lists[#lists + 1] = peer[kind] end
    for at, list in ipairs(lists) do
        local over = overs[at]
        if over and over[1] then
            -- ours by creature, or by corpse or node kind, then id
            local by, i = { k = {}, g = {} }, 1
            while over[i] do
                if kind == "creatures" then by[over[i]] = true else by[over[i]][over[i + 1]] = true end
                i = i + head + 2 * over[i + head - 1]
            end
            over = by
        else
            over = nil
        end
        if type(list) == "string" then list = ReadList(list, buffer) end
        local i = 1
        while list[i] do
            local replaced = over and (kind == "creatures" and over[list[i]] or kind == "gathered" and over[list[i]][list[i + 1]])
            if summed and at <= builtins then
                if replaced then count(list, i, -1) end
            elseif not replaced then
                count(list, i, 1)
            end
            i = i + head + 2 * list[i + head - 1]
            n = n + 1
            if pause and n % PAUSE_EVERY == 0 and pause() then return nil end
        end
    end
    return true
end

-- What a shared sum read of each install, by install: copies are replaced whole, never changed, so the tables read then
-- still hold what was counted. Kept by the sum's table: { by = { [install] = part }, everything }
local partsOf = setmetatable({}, { __mode = "k" })
local function Part(peer)
    return { loot = peer.loot, counts = peer.counts, gather = peer.gather, misses = peer.misses }
end

-- Installs whose copy changed since parts were read: out with what was counted then, in as they are now. Adding every
-- player up again for each arrival made 2-5 MB of garbage a time. Paused between installs, never inside one
local function Changed(self, parts, apply, pause)
    local _, now = self:Installs()
    for install, part in pairs(parts) do
        local peer = now[install]
        if not (peer and part.loot == peer.loot and part.counts == peer.counts and part.gather == peer.gather
            and part.misses == peer.misses) then
            apply(part, -1, install)
            parts[install] = nil
            if pause and pause() then return nil end
        end
    end
    for install, peer in pairs(now) do
        if not parts[install] then
            apply(peer, 1, install)
            parts[install] = Part(peer)
            if pause and pause() then return nil end
        end
    end
    return true
end

local function SumShared(self, pause)
    local totals, from, pool, parts = {}, {}, {}, {}
    local _, by = self:Installs()
    for install, peer in pairs(by) do
        AddCounts(totals, from, LootView(peer, pool, "counts") or {}, install)
        parts[install] = Part(peer)
        if pause and pause() then return nil end
    end
    partsOf[totals] = { by = parts, everything = everything }
    return totals, from
end

-- The shared totals brought up to date in place, unlike the other sums: readers meanwhile see each install either
-- before or after
local function UpdateShared(self, pause)
    local totals, from, pool = sharedTotals, sharedFrom, {}
    local parts = partsOf[totals]
    if not parts or parts.everything ~= everything then return SumShared(self, pause) end
    local function Apply(peer, sign, install) AddCounts(totals, from, LootView(peer, pool, "counts") or {}, install, sign) end
    if Changed(self, parts.by, Apply, pause) then return totals, from end
end

-- The built-in creature sums into totals; nil when pause gave up
local function ReadCreatureSums(text, totals, from, pause)
    local list, n = {}, 0
    for record in text:gmatch("[^;]+") do
        ReadList(record, list)
        local npc, items, j = list[1], {}, 3
        while list[j] do
            local item = list[j]
            local npcs = from[item]
            if not npcs then
                npcs = {}
                from[item] = npcs
            end
            items[item], npcs[npc] = list[j + 1], true
            j = j + 2
        end
        totals[npc] = { opened = list[2], own = 0, items = items }
        n = n + 1
        if pause and n % PAUSE_EVERY == 0 and pause() then return nil end
    end
    return true
end

local function SumFD(self, pause)
    local totals, from = {}, {}
    local summed = Summed(self)
    if summed and not ReadCreatureSums(summed.creatures, totals, from, pause) then return nil end
    if EachPlayer(self, "creatures", 2, function(list, i, sign) CountCreature(list, i, sign, totals, from) end, pause, summed) then
        return totals, from
    end
end

-- Every Drop Tables install we hold, by creature: the live copy, or the built-in heard one where it has more kills;
-- nil once pause() says it is no longer wanted
local heardDT, heardFrom
local function DTCopies(self, pause)
    local live, b = self.data.bridges.dt, self.BUILTIN_DT_HEARD
    if not b then return live end
    if heardFrom ~= b then
        local heard = {}
        for npc, list in pairs(b) do
            local copies = {}
            for i = 1, #list, 2 do
                local c, r, j = { b = {}, i = {}, kills = 0 }, list[i + 1], 1
                while r[j] do
                    local bucket, n = r[j], r[j + 4]
                    c.b[bucket], c.kills = { r[j + 1], r[j + 2], r[j + 3] }, c.kills + r[j + 1]
                    c.i[bucket] = {}
                    for k = j + 5, j + 3 + 2 * n, 2 do c.i[bucket][r[k]] = r[k + 1] end
                    j = j + 5 + 2 * n
                end
                copies[self.BUILTIN_DT_IDS[list[i]]] = c
            end
            heard[npc] = copies
            if pause and pause() then return nil end
        end
        heardDT, heardFrom = heard, b
    end
    local out = {}
    for npc, origins in pairs(live) do out[npc] = origins end
    for npc, copies in pairs(heardDT) do
        local merged = {}
        for origin, o in pairs(live[npc] or {}) do merged[origin] = o end
        for origin, c in pairs(copies) do
            local held, k = merged[origin], 0
            for _, m in pairs(held and held.b or {}) do k = k + m[1] end
            if not held or c.kills > k then merged[origin] = c end
        end
        out[npc] = merged
        if pause and pause() then return nil end
    end
    return out
end

-- Drop Tables users' totals by creature, per opened corpse: for one creature they report 15% to 99% of corpses with
-- loot, so kills count for nothing. Paused, as the baked copies took 15 ms of a frame; the clock is read every DT_BATCH
local DT_BATCH = 32
local function SumDT(self, pause)
    if pause then
        local each, n = pause, 0
        pause = function()
            n = n + 1
            return n % DT_BATCH == 0 and each()
        end
    end
    local copies = DTCopies(self, pause)
    if not copies then return nil end
    local totals, from = {}, {}
    for npc, origins in pairs(copies) do
        local t = { opened = 0, items = {} }
        for _, o in pairs(origins) do
            for bucket, m in pairs(o.b) do
                t.opened = t.opened + m[3]
                for item, drops in pairs(o.i[bucket] or {}) do
                    if not SKINS[item] then
                        t.items[item] = (t.items[item] or 0) + drops
                        from[item] = from[item] or {}
                        from[item][npc] = true
                    end
                end
            end
        end
        totals[npc] = t
        if pause and pause() then return nil end
    end
    return { totals = totals, from = from, copies = copies }
end

local function KeepDT(sum)
    dtTotals, dtFrom, dtGrowth, dtCopies = sum.totals, sum.from, {}, sum.copies
end

-- What each install had of a creature when BUILTIN_DT was built: [install] = kills (all solo) or { [group size] = kills }
local builtDT = setmetatable({}, { __mode = "k" })
local function DTBuilt(self, base)
    if builtDT[base] then return builtDT[base] end
    local built = {}
    builtDT[base] = built
    for i = 5 + 2 * base[4], #base, 2 do
        local k = base[i + 1]
        if type(k) == "string" then
            local t = {}
            for bucket, n in k:gmatch("(%d+)=(%d+)") do t[tonumber(bucket)] = tonumber(n) end
            k = t
        end
        built[self.BUILTIN_DT_IDS[base[i]]] = k
    end
    return built
end

function CS:BuildTotals()
    if ownBuiltFor ~= self.ownVersion or not ownTotals then
        ownBuiltFor = self.ownVersion
        ownTotals, ownFrom = {}, {}
        AddCounts(ownTotals, ownFrom, self.data.counts)
    end
    if Stale(self, totalsFor, "shared") then
        local function Keep(t, f) sharedTotals, sharedFrom = t, f end
        if sharedTotals then Refresh(self, "totals shared", "shared", UpdateShared, Keep) else Keep(SumShared(self)) end
    end
    -- other loot addon players are added up once; from then on CountFD keeps them
    if Stale(self, totalsFor, "fd") then
        local function Keep(t, f) fdTotals, fdFrom = t, f end
        if fdTotals then Refresh(self, "totals fd", "fd", SumFD, Keep) else Keep(SumFD(self)) end
    end
    if Stale(self, totalsFor, "dt") then
        if dtTotals then Refresh(self, "totals dt", "dt", SumDT, KeepDT) else KeepDT(SumDT(self)) end
    end
end

-- What Drop Tables users gained of a creature since the build behind BUILTIN_DT: an install weighs 300 opened corpses
-- at most, and of each group size only the share of kills past what the build holds counts
local function DTGrowth(self, npc, base)
    if dtGrowth[npc] ~= nil then return dtGrowth[npc] end
    local g, built = { opened = 0, items = {} }, DTBuilt(self, base)
    for origin, o in pairs(dtCopies[npc] or {}) do
        local all = 0
        for _, m in pairs(o.b) do all = all + m[3] end
        local factor, known = all > PLAYER_WEIGHT and PLAYER_WEIGHT / all or 1, built[origin]
        if type(known) == "number" then known = { [1] = known } end
        for bucket, m in pairs(o.b) do
            local old = known and known[bucket] or 0
            local f = factor * (not known and 1 or m[1] > old and (m[1] - old) / m[1] or 0)
            if f > 0 then
                g.opened = g.opened + m[3] * f
                for item, drops in pairs(o.i[bucket] or {}) do
                    if not SKINS[item] then g.items[item] = (g.items[item] or 0) + drops * f end
                end
            end
        end
    end
    dtGrowth[npc] = g
    return g
end

-- Whether BUILTIN_DT lists the item's drops in full, so one missing there means none
function CS:DTCovered(itemID)
    if not self.BUILTIN_DT_ITEMS then return false end
    if not self.dtCovered then
        self.dtCovered = {}
        for _, item in ipairs(self.BUILTIN_DT_ITEMS) do self.dtCovered[item] = true end
    end
    return self.dtCovered[itemID] == true
end

-- Adds to a creature's entry what everyone counted of an item there: its drops and the corpses looted, ours apart.
-- A clam counts against the corpses looted since clams were counted, never every corpse: loot addons' live counts
-- leave clams out, so only the built-in rate and Craftseeker users' counts measure them
local function CountDrops(self, itemID, e)
    local dt, base = dtTotals[e.npc], self:DTCovered(itemID) and self.BUILTIN_DT and self.BUILTIN_DT[e.npc]
    local baseDrops = 0
    for i = 5, base and 4 + 2 * base[4] or 0, 2 do
        if base[i] == itemID then baseDrops = base[i + 1] end
    end
    local s, fd, own = sharedTotals[e.npc], fdTotals[e.npc], ownTotals[e.npc]
    if self.CLAM_ITEMS[itemID] then
        local since = self.CLAM_CORPSES
        e.drops = e.drops + (s and s.items[itemID] or 0) + (own and own.items[itemID] or 0)
        e.kills = e.kills + (s and s.items[since] or 0) + (own and own.items[since] or 0)
        if own and (own.items[since] or 0) > 0 then e.own = own.items[since] end
    else
        -- Drop Tables' database counts here, a corpse without the item too, plus what its users gained since. A
        -- built-in rate it has no drop for came from elsewhere, and their live counts replace it when they have more
        if base and (baseDrops > 0 or not e.baked) then
            local grow = DTGrowth(self, e.npc, base)
            if grow.opened > 0 or not e.baked then
                e.drops, e.kills = baseDrops + (grow.items[itemID] or 0), base[3] + grow.opened
            end
        elseif dt and dt.opened > e.kills then
            e.drops, e.kills = dt.items[itemID] or 0, dt.opened
        end
        -- every opened corpse counts, also those without the item
        local drops = (s and s.items[itemID] or 0) + (fd and fd.items[itemID] or 0) + (own and own.items[itemID] or 0)
        local kills = (s and s.opened or 0) + (fd and fd.opened or 0) + (own and own.opened or 0)
        e.drops, e.kills = e.drops + drops, e.kills + kills
        if own and own.own > 0 then e.own = own.own end
    end
end

-- A built-in rate into a creature's entry: r is BUILTIN_RATES' list for an item, i where the creature starts in it
local function TakeBuiltin(e, r, i)
    e.drops, e.kills, e.baked = r[i + 2] / 10000 * r[i + 3], r[i + 3], true
end

-- Finishes an entry for an item's list or a creature's, so both show one number; false when nobody looted the creature
local function RateDrop(self, itemID, e)
    CountDrops(self, itemID, e)
    if e.kills <= 0 or CS.DUMMIES[e.npc] then return false end
    e.chance = e.drops / e.kills * 100
    return true
end

-- Drop rates for an item: the built-in counts plus what Drop Tables users gained since (or their live counts where the
-- built-in rate isn't theirs and they have more corpses), this account's own loot, other Craftseeker users' (baked or
-- live, each install once) and other loot addon users' counts.
-- { { npc, name, chance %, kills: the corpses looted }, ... }, best first; nil when nobody has seen it drop
function CS:GetDropRates(itemID)
    self:BuildTotals()
    local byNpc, out = {}, {}
    local function Entry(npc, name)
        local e = byNpc[npc]
        if not e then
            e = { npc = npc, name = name or "", drops = 0, kills = 0 }
            byNpc[npc] = e
            out[#out + 1] = e
        end
        return e
    end
    local r = self.BUILTIN_RATES and self.BUILTIN_RATES[itemID]
    for i = 1, r and #r or 0, 4 do
        TakeBuiltin(Entry(r[i], r[i + 1]), r, i)
    end
    for _, from in ipairs({ sharedFrom, fdFrom, dtFrom }) do
        for npc in pairs(from[itemID] or {}) do Entry(npc, sharedTotals[npc] and sharedTotals[npc].name) end
    end
    for npc in pairs(ownFrom[itemID] or {}) do Entry(npc, ownTotals[npc].name) end
    for i = #out, 1, -1 do
        if not RateDrop(self, itemID, out[i]) then table.remove(out, i) end
    end
    if #out == 0 then return nil end
    for _, e in ipairs(out) do
        if e.name == "" then e.name = self:NpcName(e.npc) or self:SeenNpcName(e.npc) or ("NPC " .. e.npc) end
    end
    table.sort(out, function(a, b) return a.chance > b.chance end)
    return out
end

-- The other way round, what a creature drops: { { item, npc, chance %, kills, own }, ... }, best first, each as
-- GetDropRates has it; nil for nothing. Items everyone looted it for in vain are left out
function CS:CreatureDrops(npc)
    self:BuildTotals()
    local byItem, out = {}, {}
    local function Entry(itemID)
        byItem[itemID] = byItem[itemID] or { item = itemID, npc = npc, drops = 0, kills = 0 }
        return byItem[itemID]
    end
    -- under 2,000 creatures in all lists together: walking them takes less than an index would hold
    for itemID, r in pairs(self.BUILTIN_RATES or {}) do
        for i = 1, #r, 4 do
            if r[i] == npc then TakeBuiltin(Entry(itemID), r, i) end
        end
    end
    for _, totals in ipairs({ sharedTotals, fdTotals, dtTotals, ownTotals }) do
        for itemID in pairs(totals[npc] and totals[npc].items or {}) do
            -- a count of corpses, not an item
            if itemID ~= self.CLAM_CORPSES then Entry(itemID) end
        end
    end
    for itemID, e in pairs(byItem) do
        if RateDrop(self, itemID, e) and e.drops > NOTHING then out[#out + 1] = e end
    end
    if #out == 0 then return nil end
    table.sort(out, function(a, b)
        if a.chance ~= b.chance then return a.chance > b.chance end
        return a.item < b.item
    end)
    return out
end

-- How many of a creature's corpses this account looted, and whether anyone's counts hold one; a built-in rate from
-- elsewhere counts as neither
function CS:CorpsesLooted(npc)
    self:BuildTotals()
    local own, base = ownTotals[npc] and ownTotals[npc].own or 0, self.BUILTIN_DT and self.BUILTIN_DT[npc]
    local any = own > 0 or base ~= nil and base[3] > 0
    for _, totals in ipairs({ sharedTotals, fdTotals, dtTotals }) do
        any = any or totals[npc] ~= nil and totals[npc].opened > 0
    end
    return own, any
end

-- Gives 0% to the entries without a rate whose creature was looted without the item: { npc, chance, kills, own }, and
-- marks the ones nobody looted at all. Only for items whose drops are counted; a clam's corpses before it was counted
-- are unknown, so none is marked there
function CS:FillDropMisses(itemID, list)
    if not (self:IsCountedItem(itemID) or self.CLAM_ITEMS[itemID]) then return end
    self:BuildTotals()
    for _, e in ipairs(list) do
        if not e.chance and not CS.DUMMIES[e.npc] then
            local m = { npc = e.npc, drops = 0, kills = 0 }
            CountDrops(self, itemID, m)
            -- another player's corpses can weigh in as a part of one
            if m.kills >= 1 then e.chance, e.kills, e.own = m.drops / m.kills * 100, m.kills, m.own end
            e.unlooted = m.kills == 0 and not self.CLAM_ITEMS[itemID] or nil
        end
    end
end

-- Gathering counts (skinning, mining and herb gathering corpses; nodes and chests) from this account, other
-- Craftseeker users, Drop Tables users' skinning and other loot addon users, summed per source and indexed by item.
-- Rebuilt only after new counts; a lookup touches just the sources of the item.
--   index[itemID] = { [key] = { kind = "k"/"g", id, p, n, k = times, drops } }; ours apart, like the drops
--   tries[key] = every time a source was gathered or opened, whatever it gave: the index alone would count a player
--   who found the item once and leave out one who looked a hundred times
local sharedGather, dtGather, fdGather, ownGather, ownGatherFor
local sharedTries, dtTries, fdTries, ownTries
local gatherStamp = 0 -- grows whenever any gathering index is rebuilt or changes
local disenchantStamp = 0 -- the same for the two that hold disenchants, ours and other Craftseeker users'
local disenchants, disenchantsFor, SumDisenchants -- the warm-up sums them too
local disenchantsVersion = 0 -- grows when the sum was made or brought up to date, which leaves it the same table
local function KeepDisenchants(sum) disenchants, disenchantsVersion = sum, disenchantsVersion + 1 end
local gatherFor = {} -- [source] = the version its index was built for
local builtinGather, builtinSkins, liveSkinItems -- built-in index, most skins per creature, live skins over it
local GATHER_PROF = { "Skinning", "Mining", "Herbalism", "Chest", "Cultivation" }

-- A real profession beats "Chest": older versions saved every herb node as a chest, and one such peer moved the node
local function Prof(a, b)
    if a and a ~= "Chest" then return a end
    return b or a
end

-- Weapons and armour open a loot window only when disenchanted
function CS.IsGear(itemID)
    local classID = select(6, C_Item.GetItemInfoInstant(itemID))
    return classID == 2 or classID == 4
end

local corpseProfs = {} -- [profession] = true: every one a corpse's key was made for
-- A source's key, and its kind and profession
local function SourceKey(kind, id, prof)
    -- earlier versions saved some disenchants as containers opened
    if kind == "c" and CS.IsGear(id) then kind, prof = "e", "Disenchanting" end
    -- a node or chest has only one kind, though some are mislabelled
    if kind ~= "k" then return kind .. id, kind, prof end
    -- each profession takes its own loot from a corpse
    corpseProfs[prof or "?"] = true
    return kind .. id .. ":" .. (prof or "?"), kind, prof
end

-- weighed: another player's tries of each source; without it the record counts in full. sign -1 takes it out again
local function AddGather(index, kind, id, e, tries, weighed, sign)
    if not e or not e.k or e.k <= 0 then return end
    sign = sign or 1
    local key, prof
    key, kind, prof = SourceKey(kind, id, e.p)
    local all = weighed and weighed[key] or 0
    if tries then tries[key] = (tries[key] or 0) + e.k end
    for item, drops in pairs(e.i or {}) do
        local byKey = index[item]
        if not byKey then
            byKey = {}
            index[item] = byKey
        end
        local t = byKey[key]
        if not t then
            t = { kind = kind, id = id, k = 0, drops = 0 }
            byKey[key] = t
        end
        t.k, t.drops = t.k + sign * Weigh(e.k, all), t.drops + sign * Weigh(drops, all)
        t.p, t.n = Prof(t.p, prof), t.n or e.n
        -- every record counted brings tries, so none left means none counts it
        if t.k <= NOTHING then
            byKey[key] = nil
            if not next(byKey) then index[item] = nil end
        end
    end
end

-- Another Craftseeker user's gathering. A source's empty tries, and disenchants saved as containers, come apart from
-- its finds, so the player's tries of each source are added up and weighed together
local playerTries = {}
local function AddTries(tries, key, n)
    local all = (tries[key] or 0) + n
    tries[key] = (n > 0 or all > NOTHING) and all or nil
end
local function AddPlayer(index, tries, gather, misses, names, sign)
    gather, sign = gather or {}, sign or 1
    wipe(playerTries)
    for kind, book in pairs(gather) do
        for id, e in pairs(book) do
            if (e.k or 0) > 0 then
                if kind == "g" and e.n then
                    local given = names[id] or {}
                    names[id] = given
                    local n = (given[e.n] or 0) + sign
                    given[e.n] = n > 0 and n or nil
                end
                local key = SourceKey(kind, id, e.p)
                playerTries[key] = (playerTries[key] or misses and misses[key] or 0) + e.k
            end
        end
    end
    for key, n in pairs(playerTries) do AddTries(tries, key, sign * Weigh(n, n)) end
    for key, n in pairs(misses or {}) do
        if not playerTries[key] then AddTries(tries, key, sign * Weigh(n, n)) end
    end
    for kind, book in pairs(gather) do
        for id, e in pairs(book) do AddGather(index, kind, id, e, nil, playerTries, sign) end
    end
end

-- What other players call a node or chest: the name most of them gave, if two did or a built-in object has it too.
-- Versions before 1.9.0 could save a healed player's name for one, and their copies still go around
local function AgreedName(self, given)
    local best, most = nil, 0
    for name, n in pairs(given or {}) do
        if n > most or n == most and name < best then best, most = name, n end
    end
    if most ~= 1 then return best end
    best = nil
    for name in pairs(given) do
        if self:IsObjectName(name) and (not best or name < best) then best = name end
    end
    return best
end

-- As CountCreature, for a gathering record
local function CountGathered(list, i, sign, gather, tries)
    local kind, id, prof, k = list[i], list[i + 1], list[i + 2], list[i + 4]
    if k <= 0 then return end
    local key, weight = SourceKey(kind, id, prof), Weigh(k, k)
    local all = (tries[key] or 0) + sign * weight
    tries[key] = all > NOTHING and all or nil
    for j = i + 6, i + 4 + 2 * list[i + 5], 2 do
        local item = list[j]
        local byKey = gather[item]
        if not byKey then
            byKey = {}
            gather[item] = byKey
        end
        local t = byKey[key]
        if not t then
            t = { kind = kind, id = id, k = 0, drops = 0 }
            byKey[key] = t
        end
        t.k, t.drops, t.p = t.k + sign * weight, t.drops + sign * Weigh(list[j + 1], k), Prof(t.p, prof)
        if t.drops <= NOTHING then
            byKey[key] = nil
            if not next(byKey) then gather[item] = nil end
        end
    end
end

-- Whether there are totals to keep: before the first lookup a caller needn't read a built-in player for CountFD
function CS:CountsFD()
    return fdTotals ~= nil or fdGather ~= nil
end

-- A player's record is about to leave a list (sign -1) or has joined it (1); kind is "creatures" or
-- "gathered". Adding every player up again took longer with each new one. Before the first lookup there is nothing to
-- keep, and that lookup adds up every record. fdChanges tells a paused sum its lists changed
local fdChanges = 0
function CS:CountFD(kind, list, i, sign)
    fdChanges = fdChanges + 1
    if kind == "creatures" then
        if fdTotals then CountCreature(list, i, sign, fdTotals, fdFrom) end
    elseif fdGather then
        CountGathered(list, i, sign, fdGather, fdTries)
        gatherStamp = gatherStamp + 1
    end
end

-- The players changed in a way no record's count shows, such as one with none of its own leaving
function CS:FDChanged()
    fdChanges = fdChanges + 1
end

-- Drop Tables' skinning database and Polestar's nodes and chests, which never change, and the most skins per creature
local function SumBuiltinGather(self, pause)
    local index, skins = {}, {}
    local gathered = self.BUILTIN_GATHER or {}
    for _, list in pairs(gathered) do
        for i = 1, #list, 5 do
            if list[i] == 1 then skins[list[i + 1]] = math.max(skins[list[i + 1]] or 0, list[i + 4]) end
        end
    end
    for item, list in pairs(gathered) do
        for i = 1, #list, 5 do
            local kind, id, times = list[i] == 1 and "k" or "g", list[i + 1], list[i + 4]
            local e = { p = GATHER_PROF[list[i + 2]], k = times, i = { [item] = list[i + 3] / 10000 * times } }
            AddGather(index, kind, id, e) -- its times already count every try
        end
        if pause and pause() then return nil end
    end
    return index, skins
end

local function SumSharedGather(self, pause)
    local index, tries, names, pool, parts = {}, {}, {}, {}, {}
    local _, by = self:Installs()
    for install, peer in pairs(by) do
        local _, gather, misses = LootView(peer, pool, "gather")
        AddPlayer(index, tries, gather, misses, names)
        parts[install] = Part(peer)
        if pause and pause() then return nil end
    end
    partsOf[index] = { by = parts, everything = everything, names = names }
    return index, tries
end

-- As UpdateShared, for the shared gathering
local function UpdateSharedGather(self, pause)
    local index, tries, pool = sharedGather, sharedTries, {}
    local parts = partsOf[index]
    if not parts or parts.everything ~= everything then return SumSharedGather(self, pause) end
    local function Apply(peer, sign)
        local _, gather, misses = LootView(peer, pool, "gather")
        AddPlayer(index, tries, gather, misses, parts.names, sign)
    end
    if Changed(self, parts.by, Apply, pause) then return index, tries end
end

-- The built-in gathering sums into index and tries; nil when pause gave up. Keyed here, as only the client knows which
-- containers are gear
local function ReadGatherSums(text, index, tries, pause)
    local list, n = {}, 0
    for record in text:gmatch("[^;]+") do
        ReadList(record, list)
        local kind, id, prof = list[1], list[2], list[3]
        local key, j = SourceKey(kind, id, prof), 5
        tries[key] = (tries[key] or 0) + list[4]
        while list[j] do
            local item = list[j]
            local byKey = index[item]
            if not byKey then
                byKey = {}
                index[item] = byKey
            end
            local t = byKey[key]
            if not t then
                t = { kind = kind, id = id, k = 0, drops = 0 }
                byKey[key] = t
            end
            t.k, t.drops, t.p = t.k + list[j + 1], t.drops + list[j + 2], Prof(t.p, prof)
            j = j + 3
        end
        n = n + 1
        if pause and n % PAUSE_EVERY == 0 and pause() then return nil end
    end
    return true
end

local function SumFDGather(self, pause)
    local index, tries = {}, {}
    local summed = Summed(self)
    if summed and not ReadGatherSums(summed.gathered, index, tries, pause) then return nil end
    if EachPlayer(self, "gathered", 3, function(list, i, sign) CountGathered(list, i, sign, index, tries) end, pause, summed) then
        return index, tries
    end
end

local function BuildGather(self)
    if ownGatherFor ~= self.ownVersion or not ownGather then
        ownGatherFor, ownGather, ownTries = self.ownVersion, {}, {}
        gatherStamp, disenchantStamp = gatherStamp + 1, disenchantStamp + 1
        for kind, book in pairs(self.data.gather) do
            for id, e in pairs(book) do AddGather(ownGather, kind, id, e, ownTries) end
        end
    end
    -- built-in counts never change: indexed once
    if not builtinGather then builtinGather, builtinSkins = SumBuiltinGather(self) end
    if Stale(self, gatherFor, "shared") then
        local function Keep(index, tries)
            gatherStamp, disenchantStamp = gatherStamp + 1, disenchantStamp + 1
            sharedGather, sharedTries = index, tries
        end
        if sharedGather then
            Refresh(self, "gather shared", "shared", UpdateSharedGather, Keep)
        else
            Keep(SumSharedGather(self))
        end
    end
    -- Drop Tables users' live skinning replaces a creature's built-in figure once it holds more skins, never adds:
    -- the database holds the same installs
    if Stale(self, gatherFor, "dt") then
        gatherStamp = gatherStamp + 1
        dtGather, dtTries, liveSkinItems = {}, {}, {}
        for npc, origins in pairs(self.data.bridges.dtSkins or {}) do
            local live, items = 0, {}
            for _, e in pairs(origins) do
                live = live + e.k
                for item in pairs(e.i or {}) do items[item] = true end
            end
            if live > (builtinSkins[npc] or 0) then
                liveSkinItems[npc] = items
                for _, e in pairs(origins) do AddGather(dtGather, "k", npc, e, dtTries) end
            end
        end
    end
    if Stale(self, gatherFor, "fd") then
        local function Keep(index, tries)
            gatherStamp = gatherStamp + 1
            fdGather, fdTries = index, tries
        end
        if fdGather then Refresh(self, "gather fd", "fd", SumFDGather, Keep) else Keep(SumFDGather(self)) end
    end
end

-- Every index of gathering, the built-in one last
local function GatherIndexes()
    return { ownGather, sharedGather, dtGather, fdGather, builtinGather }
end

-- One source's entry for an item, from every index: for an item's list or a creature's, so both show one number. nil
-- when only the built-in index has it and live counts replace that
local function Gathered(self, indexes, itemID, key)
    -- ours wins, then the one most times gathered; a node's or chest's, the one other players agree on, which also beats
    -- one of ours that isn't certain
    local m, nameK, names = nil, 0, partsOf[sharedGather].names
    for _, index in ipairs(indexes) do
        local byKey = index[itemID]
        local t = byKey and byKey[key]
        -- live counts replace an item's built-in figure only when they hold that item; otherwise it stays
        local live = t and index == builtinGather and t.kind == "k" and liveSkinItems[t.id]
        if t and not (live and live[itemID]) then
            m = m or { kind = t.kind, id = t.id, k = 0, drops = 0, own = 0 }
            m.drops, m.p = m.drops + t.drops, Prof(m.p, t.p)
            -- Drop Tables' skins stand in for the built-in ones, so they count only where the built-in ones don't
            if index == dtGather then m.k = m.k + dtTries[key] elseif index == builtinGather then m.k = m.k + t.k end
            local name = t.n
            if index == sharedGather and t.kind == "g" then
                name = AgreedName(self, names[t.id])
            elseif index == ownGather and t.kind == "g" then
                local own = self.data.gather.g[t.id]
                if own and not self:IsSureObjectName(t.id, own) then name = AgreedName(self, names[t.id]) or name end
            end
            local weight = index == ownGather and math.huge or t.k
            if name and nameK < weight then m.n, nameK = name, weight end
        end
    end
    if not m then return nil end
    m.own = ownTries[key] or 0
    m.k = m.k + m.own + (sharedTries[key] or 0) + (fdTries[key] or 0)
    m.chance = math.min(m.drops / m.k, 1) * 100
    -- a known node's profession beats whatever a recording said
    if m.kind == "g" then m.p = self:NodeProf(m.id) or m.p end
    return m
end

-- Where an item is gathered: { { kind, id, p = profession, n = name, k = times, drops, chance %, own }, ... }, best first
local function GatherRates(self, itemID)
    BuildGather(self)
    local indexes, merged, out = GatherIndexes(), {}, {}
    for _, index in ipairs(indexes) do
        for key in pairs(index[itemID] or {}) do
            if not merged[key] then merged[key] = Gathered(self, indexes, itemID, key) end
        end
    end
    for _, m in pairs(merged) do out[#out + 1] = m end
    if #out == 0 then return nil end
    table.sort(out, function(a, b) return a.chance > b.chance end)
    return out
end

-- The other way round, what a creature's corpse gives by skinning, mining or herb gathering: { { item, p, k, drops,
-- chance %, own }, ... }, best first, each as GetGatherRates has it; nil for nothing
function CS:CreatureGathers(npc)
    if CS.DUMMIES[npc] then return nil end
    BuildGather(self)
    local indexes, out = GatherIndexes(), {}
    for prof in pairs(corpseProfs) do
        local key, seen = SourceKey("k", npc, prof), {}
        -- most creatures have none, and the indexes hold every item gathered anywhere
        local known = ownTries[key] or sharedTries[key] or dtTries[key] or fdTries[key] or builtinSkins[npc]
        for _, index in ipairs(known and indexes or NONE) do
            for itemID, byKey in pairs(index) do
                if byKey[key] and not seen[itemID] then
                    seen[itemID] = true
                    local m = Gathered(self, indexes, itemID, key)
                    if m and m.drops > NOTHING then
                        m.item = itemID
                        out[#out + 1] = m
                    end
                end
            end
        end
    end
    if #out == 0 then return nil end
    table.sort(out, function(a, b)
        if a.chance ~= b.chance then return a.chance > b.chance end
        if a.item ~= b.item then return a.item < b.item end
        return (a.p or "") < (b.p or "")
    end)
    return out
end

-- Every creature CreatureDrops or CreatureGathers lists one of these items for: { [npc] = true }. pause() is called
-- between its steps
function CS:CreaturesGiving(items, pause)
    local out, e, rows = {}, {}, nil
    local function Add(npc, row)
        if not out[npc] then rows[npc] = rows[npc] or row end
    end
    for at, itemID in ipairs(items) do
        -- listed first: the sums may be replaced while this pauses
        rows = {}
        self:BuildTotals()
        local r = self.BUILTIN_RATES and self.BUILTIN_RATES[itemID]
        for i = 1, r and #r or 0, 4 do Add(r[i], i) end
        for _, from in ipairs({ sharedFrom, fdFrom, dtFrom, ownFrom }) do
            for npc in pairs(from[itemID] or NONE) do Add(npc, 0) end
        end
        for npc, i in pairs(rows) do
            e.npc, e.drops, e.kills, e.baked = npc, 0, 0, nil
            if i > 0 then TakeBuiltin(e, r, i) end
            if RateDrop(self, itemID, e) and e.drops > NOTHING then out[npc] = true end
            pause(at)
        end
        BuildGather(self)
        local indexes, keys = GatherIndexes(), {}
        for _, index in ipairs(indexes) do
            for key, t in pairs(index[itemID] or NONE) do
                if t.kind == "k" and not out[t.id] and not CS.DUMMIES[t.id] then keys[key] = t.id end
            end
        end
        for key, npc in pairs(keys) do
            local m = not out[npc] and Gathered(self, indexes, itemID, key)
            if m and m.drops > NOTHING then out[npc] = true end
            pause(at)
        end
        pause(at)
    end
    return out
end

-- How often an object or container was opened, whatever it gave, and how many of those are ours; nil for an item whose
-- drops aren't counted there, such as a clam
function CS:TimesOpened(itemID, kind, id)
    if not self:IsCountedItem(itemID) then return nil end
    BuildGather(self)
    local key = SourceKey(kind, id)
    local own = ownTries[key] or 0
    return own + (sharedTries[key] or 0) + (fdTries[key] or 0), own
end

-- Kept per item until a gathering index is rebuilt: a pane redraws on every loot and asks again. The browser fills in
-- a row's name and places on these entries, which stay right for as long as the counts do.
local gatherCache, gatherVersion = {}, nil
function CS:GetGatherRates(itemID)
    BuildGather(self)
    if gatherVersion ~= gatherStamp then
        wipe(gatherCache)
        gatherVersion = gatherStamp
    end
    local hit = gatherCache[itemID]
    if hit == nil then
        hit = GatherRates(self, itemID) or false
        gatherCache[itemID] = hit
    end
    return hit or nil
end

-- After login, out of combat, what the window's first page needs is built in the frame share below, as the
-- compendium's index is: in one go it stalled the first opening. A lookup meanwhile builds as before, and the warm-up
-- drops its copy
local WARM_TRIES = 3
-- Background work (warm-up, refresh, index, copies read or built) shares SHARE_MS of each frame, HURRY_MS while the
-- player waits on it: each with 3 ms of its own, they met in one frame at up to 11.5 ms
local SHARE_MS, HURRY_MS = 4, 12
-- Behind the loading screen a long frame only makes it last longer, but timers wait for it to go; the client stops a
-- script that runs too long, on Forever at seconds of work: all the warm-up there, at most 1 s
local LOGIN_MS = 1000
local warmUntil, warmed, warming, warmStep = 0, false, nil, nil
local warmLoading = { ms = 0, ended = false, there = false } -- what the warm-up did behind the loading screen
local waitingSums = {} -- [done] = true: what CS:SumsPending runs once the warm-up is done

-- When job's work ends this frame; nil when others used the share up. GetTime changes once a frame; a job back again
-- also means a new frame, as each runs at most once a frame
local shareAt, shareStart, shareSeen = nil, 0, {}
local waitedAt, waitedMs = nil, 0
function CS:FrameShare(job, hurry)
    local now = GetTime()
    local fresh = now ~= shareAt or shareSeen[job]
    if fresh then
        -- a job back in the same GetTime is a new frame: what was waited on was the last one's
        if now == shareAt then waitedAt = nil end
        shareAt, shareStart = now, debugprofilestop()
        wipe(shareSeen)
    end
    shareSeen[job] = true
    local waited = waitedAt == now and waitedMs or 0
    local untilMs = shareStart + (hurry and HURRY_MS or SHARE_MS) - waited
    if fresh and waited == 0 or debugprofilestop() < untilMs then return untilMs end
end

-- Work the player waited on this frame, which the share then leaves out
function CS:Foreground(ms)
    local now = GetTime()
    if waitedAt ~= now then waitedAt, waitedMs = now, 0 end
    waitedMs = waitedMs + ms
end

-- Holds the work to the next frame once this one's share is used; true when gone() says it is no longer wanted
local function Hold(gone)
    return function()
        if debugprofilestop() < warmUntil then return false end
        coroutine.yield()
        return gone()
    end
end

-- A source's sum for built (totalsFor or gatherFor), kept as Stale would keep it; started again when its data changed
local function Warm(self, built, source, sum, keep)
    for _ = 1, WARM_TRIES do
        if built[source] ~= nil then return end
        local version, changes = self.sourceVersion and self.sourceVersion[source] or 0, fdChanges
        local function Gone()
            return built[source] ~= nil or (self.sourceVersion and self.sourceVersion[source] or 0) ~= version
                or source == "fd" and fdChanges ~= changes
        end
        local a, b, same = sum(self, Hold(Gone))
        if a and not Gone() and (not same or same()) then
            keep(a, b)
            built[source] = version
            builtAt[built] = builtAt[built] or {}
            builtAt[built][source] = GetTime()
            return
        end
    end
end

-- Rebuilds of sums already built, one at a time in the frame share, while the old sums answer: in one go,
-- other players' new counts stalled a frame up to 45 ms. key names the sum; source "fd" also restarts on CountFD
local refreshing, queue, refresher = {}, {}, nil
-- the sum being rebuilt, each resumed under its own name in /cs profiler: a wrapped sum would pause inside its wrapper
local running, resumeAs = nil, {}
local function ResumeAs(key)
    local fn = resumeAs[key]
    if not fn then
        fn = CS.Profile("Refresh " .. key, coroutine.resume)
        resumeAs[key] = fn
    end
    return fn
end
function Refresh(self, key, source, sum, keep)
    if refreshing[key] then
        refreshing[key] = "again"
        return
    end
    refreshing[key] = true
    queue[#queue + 1] = { key = key, fn = function()
        for _ = 1, WARM_TRIES do
            local changes = fdChanges
            local function Gone() return refreshing[key] == "again" or source == "fd" and fdChanges ~= changes end
            refreshing[key] = true
            local a, b, same = sum(self, Hold(Gone))
            if a and not Gone() and (not same or same()) then
                keep(a, b)
                refreshing[key] = nil
                return
            end
        end
        keep(sum(self)) -- changing all along: in one go, as before
        refreshing[key] = nil
    end }
    if refresher then return end
    local work = coroutine.create(function()
        while queue[1] do
            local item = table.remove(queue, 1)
            running = item.key
            item.fn()
            running = nil
            -- the next sum starts on a frame of its own, so each one's time and garbage show apart
            if queue[1] then coroutine.yield() end
        end
        -- kept drop lists follow countsVersion
        self.countsVersion = (self.countsVersion or 0) + 1
        AceEvent:SendMessage("CRAFTSEEKER_COUNTS")
    end)
    refresher = C_Timer.NewTicker(0, CS.Profile("Refresh", function()
        if UnitAffectingCombat("player") then return end
        local untilMs = CS:FrameShare("refresh")
        if not untilMs then return end
        warmUntil = untilMs
        local ok, err = ResumeAs(running or queue[1] and queue[1].key or "redraw")(work)
        if ok and coroutine.status(work) ~= "dead" then return end
        refresher:Cancel()
        refresher = nil
        if not ok then
            wipe(refreshing)
            wipe(queue)
            geterrorhandler()(err)
        end
    end))
end

function CS:WarmUp()
    if warmed then return end
    warmed = true
    -- the step under way, named in /cs profile's slow frames
    local stage
    local work = coroutine.create(function()
        -- the window's first page lists reagents with their recipes: first, as it needs none of the sums below and a
        -- window opened in the first seconds read them all in one frame, 25 ms
        stage = "recipe counts"
        self:CountRecipes()
        local reagents = {}
        for itemID in pairs(self.usedIn) do reagents[#reagents + 1] = itemID end
        local Next = Hold(function() return false end)
        for _, itemID in ipairs(reagents) do
            self:GetUses(itemID)
            Next()
        end
        stage = "item names"
        self:WarmNames(Next)
        -- the Sources filter's letters: the window drawn after login with that filter on asked QuestieDB about every
        -- recipe item at once, 97 ms of one frame
        stage = "Sources letters"
        local recipes = {}
        for id in pairs(self.recipes) do recipes[#recipes + 1] = id end
        for i, id in ipairs(recipes) do
            self:LearnSources(id)
            if i % 4 == 0 then Next() end
        end
        coroutine.yield()
        stage = "drop totals"
        Warm(self, totalsFor, "shared", SumShared, function(t, f) sharedTotals, sharedFrom = t, f end)
        Warm(self, totalsFor, "fd", SumFD, function(t, f) fdTotals, fdFrom = t, f end)
        coroutine.yield()
        Warm(self, totalsFor, "dt", SumDT, KeepDT)
        coroutine.yield()
        stage = "own and gathering totals"
        self:BuildTotals() -- ours: few
        if not builtinGather then
            local index, skins = SumBuiltinGather(self, Hold(function() return builtinGather ~= nil end))
            if index and not builtinGather then builtinGather, builtinSkins = index, skins end
        end
        Warm(self, gatherFor, "shared", SumSharedGather, function(index, tries)
            gatherStamp, disenchantStamp = gatherStamp + 1, disenchantStamp + 1
            sharedGather, sharedTries = index, tries
        end)
        Warm(self, gatherFor, "fd", SumFDGather, function(index, tries)
            gatherStamp = gatherStamp + 1
            fdGather, fdTries = index, tries
        end)
        coroutine.yield()
        stage = "gathering index"
        BuildGather(self)
        stage = "disenchants"
        if not disenchants then
            local stamp = disenchantStamp
            local sum = SumDisenchants(self, Hold(function() return disenchants ~= nil or disenchantStamp ~= stamp end))
            if sum and not disenchants and disenchantStamp == stamp then
                KeepDisenchants(sum)
                disenchantsFor = stamp
            end
        end
        if disenchants then
            local ids, Next = {}, Hold(function() return false end)
            for id in pairs(disenchants) do ids[#ids + 1] = id end
            for i, id in ipairs(ids) do
                self:WarmDisenchantTier(id)
                if i % 50 == 0 then Next() end
            end
        end
        -- each of these in a frame of its own; the finds over several
        coroutine.yield()
        stage = "finds"
        self:WarmFinds()
        coroutine.yield()
        stage = "creature lists"
        self:IsSourceNpc(0)
        coroutine.yield()
        stage = "trainers"
        self:WarmTrainers()
    end)
    local ticker
    local function Done()
        ticker:Cancel()
        CS.readyAt.warmUp = CS.readyAt.warmUp or GetTimePreciseSec()
        CS:FilterAnswersSoon()
        local list = waitingSums
        waitingSums = {}
        for done in pairs(list) do done() end
    end
    -- the work until untilMs; true once it has ended
    local function Step(untilMs)
        warmUntil = untilMs
        local from = stage
        local ok, err = coroutine.resume(work)
        CS.Profiler:Stage(from and from ~= stage and (from .. ", then " .. tostring(stage)) or stage)
        if ok and coroutine.status(work) ~= "dead" then return false end
        warmStep, warmLoading.ended = nil, true
        Done()
        if not ok then geterrorhandler()(err) end
        return true
    end
    -- profiled by name, so its slices show in /cs profiler
    warming, warmStep = work, Step
    ticker = C_Timer.NewTicker(0, CS.Profile("Warm-up", function()
        if UnitAffectingCombat("player") then return end
        local untilMs = CS:FrameShare("warm-up", CS.indexHurry or next(waitingSums) ~= nil)
        if untilMs then Step(untilMs) end
    end))
end

-- Behind the loading screen: the warm-up until LOGIN_MS after since, past the pauses that give its steps a frame each
function CS:WarmNow(since)
    if not warmStep or UnitAffectingCombat("player") then return end
    local at, untilMs, ended = debugprofilestop(), since + LOGIN_MS, false
    while not ended and debugprofilestop() < untilMs do ended = warmStep(untilMs) end
    warmLoading.ms = warmLoading.ms + debugprofilestop() - at
    warmLoading.there = ended
end

-- Milliseconds the warm-up worked behind the loading screen; whether it ended, and ended there
function CS:WarmLoading()
    return warmLoading.ms, warmLoading.ended, warmLoading.there
end

-- True while the warm-up still has sums to build: a lookup meanwhile builds them all in one go
function CS:WarmingUp()
    return warming ~= nil and coroutine.status(warming) ~= "dead"
end

-- True until the loot counts are added up, starting the warm-up if it hadn't, hurried while done waits: a lookup in
-- the first seconds after login added them all up in one frame, 817 ms. done() runs once the warm-up ends
function CS:SumsPending(done)
    if sharedTotals and fdTotals and dtTotals and builtinGather and sharedGather and fdGather and disenchants then
        return false
    end
    -- an ended warm-up left them to the lookups, as before
    if warming and coroutine.status(warming) == "dead" then return false end
    if done then waitingSums[done] = true end
    self:WarmUp()
    return true
end

-- Our tries that gave nothing counted, to share: [source key] = times. Only of sources someone found something in, or
-- the built-in data lists: quest objects and the like would only fill everyone's data.
-- Looks up our few records directly: the gathering indexes take megabytes, and sharing runs with the window closed.
-- pause, if given, is called between the bigger steps
function CS:OwnMisses(pause)
    pause = pause or function() end
    local out, open, left = {}, { k = {}, g = {}, c = {} }, 0
    for book, records in pairs(self.data.gather) do
        for id, e in pairs(records) do
            if (e.k or 0) > 0 and not next(e.i or {}) then
                local key, kind, prof = SourceKey(book, id, e.p)
                if kind == "e" then
                    out[key] = (out[key] or 0) + e.k
                else
                    open[kind][id], left = { key = key, p = prof, k = e.k }, left + 1
                end
            end
        end
    end
    local function Found(kind, id, prof)
        local miss = open[kind][id]
        if miss and (kind ~= "k" or miss.p == prof) then
            out[miss.key], open[kind][id], left = miss.k, nil, left - 1
        end
    end
    local function Look(gather)
        for kind, misses in pairs(open) do
            for id, e in pairs(gather and gather[kind] or {}) do
                if misses[id] and next(e.i or {}) then Found(kind, id, e.p) end
            end
        end
    end
    if left == 0 then return out end
    pause()
    -- copies are replaced whole, never changed, so one held is safe to read after a pause
    local pool = {}
    for _, peer in ipairs(self:Installs()) do
        local _, gather = LootView(peer, pool, "gather")
        Look(gather)
        pause()
    end
    -- ours, then the built-in players' below: a record of ours the same as theirs is not held. Listed first: one may
    -- arrive or go during a pause, and each list is read in one go, as records arriving reorder it
    local players = {}
    for _, peer in pairs(self.data.bridges.fdSaved) do players[#players + 1] = peer end
    for _, peer in ipairs(players) do
        local list, i = peer.gathered, 1
        while list[i] do
            if list[i + 5] > 0 then Found(list[i], list[i + 1], list[i + 2]) end
            i = i + 6 + 2 * list[i + 5]
        end
        pause()
    end
    for npc in pairs(self.data.bridges.dtSkins or {}) do Found("k", npc, "Skinning") end
    if left == 0 then return out end
    local known = (self.BUILTIN_PLAYER_SOURCES or {})[2]
    for kind, misses in pairs(known and open or {}) do
        for id, miss in pairs(misses) do
            if known:find("," .. miss.key .. ",", 1, true) then Found(kind, id, miss.p) end
            pause()
        end
    end
    for _, list in pairs(self.BUILTIN_GATHER or {}) do
        for i = 1, #list, 5 do Found(list[i] == 1 and "k" or "g", list[i + 1], GATHER_PROF[list[i + 2]]) end
        pause()
    end
    for _, src in pairs(self.BUILTIN_ITEM_SOURCES or {}) do
        for _, id in ipairs(src[3]) do Found("g", id) end
        for _, id in ipairs(src[5] or {}) do Found("c", id) end
        pause()
    end
    return out
end

-- One player's disenchants, [itemID] = { k, items = { [material] = times } }: those of an item can come apart, and are
-- weighed together, as above
local function PlayerDisenchants(self, gather, misses)
    local all = {}
    local function Take(id, e)
        if (e.k or 0) <= 0 then return end
        local t = all[id] or { k = 0, items = {} }
        all[id], t.k = t, t.k + e.k
        for material, times in pairs(e.i or {}) do t.items[material] = (t.items[material] or 0) + times end
    end
    for _, kind in ipairs({ "e", "c" }) do
        for id, e in pairs(gather and gather[kind] or {}) do
            if kind == "e" or self.IsGear(id) then Take(id, e) end
        end
    end
    for key, n in pairs(misses or {}) do
        local id = key:byte() == 101 and tonumber(key:sub(2)) -- "e<item>"
        if id then Take(id, { k = n }) end
    end
    return all
end

-- Those into the sum, or out of it with sign -1
local function AddDisenchants(into, all, own, sign)
    for id, one in pairs(all) do
        local t, tries = into[id] or { k = 0, own = 0, items = {} }, own and 0 or one.k
        into[id], t.k = t, t.k + sign * Weigh(one.k, tries)
        if own then t.own = t.own + sign * one.k end
        for material, times in pairs(one.items) do
            local n = (t.items[material] or 0) + sign * Weigh(times, tries)
            t.items[material] = (sign > 0 or n > NOTHING) and n or nil
        end
        if t.k <= NOTHING then into[id] = nil end
    end
end

-- Disenchants counted by us and other Craftseeker users: [itemID] = { k, own, items = { [material] = times } }. The
-- index above holds an item only under what it gave, so its chances leave out the disenchants that gave something else.
-- pause, if given, is called between installs; nil once it says the sum is no longer wanted
function SumDisenchants(self, pause)
    local sum, parts, pool = {}, {}, {}
    local own = PlayerDisenchants(self, self.data.gather)
    AddDisenchants(sum, own, true, 1)
    local _, by = self:Installs()
    for install, peer in pairs(by) do
        local _, gather, misses = LootView(peer, pool, "gather")
        AddDisenchants(sum, PlayerDisenchants(self, gather, misses), false, 1)
        parts[install] = Part(peer)
        if pause and pause() then return nil end
    end
    partsOf[sum] = { by = parts, everything = everything, own = own }
    return sum
end

-- As UpdateShared, for the disenchants: ours whole, of others those that changed
local function UpdateDisenchants(self, pause)
    local sum, pool = disenchants, {}
    local parts = partsOf[sum]
    if not parts or parts.everything ~= everything then return SumDisenchants(self, pause) end
    AddDisenchants(sum, parts.own, true, -1)
    parts.own = PlayerDisenchants(self, self.data.gather)
    AddDisenchants(sum, parts.own, true, 1)
    local function Apply(peer, sign)
        local _, gather, misses = LootView(peer, pool, "gather")
        AddDisenchants(sum, PlayerDisenchants(self, gather, misses), false, sign)
    end
    if Changed(self, parts.by, Apply, pause) then return sum end
end

-- Built in one go only the first time: later, after new counts, it is brought up to date in the background, as totals
-- are. Added up anew each time it took 27 ms and 2.8 MB. Also its version
function CS:Disenchants()
    BuildGather(self)
    if disenchants and disenchantsFor == disenchantStamp then return disenchants, disenchantsVersion end
    disenchantsFor = disenchantStamp
    if disenchants then
        Refresh(self, "disenchants", nil, UpdateDisenchants, KeepDisenchants)
    else
        KeepDisenchants(SumDisenchants(self))
    end
    return disenchants, disenchantsVersion
end

local recorded, recordedFor, recordedFrom

-- What the trainer lists were built from. Every arrival of other players' counts rebuilt them, 21 ms each, though books
-- change only at a trainer's window; copies are replaced whole, as the shared sums' parts rely on (Changed)
local function TrainerInputs(self)
    local from = { own = {}, books = {}, texts = {}, count = 0, f = {}, p = {}, t = {} }
    local lean = self:GetModule("Share").LeanNpcs()
    local function Npc(npc)
        local e = self.data.npcs[npc]
        if e then
            from.f[npc], from.p[npc] = e.f or false, e.p and e.p[1] or false
        else
            from.t[npc] = lean[npc] or false
        end
    end
    for npc, book in pairs(self.data.trainers or {}) do
        local copy = {}
        for id, copper in pairs(book) do copy[id] = copper end
        from.own[npc] = copy
        Npc(npc)
    end
    for install, peer in pairs(self:Copies()) do
        if peer.trainers and next(peer.trainers) then
            from.books[install], from.texts[install], from.count = peer.trainers, peer.npcs or false, from.count + 1
            for npc in pairs(peer.trainers) do Npc(npc) end
        end
    end
    return from
end

local function SameBook(a, b)
    if a == b then return true end
    if not (a and b) then return false end
    for id, copper in pairs(a) do
        if b[id] ~= copper then return false end
    end
    for id in pairs(b) do
        if a[id] == nil then return false end
    end
    return true
end

-- a player's trainer books, [npc] = book
local function SameBooks(a, b)
    if a == b then return true end
    if not (a and b) then return false end
    for npc, book in pairs(a) do
        if not SameBook(book, b[npc]) then return false end
    end
    for npc in pairs(b) do
        if a[npc] == nil then return false end
    end
    return true
end

local function SameInputs(self, from)
    if not from then return false end
    local own, count = self.data.trainers or {}, 0
    if not SameBooks(from.own, own) then return false end
    for install, peer in pairs(self:Copies()) do
        local book = peer.trainers
        if book and next(book) then
            count = count + 1
            if not SameBooks(from.books[install], book) then return false end
            local before, now = from.texts[install], peer.npcs or false
            for npc in pairs(before ~= now and book or NONE) do
                if (before and before[npc]) ~= (now and now[npc]) then return false end
            end
        end
    end
    if count ~= from.count then return false end
    local lean = self:GetModule("Share").LeanNpcs()
    for _, by in ipairs({ from.f, from.t }) do
        for npc in pairs(by) do
            local e = self.data.npcs[npc]
            if e then
                if from.f[npc] ~= (e.f or false) or from.p[npc] ~= (e.p and e.p[1] or false) then return false end
            elseif from.t[npc] ~= (lean[npc] or false) then
                return false
            end
        end
    end
    return true
end

local function SumRecorded(self, pause)
    local out, peers, from = {}, {}, TrainerInputs(self)
    -- info(npc) is only asked for a trainer new to a recipe's list: most players' books repeat each other's
    local function Add(npc, id, copper, info)
        local list = out[id]
        if not list then
            list = {}
            out[id] = list
        end
        for i = 1, #list, 5 do
            if list[i] == npc then return end
        end
        local e, n = info(npc), #list
        list[n + 1], list[n + 2], list[n + 3], list[n + 4], list[n + 5] = npc,
            self:NpcName(npc) or e.n or self:GameNpcName(npc) or ("NPC " .. npc), e.f == 1 and 1 or e.f == 2 and 2 or 0,
            e.p and e.p[1] or 0, copper
    end
    local function Own(npc) return self.data.npcs[npc] or NONE end
    for npc, book in pairs(self.data.trainers or {}) do
        for id, copper in pairs(book) do Add(npc, id, copper, Own) end
    end
    -- taken first: a paused walk never steps through a table changed meanwhile
    for _, peer in pairs(self:Copies()) do peers[#peers + 1] = peer end
    for _, peer in ipairs(peers) do
        local read = {}
        local function Info(npc)
            local e = self.data.npcs[npc] or read[npc]
            if not e then
                e = self.ReadNpc(peer.npcs and peer.npcs[npc] or self:LeanNpc(npc)) or NONE
                read[npc] = e
            end
            return e
        end
        for npc, book in pairs(peer.trainers or {}) do
            for id, copper in pairs(book) do Add(npc, id, copper, Info) end
        end
        if pause and pause() then return nil end
    end
    return out, from
end

local function RecordedKey(self)
    return (self.ownVersion or 0) .. ":" .. (self.sourceVersion and self.sourceVersion.shared or 0)
end

local function Recorded(self)
    local key = RecordedKey(self)
    if recordedFor ~= key then
        recordedFor = key
        if recorded and SameInputs(self, recordedFrom) then return recorded end
        local function Keep(t, from) recorded, recordedFrom = t, from end
        if recorded then Refresh(self, "trainers", nil, SumRecorded, Keep) else Keep(SumRecorded(self)) end
    end
    return recorded
end

-- [id] = how many copies found something there; findsIn: [copy] = its finds, as counted in them
local peerFinds, peerNodes, peerFindsFor, findsDone, findsIn
local function Counted(items)
    for item in pairs(items or {}) do
        if CS:IsCountedItem(item) then return true end
    end
end

-- each copy's finds stay with it: copies are replaced whole, so a change reads only the copies it brought
local findsOf, findsVis = setmetatable({}, { __mode = "k" }), nil
local function FreshFinds(self)
    -- the counted items follow the recipe index, not what is shown: a looted pattern redid every copy in one frame
    if findsVis ~= self.indexVersion then findsOf, findsVis = setmetatable({}, { __mode = "k" }), self.indexVersion end
end

local findsPool = {}
local function CopyFinds(peer, install)
    local f = findsOf[peer]
    if f then return f end
    local counts, gather = LootView(peer, findsPool)
    local npcs, nodes = {}, {}
    gather = gather or {}
    for id, c in Records(counts or {}, install) do
        if Counted(c.items) then npcs[#npcs + 1] = id end
    end
    for id, e in pairs(gather.k or {}) do
        if Counted(e.i) then npcs[#npcs + 1] = id end
    end
    for id, e in pairs(gather.g or {}) do
        if Counted(e.i) then nodes[#nodes + 1] = id end
    end
    f = { npcs = npcs, nodes = nodes }
    findsOf[peer] = f
    return f
end

-- The warm-up reads them a copy at a time (spread); a lookup meanwhile reads them all, as before
local function ReadPeerFinds(self, spread)
    local function Version() return self.sourceVersion and self.sourceVersion.shared or 0 end
    local version = Version()
    -- a new recipe changes which items count, so what each copy found
    if peerFinds and peerFindsFor == version and findsVis == self.indexVersion and findsDone == findsVis then return end
    FreshFinds(self)
    local vis, npcs, nodes = findsVis, {}, {}
    local Next = spread and Hold(function()
        return Version() ~= version or findsVis ~= vis or self.indexVersion ~= vis
            or peerFinds ~= nil and peerFindsFor == version and findsVis == self.indexVersion and findsDone == findsVis
    end)
    local function Count(f, n)
        for _, id in ipairs(f.npcs) do npcs[id] = (npcs[id] or 0) + n end
        for _, id in ipairs(f.nodes) do nodes[id] = (nodes[id] or 0) + n end
    end
    -- counted for these items before: only the copies that came or went since, as adding up all took 4.5 ms an arrival
    local kept, now = peerFinds and findsDone == findsVis, {}
    local _, by = self:Installs()
    for install, peer in pairs(by) do
        now[peer] = CopyFinds(peer, install)
        if not kept then Count(now[peer], 1) end
        if Next and Next() then return end
    end
    if kept then
        npcs, nodes = peerFinds, peerNodes
        for peer, f in pairs(now) do
            if not findsIn[peer] then Count(f, 1) end
        end
        for peer, f in pairs(findsIn) do
            if not now[peer] then Count(f, -1) end
        end
    end
    peerFinds, peerNodes, peerFindsFor, findsDone, findsIn = npcs, nodes, version, findsVis, now
end

-- A new recipe changes which items count, so every copy's finds: read over a few frames, the last answers given
-- meanwhile, as a creature targeted then read them all in one frame (106 ms). An arrival reads only its own copy
local findingAt
local function Finds(self)
    -- at once only while every copy's finds are kept: a read an arrival cut short left the rest to one frame (107 ms)
    if not peerFinds or findsVis == self.indexVersion and findsDone == findsVis then return ReadPeerFinds(self) end
    -- an error ends the job without word: one older than this has stopped
    if findingAt and GetTime() - findingAt < 30 then return end
    findingAt = GetTime()
    self:InFrames("Finds", function()
        -- an arrival cuts the read short: it reads again, the copies already read kept, each try waiting a frame
        repeat
            findingAt = GetTime()
            ReadPeerFinds(self, true)
        until findsDone == findsVis and findsVis == self.indexVersion
            and peerFindsFor == (self.sourceVersion and self.sourceVersion.shared or 0)
        findingAt = nil
    end)
end

-- In the warm-up's coroutine only
function CS:WarmFinds()
    ReadPeerFinds(self, true)
    self:GetModule("Listener").ReadFinds(Hold(function() return false end))
end

-- work(pause) run in the frame share, profiled as label: pause() between its steps holds it to the next frame. hurry:
-- the player waits on it, so it takes the larger share; atOnce: its first step runs now. Returns what stops it
function CS:InFrames(label, work, hurry, atOnce)
    local co = coroutine.create(function() work(Hold(function() return false end)) end)
    local ticker
    local Step = CS.Profile(label, function()
        local untilMs = CS:FrameShare(co, hurry)
        if not untilMs then return end
        warmUntil = untilMs
        local ok, err = coroutine.resume(co)
        if ok and coroutine.status(co) ~= "dead" then return end
        if ticker then ticker:Cancel() end
        if not ok then geterrorhandler()(err) end
    end)
    if atOnce then Step() end
    if coroutine.status(co) == "dead" then return function() end end
    ticker = C_Timer.NewTicker(0, Step)
    return function() ticker:Cancel() end
end

-- In the warm-up's coroutine only: the first trainer list, a copy at a time. Later ones rebuild through Refresh
function CS:WarmTrainers()
    for _ = 1, WARM_TRIES do
        if recorded then return end
        local key = RecordedKey(self)
        local t, from = SumRecorded(self, Hold(function() return recorded ~= nil or RecordedKey(self) ~= key end))
        if t and not recorded and RecordedKey(self) == key then
            recorded, recordedFor, recordedFrom = t, key, from
            return
        end
    end
end

-- A creature this account or another player found something counted on, by loot or by gathering its corpse. Other
-- Craftseeker players' are listed once per change, as every creature under the mouse and every empty record asks
function CS:HasFinds(npc)
    Finds(self)
    local own, b = self.data.gather.k[npc], self.data.bridges
    return (peerFinds[npc] or 0) > 0 or own and Counted(own.i) or b.dt[npc] ~= nil or b.dtSkins[npc] ~= nil
        or self:GetModule("Listener").HasFinds(npc)
end

-- The same for a node or chest, the built-in data's too
local builtinNodes
function CS:NodeHasFinds(id)
    if not builtinNodes then
        builtinNodes = {}
        for _, list in pairs(self.BUILTIN_GATHER or {}) do
            for i = 1, #list, 5 do
                if list[i] == 2 then builtinNodes[list[i + 1]] = true end
            end
        end
        for _, src in pairs(self.BUILTIN_ITEM_SOURCES or {}) do
            for _, object in ipairs(src[3]) do builtinNodes[object] = true end
        end
        self:AddBakedGathered("g", builtinNodes)
        for object in ((self.BUILTIN_PLAYER_SOURCES or {})[2] or ""):gmatch(",g(%d+)") do builtinNodes[tonumber(object)] = true end
    end
    Finds(self)
    local own = self.data.gather.g[id]
    return builtinNodes[id] or (peerNodes[id] or 0) > 0 or own and Counted(own.i) or self:GetModule("Listener").HasFinds("g" .. id)
end

-- for the later Recipes files
private.Recorded = Recorded
