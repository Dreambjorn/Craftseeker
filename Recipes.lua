-- Craftseeker: recipe index and lookups
local _, CS = ...

CS.recipes = {} -- [recipeID] = decoded record: built-in data, overlaid by what profession windows reported
CS.usedIn = {}  -- [reagentItemID] = { recipeID, ... }
CS.madeBy = {}  -- [outputItemID] = { recipeID, ... }

local FACTION_CODE = { Alliance = 1, Horde = 2 }
local AceEvent = LibStub("AceEvent-3.0")
local lowerNames = {} -- [itemID] or [-recipeID] = lower-case name, for search; a number key makes no string

-- An install's counts, gathering and misses; Share.lua loads after this file
local function LootView(peer, pool, part)
    return CS:GetModule("Share").LootView(peer, pool, part)
end

local function AddIndex(index, key, recipeID)
    local list = index[key]
    if not list then
        list = {}
        index[key] = list
    end
    for i = 1, #list do
        if list[i] == recipeID then return end
    end
    list[#list + 1] = recipeID
end

-- What is listed changes only with known recipes, proofs, favourites, new recipes or the settings: each bumps this, and
-- the visibility and use lists kept below start over
function CS:VisibilityChanged()
    self.visVersion = (self.visVersion or 0) + 1
end

function CS:IndexRecipe(recipeID, rec)
    self:VisibilityChanged()
    -- which items are counted changes only here and in RebuildIndex
    self.indexVersion = (self.indexVersion or 0) + 1
    -- a built-in record indexes from its flat list, so its reagent tables are only made when something reads them
    local flat = rawget(rec, "rl")
    if flat then
        for i = 1, #flat, 2 do AddIndex(self.usedIn, flat[i], recipeID) end
    else
        for _, r in ipairs(rec.r or {}) do AddIndex(self.usedIn, r[1], recipeID) end
    end
    if rec.o then
        AddIndex(self.madeBy, rec.o, recipeID)
    end
end

-- Built-in records decode their reagents ({ { itemID, qty }, ... }) on first use; most are never shown in a session
local LAZY = { __index = function(rec, key)
    if key ~= "r" then return nil end
    local r, list = {}, rawget(rec, "rl")
    for i = 1, #list, 2 do r[#r + 1] = { list[i], list[i + 1] } end
    rawset(rec, "r", r)
    return r
end }

local function Decode(d)
    return setmetatable({ n = d[1], p = d[2], o = d[3], q = d[4], rl = d[5] }, LAZY)
end

function CS:RebuildIndex()
    wipe(self.usedIn)
    wipe(self.madeBy)
    wipe(self.recipes)
    local verified = self.data.verified
    for recipeID, d in pairs(self.BUILTIN or {}) do
        -- a scanned window lists every recipe its profession has here
        local seen = verified[d[2]]
        if not seen or seen[recipeID] then
            self.recipes[recipeID] = Decode(d)
        end
    end
    for recipeID, rec in pairs(self.data.recipes) do
        self.recipes[recipeID] = rec
    end
    for recipeID, rec in pairs(self.recipes) do
        self:IndexRecipe(recipeID, rec)
    end
    -- recipeItems[itemID] = { recipeID, ... }: what each recipe item teaches
    self.recipeItems = {}
    for recipeID, s in pairs(self.BUILTIN_SOURCES or {}) do
        if s[4] > 0 then AddIndex(self.recipeItems, s[4], recipeID) end
    end
    self.indexVersion = (self.indexVersion or 0) + 1
end

-- A window's recipe the built-in data already holds as is: no need to save a copy
function CS:SameAsBuiltin(recipeID, rec)
    local d = self.BUILTIN and self.BUILTIN[recipeID]
    if not d or d[1] ~= rec.n or d[2] ~= rec.p or d[3] ~= rec.o or d[4] ~= (rec.q or 1) or #d[5] ~= 2 * #(rec.r or {}) then
        return false
    end
    for i, r in ipairs(rec.r) do
        if r[3] or d[5][2 * i - 1] ~= r[1] or d[5][2 * i] ~= r[2] then return false end
    end
    return true
end

-- Window scans used to save every recipe; copies of built-in ones are dropped at login, the rest stay
function CS:DropBuiltinCopies()
    for id, rec in pairs(self.data.recipes) do
        if self:SameAsBuiltin(id, rec) then self.data.recipes[id] = nil end
    end
end

function CS:SetRecipe(recipeID, rec)
    lowerNames[-recipeID] = nil
    self.data.recipes[recipeID] = rec
    self.recipes[recipeID] = rec
    self:IndexRecipe(recipeID, rec)
end

-- Built in without player proof, or not built in at all: hidden until the game shows it exists
function CS:NeedsProof(recipeID)
    return not (self.BUILTIN and self.BUILTIN[recipeID]) or (self.BUILTIN_UNCONFIRMED and self.BUILTIN_UNCONFIRMED[recipeID]) == true
end

-- On Forever for sure: built-in data players saw it in, our game showed it, or two other players' games did
function CS:IsProven(recipeID)
    return not self:NeedsProof(recipeID) or self.data.proven[recipeID] or self:SharedProof(recipeID)
        or self:WhoKnows(recipeID) ~= nil
end

-- The game showed a recipe exists here (window, spellbook, trainer, vendor, loot, quest reward); a hidden one is news
-- for other Craftseeker users
function CS:Prove(recipeID)
    if self.data.proven[recipeID] then return end
    self.data.proven[recipeID] = true
    self:VisibilityChanged()
    if self:NeedsProof(recipeID) then
        self:News()
        self:CountsChanged(true)
        AceEvent:SendMessage("CRAFTSEEKER_FILTER") -- the recipe may be listed now
    end
end

-- A recipe item for sale, looted or offered proves the recipes it teaches
function CS:ProveItem(itemID)
    for _, recipeID in ipairs(self.recipeItems[itemID] or {}) do self:Prove(recipeID) end
end

-- Recipes other Craftseeker users proved, counted by sender so one player's made-up installs unhide nothing.
-- proofVersion moves only when that list does: few arrivals prove anything new, and visibility is costly to redo
local sharedProof, sharedProofFor, proofVersion = nil, nil, 0

local function SameSet(a, b)
    if not a then return false end
    for k in pairs(a) do if not b[k] then return false end end
    for k in pairs(b) do if not a[k] then return false end end
    return true
end

local function ReadSharedProof(self)
    local version = self.sourceVersion and self.sourceVersion.shared or 0
    if sharedProofFor == version and sharedProof then return end
    local was, senders = sharedProof, {}
    sharedProofFor, sharedProof = version, {}
    for install, peer in pairs(self:Copies()) do
        local who = peer.from or install
        for id in pairs(peer.proven or {}) do
            senders[id] = senders[id] or {}
            senders[id][who] = true
            if next(senders[id], next(senders[id])) then sharedProof[id] = true end
        end
    end
    if not SameSet(was, sharedProof) then proofVersion = proofVersion + 1 end
end

function CS:SharedProof(recipeID)
    ReadSharedProof(self)
    return sharedProof[recipeID] == true
end

function CS:ProofVersion()
    ReadSharedProof(self)
    return proofVersion
end

-- Kept until a recipe, proof or known list changes: the start page redraws on every bag change
local recipeCount, countVis, countShared
function CS:CountRecipes()
    local vis, shared = self.visVersion or 0, self:ProofVersion()
    if recipeCount and countVis == vis and countShared == shared then return recipeCount end
    local n = 0
    for id in pairs(self.recipes) do
        if self:IsProven(id) then n = n + 1 end
    end
    recipeCount, countVis, countShared = n, vis, shared
    return n
end

-- Recipe books that are classes, not professions: those holding class spells, and Poisons, a rogue skill
function CS:ClassBooks()
    local books = { Poisons = true }
    for id, rec in pairs(self.recipes) do
        if rec.p and self.BUILTIN_CLASS and self.BUILTIN_CLASS[id] then books[rec.p] = true end
    end
    return books
end

-- How a recipe is learned, from the built-in data; nil when unknown. A new table each time, for a recipe's page: list
-- filters read the row itself (LearnRow), as keeping one of these per recipe held 1.7 MB
function CS:GetLearnInfo(recipeID)
    local s = self:LearnRow(recipeID)
    return s and {
        skill = s[1], how = s[2], cost = s[3], teach = s[4], favor = s[5], bound = s[6] == 1,
        side = s[7], vendors = s[8], quests = s[9], rep = s[10],
    } or nil
end

-- A recipe's BUILTIN_SOURCES row, or nil: [1] skill, [2] how, [4] recipe item, [7] faction, [8] vendors, [9] quests
function CS:LearnRow(recipeID)
    return self.BUILTIN_SOURCES and self.BUILTIN_SOURCES[recipeID]
end

-- Counts other than the built-in ones, summed per creature, with the creatures each item dropped from; each source
-- is rebuilt only after its own counts change, so a Drop Tables answer never rebuilds every other player, and a
-- lookup touches just the creatures that matter to the item. Our own loot is kept apart: it changes every corpse.
--   sharedTotals, fdTotals [npc] = { opened, own, name, items = { [itemID] = drops } }   Craftseeker, other loot addon users
--   ownTotals: the same for this account's loot
--   dtTotals[npc] = { kills, lootable, opened, items = { [itemID] = drops } }   Drop Tables users
--   sharedFrom, fdFrom, dtFrom, ownFrom [itemID] = { [npc] = true }
--   dtGrowth[npc]: the same, only what each install gained since the build behind BUILTIN_DT; filled as asked
local sharedTotals, sharedFrom, fdTotals, fdFrom, dtTotals, dtFrom, dtGrowth, dtCopies
local ownTotals, ownFrom, ownBuiltFor
local totalsFor = {} -- [source] = the version it was built for
local SOURCES = { "shared", "fd", "dt" }

-- The installs baked into this release (BUILTIN_INSTALLS), unpacked once into the shape a shared install has
local baked, bakedFrom
function CS:BakedInstalls()
    if baked and bakedFrom == self.BUILTIN_INSTALLS then return baked end
    baked, bakedFrom = {}, self.BUILTIN_INSTALLS
    for install, t in pairs(self.BUILTIN_INSTALLS or {}) do
        local counts, gather, c, g, i = {}, { k = {}, g = {}, c = {}, e = {} }, t[2], t[3], 1
        while i <= #c do
            local items = {}
            for j = i + 3, i + 2 + 2 * c[i + 2], 2 do items[c[j]] = c[j + 1] end
            counts[c[i]] = { opened = c[i + 1], items = items }
            i = i + 3 + 2 * c[i + 2]
        end
        i = 1
        while i <= #g do
            local items = {}
            for j = i + 5, i + 4 + 2 * g[i + 4], 2 do items[g[j]] = g[j + 1] end
            if gather[g[i]] then gather[g[i]][g[i + 1]] = { p = g[i + 2], k = g[i + 3], i = items } end
            i = i + 5 + 2 * g[i + 4]
        end
        baked[install] = { stamp = t[1], counts = counts, gather = gather }
    end
    return baked
end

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

-- A compact copy's text for a creature, the first player's, or nil
function CS:LeanNpc(npc)
    return (self:GetModule("Share").LeanNpcs()[npc] or ""):match("^[^\n]*\t([^\n]*)")
end

-- Every other Craftseeker install once, so none count twice: its copy, whole or loot-only, or the baked one when that is
-- newer or we never heard from it. Ours is counted apart, live
function CS:Installs()
    local out, held, me = {}, {}, self.data.install
    for install, peer in pairs(self.data.peers) do held[install] = peer end
    for install, l in pairs(self:GetModule("Share").LeanLoot()) do held[install] = held[install] or l end
    local bakedNow = self:BakedInstalls()
    for install, peer in pairs(held) do
        local b = bakedNow[install]
        out[#out + 1] = b and (peer.stamp or 0) < b.stamp and b or peer
    end
    for install, b in pairs(bakedNow) do
        if install ~= me and not held[install] then out[#out + 1] = b end
    end
    return out
end

-- own: only this account's loot changed; source: "shared", "fd" or "dt" when only that one did; counted: its totals
-- already follow (CountFD)
function CS:CountsChanged(own, source, counted)
    self.countsVersion = (self.countsVersion or 0) + 1
    -- this account's own counts changed (or everything did): own indexes rebuild on their own version
    if own or not source then self.ownVersion = (self.ownVersion or 0) + 1 end
    if not own then
        self.sourceVersion = self.sourceVersion or { shared = 0, fd = 0, dt = 0 }
        for _, s in ipairs(SOURCES) do
            if not source or (s == source and not counted) then self.sourceVersion[s] = self.sourceVersion[s] + 1 end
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
        if SKINS[item] then skins = skins + n else most = math.max(most, n) end
    end
    return skins > 0 and math.max(opened - skins, most) or opened
end

local function AddCounts(into, from, counts, own)
    for npc, c in pairs(counts) do
        local e, opened = Total(into, npc), CS.LootedCorpses(c.opened or 0, c.items)
        local tries = own and 0 or opened -- our own count in full
        e.opened = e.opened + Weigh(opened, tries)
        if own then e.own = e.own + opened end
        e.name = e.name or c.name
        for item, drops in pairs(c.items or {}) do
            if not SKINS[item] then
                e.items[item] = (e.items[item] or 0) + Weigh(drops, tries)
                from[item] = from[item] or {}
                from[item][npc] = true
            end
        end
    end
end

-- The fields before the items of a record in Listener.lua's lists, the last how many items follow, two numbers each
CS.FD_HEAD = { creatures = 4, gathered = 6 }

-- One record of those lists into its totals, or out of them with sign -1. What is left of a sum once every part is out
-- is rounding, far below the least one find can weigh (300 / 1,000,000)
local NOTHING = 1e-6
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
local function ReadList(text)
    local list, n = {}, 0
    for v in text:gmatch("[^,]+") do
        n = n + 1
        list[n] = tonumber(v) or v
    end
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

-- Each record of every other loot addon player once, through count: the built-in ones, and ours in their place where
-- we hold one. field is 2 for creatures, 3 for gathered. The lists are taken first, and anything changing them
-- meanwhile goes through CountFD or FDChanged, so a paused walk gives up. Returns true, or nil when given up
local function EachPlayer(self, kind, field, count, pause)
    local head, held, n = self.FD_HEAD[kind], self.data.bridges.fdSaved, 0
    local lists, overs = {}, {}
    for origin, b in pairs(self.BUILTIN_PLAYERS or {}) do
        local at = #lists + 1
        lists[at], overs[at] = b[field], held[origin] and held[origin][kind]
    end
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
        if type(list) == "string" then list = ReadList(list) end
        local i = 1
        while list[i] do
            if not over or not (kind == "creatures" and over[list[i]] or kind == "gathered" and over[list[i]][list[i + 1]]) then
                count(list, i, 1)
            end
            i = i + head + 2 * list[i + head - 1]
            n = n + 1
            if pause and n % PAUSE_EVERY == 0 and pause() then return nil end
        end
    end
    return true
end

local function SumShared(self, pause)
    local totals, from, pool = {}, {}, {}
    for _, peer in ipairs(self:Installs()) do
        AddCounts(totals, from, LootView(peer, pool, "counts") or {}, false)
        if pause and pause() then return nil end
    end
    return totals, from
end

local function SumFD(self, pause)
    local totals, from = {}, {}
    if EachPlayer(self, "creatures", 2, function(list, i, sign) CountCreature(list, i, sign, totals, from) end, pause) then
        return totals, from
    end
end

-- Every Drop Tables install we hold, by creature: the live copy, or the built-in heard one where it has more kills
local heardDT, heardFrom
local function DTCopies(self)
    local live, b = self.data.bridges.dt, self.BUILTIN_DT_HEARD
    if not b then return live end
    if heardFrom ~= b then
        heardDT, heardFrom = {}, b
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
            heardDT[npc] = copies
        end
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
    end
    return out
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
        AddCounts(ownTotals, ownFrom, self.data.counts, true)
    end
    if Stale(self, totalsFor, "shared") then
        local function Keep(t, f) sharedTotals, sharedFrom = t, f end
        if sharedTotals then Refresh(self, "totals shared", "shared", SumShared, Keep) else Keep(SumShared(self)) end
    end
    -- other loot addon players are added up once; from then on CountFD keeps them
    if Stale(self, totalsFor, "fd") then
        local function Keep(t, f) fdTotals, fdFrom = t, f end
        if fdTotals then Refresh(self, "totals fd", "fd", SumFD, Keep) else Keep(SumFD(self)) end
    end
    if Stale(self, totalsFor, "dt") then
        dtTotals, dtFrom, dtGrowth, dtCopies = {}, {}, {}, DTCopies(self)
        for npc, origins in pairs(dtCopies) do
            local t = { kills = 0, lootable = 0, opened = 0, items = {} }
            for _, o in pairs(origins) do
                for bucket, m in pairs(o.b) do
                    t.kills, t.lootable, t.opened = t.kills + m[1], t.lootable + m[2], t.opened + m[3]
                    for item, drops in pairs(o.i[bucket] or {}) do
                        if not SKINS[item] then
                            t.items[item] = (t.items[item] or 0) + drops
                            dtFrom[item] = dtFrom[item] or {}
                            dtFrom[item][npc] = true
                        end
                    end
                end
            end
            dtTotals[npc] = t
        end
    end
end

-- What Drop Tables users gained of a creature since the build behind BUILTIN_DT, summed as Drop Tables sums it: an
-- install weighs 300 kills at most, and of each group size only the kills past what the build holds count
local function DTGrowth(self, npc, base)
    if dtGrowth[npc] ~= nil then return dtGrowth[npc] end
    local g, built = { kills = 0, lootable = 0, opened = 0, items = {} }, DTBuilt(self, base)
    for origin, o in pairs(dtCopies[npc] or {}) do
        local all = 0
        for _, m in pairs(o.b) do all = all + m[1] end
        local factor, known = all > PLAYER_WEIGHT and PLAYER_WEIGHT / all or 1, built[origin]
        if type(known) == "number" then known = { [1] = known } end
        for bucket, m in pairs(o.b) do
            local old = known and known[bucket] or 0
            local f = factor * (not known and 1 or m[1] > old and (m[1] - old) / m[1] or 0)
            if f > 0 then
                g.kills, g.lootable, g.opened = g.kills + m[1] * f, g.lootable + m[2] * f, g.opened + m[3] * f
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

-- Drop rates for an item: the built-in counts plus what Drop Tables users gained since (or their live counts where the
-- built-in rate isn't theirs and they have more kills), this account's own loot, other Craftseeker users' (baked or
-- live, each install once) and other loot addon users' counts.
-- { { npc, name, chance %, kills }, ... }, best first; nil when nobody has seen it drop
function CS:GetDropRates(itemID)
    self:BuildTotals()
    local byNpc, out = {}, {}
    local function Entry(npc, name)
        local e = byNpc[npc]
        if not e then
            e = { npc = npc, name = name or "", drops = 0, kills = 0, sample = 0 }
            byNpc[npc] = e
            out[#out + 1] = e
        end
        return e
    end
    local r = self.BUILTIN_RATES and self.BUILTIN_RATES[itemID]
    for i = 1, r and #r or 0, 4 do
        local e = Entry(r[i], r[i + 1])
        e.drops, e.kills, e.sample, e.baked = r[i + 2] / 10000 * r[i + 3], r[i + 3], r[i + 3], true
    end
    for _, from in ipairs({ sharedFrom, fdFrom, dtFrom }) do
        for npc in pairs(from[itemID] or {}) do Entry(npc, sharedTotals[npc] and sharedTotals[npc].name) end
    end
    for npc in pairs(ownFrom[itemID] or {}) do Entry(npc, ownTotals[npc].name) end
    local covered = self:DTCovered(itemID)
    for _, e in ipairs(out) do
        local dt, base = dtTotals[e.npc], covered and self.BUILTIN_DT and self.BUILTIN_DT[e.npc]
        local baseDrops = 0
        for i = 5, base and 4 + 2 * base[4] or 0, 2 do
            if base[i] == itemID then baseDrops = base[i + 1] end
        end
        -- Drop Tables' database counts here, a kill without the item too, plus what its users gained since. A built-in
        -- rate it has no drop for came from elsewhere, and their live counts replace it when they have more kills
        if base and (baseDrops > 0 or not e.baked) then
            local grow = DTGrowth(self, e.npc, base)
            local kills, lootable, opened = base[1] + grow.kills, base[2] + grow.lootable, base[3] + grow.opened
            if (grow.kills > 0 or not e.baked) and opened > 0 and lootable > 0 then
                e.drops = (baseDrops + (grow.items[itemID] or 0)) / opened * lootable
                e.kills, e.sample = kills, kills * opened / lootable
            end
        elseif dt and dt.opened > 0 and dt.kills > e.kills then
            -- sample: the rate rests on the opened corpses, scaled to kills, so it never claims more certainty than it has
            e.drops, e.kills, e.sample = (dt.items[itemID] or 0) / dt.opened * dt.lootable, dt.kills, dt.kills * dt.opened / dt.lootable
        end
        -- every opened corpse counts, also those without the item
        local s, fd, own = sharedTotals[e.npc], fdTotals[e.npc], ownTotals[e.npc]
        local drops = (s and s.items[itemID] or 0) + (fd and fd.items[itemID] or 0) + (own and own.items[itemID] or 0)
        local kills = (s and s.opened or 0) + (fd and fd.opened or 0) + (own and own.opened or 0)
        e.drops, e.kills, e.sample = e.drops + drops, e.kills + kills, e.sample + kills
        if own and own.own > 0 then e.own = own.own end
    end
    for i = #out, 1, -1 do
        if out[i].kills <= 0 then table.remove(out, i) end
    end
    if #out == 0 then return nil end
    for _, e in ipairs(out) do
        e.chance = e.drops / e.kills * 100
        if e.name == "" then e.name = self:NpcName(e.npc) or self:SeenNpcName(e.npc) or ("NPC " .. e.npc) end
    end
    table.sort(out, function(a, b) return a.chance > b.chance end)
    return out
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

-- A source's key, and its kind and profession
local function SourceKey(kind, id, prof)
    -- earlier versions saved some disenchants as containers opened
    if kind == "c" and CS.IsGear(id) then kind, prof = "e", "Disenchanting" end
    -- each profession takes its own loot from a corpse; a node or chest has only one kind, though some are mislabelled
    return kind == "k" and kind .. id .. ":" .. (prof or "?") or kind .. id, kind, prof
end

-- weighed: another player's tries of each source; without it the record counts in full
local function AddGather(index, kind, id, e, tries, weighed)
    if not e or not e.k or e.k <= 0 then return end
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
        t.k, t.drops = t.k + Weigh(e.k, all), t.drops + Weigh(drops, all)
        t.p, t.n = Prof(t.p, prof), t.n or e.n
    end
end

-- Another Craftseeker user's gathering. A source's empty tries, and disenchants saved as containers, come apart from
-- its finds, so the player's tries of each source are added up and weighed together
local playerTries = {}
local function AddPlayer(index, tries, gather, misses)
    gather = gather or {}
    wipe(playerTries)
    for kind, book in pairs(gather) do
        for id, e in pairs(book) do
            if (e.k or 0) > 0 then
                local key = SourceKey(kind, id, e.p)
                playerTries[key] = (playerTries[key] or misses and misses[key] or 0) + e.k
            end
        end
    end
    for key, n in pairs(playerTries) do tries[key] = (tries[key] or 0) + Weigh(n, n) end
    for key, n in pairs(misses or {}) do
        if not playerTries[key] then tries[key] = (tries[key] or 0) + Weigh(n, n) end
    end
    for kind, book in pairs(gather) do
        for id, e in pairs(book) do AddGather(index, kind, id, e, nil, playerTries) end
    end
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
    local index, tries, pool = {}, {}, {}
    for _, peer in ipairs(self:Installs()) do
        local _, gather, misses = LootView(peer, pool, "gather")
        AddPlayer(index, tries, gather, misses)
        if pause and pause() then return nil end
    end
    return index, tries
end

local function SumFDGather(self, pause)
    local index, tries = {}, {}
    if EachPlayer(self, "gathered", 3, function(list, i, sign) CountGathered(list, i, sign, index, tries) end, pause) then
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
            Refresh(self, "gather shared", "shared", SumSharedGather, Keep)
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

-- Where an item is gathered: { { kind, id, p = profession, n = name, k = times, drops, chance %, own }, ... }, best first
local function GatherRates(self, itemID)
    BuildGather(self)
    local merged = {}
    -- names come in the sender's language: ours wins, then the one most times gathered
    local nameK = {}
    for _, index in ipairs({ ownGather, sharedGather, dtGather, fdGather }) do
        for key, t in pairs(index[itemID] or {}) do
            local m = merged[key]
            if not m then
                m = { kind = t.kind, id = t.id, k = 0, drops = 0, own = 0 }
                merged[key] = m
            end
            m.drops = m.drops + t.drops
            -- Drop Tables' skins stand in for the built-in ones, so they count only where the built-in ones don't
            if index == dtGather then m.k = m.k + dtTries[key] end
            m.p = Prof(m.p, t.p)
            if t.n and (nameK[key] or 0) < (index == ownGather and math.huge or t.k) then
                m.n, nameK[key] = t.n, index == ownGather and math.huge or t.k
            end
        end
    end
    -- live counts replace an item's built-in figure only when they hold that item; otherwise it stays
    for key, t in pairs(builtinGather[itemID] or {}) do
        local live = t.kind == "k" and liveSkinItems[t.id]
        if not (live and live[itemID]) then
            local m = merged[key]
            if not m then
                m = { kind = t.kind, id = t.id, p = t.p, n = t.n, k = 0, drops = 0, own = 0 }
                merged[key] = m
            end
            m.k, m.drops = m.k + t.k, m.drops + t.drops
            m.p, m.n = Prof(m.p, t.p), m.n or t.n
        end
    end
    local out = {}
    for key, m in pairs(merged) do
        m.own = ownTries[key] or 0
        m.k = m.k + m.own + (sharedTries[key] or 0) + (fdTries[key] or 0)
        m.chance = math.min(m.drops / m.k, 1) * 100
        -- a known node's profession beats whatever a recording said
        if m.kind == "g" then m.p = self:NodeProf(m.id) or m.p end
        out[#out + 1] = m
    end
    if #out == 0 then return nil end
    table.sort(out, function(a, b) return a.chance > b.chance end)
    return out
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

-- After login, out of combat, what the window's first page needs is built WARM_MS of each frame, as the compendium's
-- index is: in one go it stalled the first opening. A lookup meanwhile builds as before, and the warm-up drops its copy
local WARM_MS, WARM_TRIES = 3, 3
local warmUntil, warmed = 0, false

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

-- Rebuilds of sums already built, one at a time and WARM_MS of each frame, while the old sums answer: in one go,
-- other players' new counts stalled a frame up to 45 ms. key names the sum; source "fd" also restarts on CountFD
local refreshing, queue, refresher = {}, {}, nil
function Refresh(self, key, source, sum, keep)
    if refreshing[key] then
        refreshing[key] = "again"
        return
    end
    refreshing[key] = true
    queue[#queue + 1] = function()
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
    end
    if refresher then return end
    local work = coroutine.create(function()
        while queue[1] do table.remove(queue, 1)() end
        -- kept drop lists follow countsVersion
        self.countsVersion = (self.countsVersion or 0) + 1
        AceEvent:SendMessage("CRAFTSEEKER_COUNTS")
    end)
    refresher = C_Timer.NewTicker(0, CS.Profile("Refresh", function()
        if UnitAffectingCombat("player") then return end
        warmUntil = debugprofilestop() + WARM_MS
        local ok, err = coroutine.resume(work)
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
    local work = coroutine.create(function()
        Warm(self, totalsFor, "shared", SumShared, function(t, f) sharedTotals, sharedFrom = t, f end)
        Warm(self, totalsFor, "fd", SumFD, function(t, f) fdTotals, fdFrom = t, f end)
        coroutine.yield()
        self:BuildTotals() -- ours and Drop Tables users': few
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
        BuildGather(self)
        -- each of these in a frame of its own; the finds over several
        coroutine.yield()
        self:WarmFinds()
        coroutine.yield()
        self:IsSourceNpc(0)
        coroutine.yield()
        self:WarmTrainers()
        coroutine.yield()
        self:CountRecipes()
        local reagents = {}
        for itemID in pairs(self.usedIn) do reagents[#reagents + 1] = itemID end
        local Next = Hold(function() return false end)
        for _, itemID in ipairs(reagents) do
            self:GetUses(itemID)
            Next()
        end
    end)
    local ticker
    -- profiled by name, so its slices show in /cs profiler
    ticker = C_Timer.NewTicker(0, CS.Profile("Warm-up", function()
        if UnitAffectingCombat("player") then return end
        warmUntil = debugprofilestop() + WARM_MS
        local ok, err = coroutine.resume(work)
        if not ok then
            ticker:Cancel()
            geterrorhandler()(err)
        elseif coroutine.status(work) == "dead" then
            ticker:Cancel()
        end
    end))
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

-- Disenchants counted by us and other Craftseeker users: [itemID] = { k, own, items = { [material] = times } }. The
-- index above holds an item only under what it gave, so its chances leave out the disenchants that gave something else
local disenchants, disenchantsFor
function CS:Disenchants()
    BuildGather(self)
    if disenchants and disenchantsFor == disenchantStamp then return disenchants end
    disenchants, disenchantsFor = {}, disenchantStamp
    local function Add(gather, misses, own)
        -- one player's disenchants of an item can come apart; they are weighed together, as above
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
        for id, one in pairs(all) do
            local t, tries = disenchants[id] or { k = 0, own = 0, items = {} }, own and 0 or one.k
            disenchants[id], t.k = t, t.k + Weigh(one.k, tries)
            if own then t.own = t.own + one.k end
            for material, times in pairs(one.items) do
                t.items[material] = (t.items[material] or 0) + Weigh(times, tries)
            end
        end
    end
    Add(self.data.gather, nil, true)
    local pool = {}
    for _, peer in ipairs(self:Installs()) do
        local _, gather, misses = LootView(peer, pool, "gather")
        Add(gather, misses, false)
    end
    return disenchants
end

function CS.PlayerFaction()
    return FACTION_CODE[UnitFactionGroup("player")] or 0
end

-- True when the entry (faction code 0 = both or unknown) is open to this character
local function ForMe(faction, mine)
    return faction == 0 or faction == mine
end
CS.ForMe = ForMe

local function MapName(uiMap)
    local info = uiMap and uiMap > 0 and C_Map.GetMapInfo(uiMap)
    return info and info.name or nil
end

-- Whether a trainer or vendor serves this character: the faction players saw when speaking to it, else the listed one,
-- else QuestieDB's. Listed 0 often means unknown: trainers outside the built-in lists never had theirs recorded
local function ServesMe(npc, listed, mine)
    local side = CS:SeenNpc(npc).faction or listed ~= 0 and listed or CS:QuestieNpcSide(npc)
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

-- How zones are compared: sources differ in capitals and in a leading "The" ("Deadmines", "The Deadmines"), which no
-- two places differ in
function CS.ZoneKey(zone)
    return (zone:lower():gsub("^the ", ""))
end

-- Azeroth and its continents, which the built-in data names where it knows no better
local WIDE, wide = { [947] = true, [1414] = true, [1415] = true }, nil
local function IsWide(zone)
    if not wide then
        wide = {}
        for uiMap in pairs(WIDE) do wide[MapName(uiMap) or 0] = true end
    end
    return wide[zone]
end

-- Zone lists as one, each place once as first spelled, and a continent only when that is all there is. "?" is what
-- earlier versions saved while the game had no zone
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
    if type(p) == "string" then return { p } end
    local out, continent = {}, nil
    for _, uiMap in ipairs(p or {}) do
        if WIDE[uiMap] then continent = MapName(uiMap) else out[#out + 1] = MapName(uiMap) end
    end
    return #out == 0 and continent and (self:NpcZones(npcID) or { continent }) or out
end

-- Quests that teach a recipe, this character's faction only: { quest, name, giver, zone, level }
function CS:GetRecipeQuests(recipeID)
    local q = self.BUILTIN_QUESTS and self.BUILTIN_QUESTS[recipeID]
    if not q then return nil end
    local mine, out = self.PlayerFaction(), {}
    for i = 1, #q, 7 do
        if ForMe(q[i + 4], mine) then
            out[#out + 1] = { quest = q[i], name = q[i + 1] ~= "" and q[i + 1] or ("Quest " .. q[i]),
                giver = q[i + 2] ~= "" and q[i + 2] or nil, zone = MapName(q[i + 3]), level = q[i + 5] > 0 and q[i + 5] or nil,
                pin = self:GetPin(q[i + 6]) }
        end
    end
    return #out > 0 and out or nil
end

-- Trainers players spoke to, ours and other Craftseeker users': [recipeID] = { npc, name, faction, uiMap, copper, ... },
-- rebuilt when either changes
local recorded, recordedFor
local function SumRecorded(self, pause)
    local out, peers = {}, {}
    local function Add(npc, id, copper, e)
        local list = out[id] or {}
        out[id] = list
        for i = 1, #list, 5 do
            if list[i] == npc then return end
        end
        local f = e.f == 1 and 1 or e.f == 2 and 2 or 0
        for _, v in ipairs({ npc, self:NpcName(npc) or e.n or self:GameNpcName(npc) or ("NPC " .. npc), f, e.p and e.p[1] or 0,
            copper }) do
            list[#list + 1] = v
        end
    end
    for npc, book in pairs(self.data.trainers or {}) do
        for id, copper in pairs(book) do Add(npc, id, copper, self.data.npcs[npc] or {}) end
    end
    -- taken first: a paused walk never steps through a table changed meanwhile
    for _, peer in pairs(self:Copies()) do peers[#peers + 1] = peer end
    for _, peer in ipairs(peers) do
        for npc, book in pairs(peer.trainers or {}) do
            local e = self.data.npcs[npc] or self.ReadNpc(peer.npcs and peer.npcs[npc] or self:LeanNpc(npc)) or {}
            for id, copper in pairs(book) do Add(npc, id, copper, e) end
        end
        if pause and pause() then return nil end
    end
    return out
end

local function RecordedKey(self)
    return (self.ownVersion or 0) .. ":" .. (self.sourceVersion and self.sourceVersion.shared or 0)
end

local function Recorded(self)
    local key = RecordedKey(self)
    if recordedFor ~= key then
        recordedFor = key
        local function Keep(t) recorded = t end
        if recorded then Refresh(self, "trainers", nil, SumRecorded, Keep) else Keep(SumRecorded(self)) end
    end
    return recorded
end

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

-- A creature this account or another player found something counted on, by loot or by gathering its corpse. Other
-- Craftseeker players' are listed once per change, as every creature under the mouse and every empty record asks
local peerFinds, peerNodes, peerFindsFor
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
local function CopyFinds(peer)
    local f = findsOf[peer]
    if f then return f end
    local counts, gather = LootView(peer, findsPool)
    local npcs, nodes = {}, {}
    gather = gather or {}
    for id, c in pairs(counts or {}) do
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
    if peerFinds and peerFindsFor == version then return end
    FreshFinds(self)
    local vis, npcs, nodes = findsVis, {}, {}
    local Next = spread and Hold(function()
        return Version() ~= version or findsVis ~= vis or peerFinds ~= nil and peerFindsFor == version
    end)
    for _, peer in ipairs(self:Installs()) do
        local f = CopyFinds(peer)
        for _, id in ipairs(f.npcs) do npcs[id] = true end
        for _, id in ipairs(f.nodes) do nodes[id] = true end
        if Next and Next() then return end
    end
    peerFinds, peerNodes, peerFindsFor = npcs, nodes, version
end

-- In the warm-up's coroutine only
function CS:WarmFinds()
    ReadPeerFinds(self, true)
    self:GetModule("Listener").ReadFinds(Hold(function() return false end))
end

-- work(pause) run WARM_MS of each frame, profiled as label: pause() between its steps holds it to the next frame
function CS:InFrames(label, work)
    local co = coroutine.create(function() work(Hold(function() return false end)) end)
    local ticker
    ticker = C_Timer.NewTicker(0, CS.Profile(label, function()
        warmUntil = debugprofilestop() + WARM_MS
        local ok, err = coroutine.resume(co)
        if ok and coroutine.status(co) ~= "dead" then return end
        ticker:Cancel()
        if not ok then geterrorhandler()(err) end
    end))
end

-- In the warm-up's coroutine only: the first trainer list, a copy at a time. Later ones rebuild through Refresh
function CS:WarmTrainers()
    for _ = 1, WARM_TRIES do
        if recorded then return end
        local key = RecordedKey(self)
        local t = SumRecorded(self, Hold(function() return recorded ~= nil or RecordedKey(self) ~= key end))
        if t and not recorded and RecordedKey(self) == key then
            recorded, recordedFor = t, key
            return
        end
    end
end

function CS:HasFinds(npc)
    ReadPeerFinds(self)
    local own, b = self.data.gather.k[npc], self.data.bridges
    return peerFinds[npc] or own and Counted(own.i) or b.dt[npc] ~= nil or b.dtSkins[npc] ~= nil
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
        for _, b in pairs(self:BakedInstalls()) do
            for object in pairs(b.gather.g) do builtinNodes[object] = true end
        end
        for object in ((self.BUILTIN_PLAYER_SOURCES or {})[2] or ""):gmatch(",g(%d+)") do builtinNodes[tonumber(object)] = true end
    end
    ReadPeerFinds(self)
    local own = self.data.gather.g[id]
    return builtinNodes[id] or peerNodes[id] or own and Counted(own.i) or self:GetModule("Listener").HasFinds("g" .. id)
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
        for _, b in pairs(self:BakedInstalls()) do
            for id in pairs(b.gather.k) do set[id] = true end
        end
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

-- What we and other Craftseeker users saw of a creature: name, "lo-hi" level, zones (most seen first), pin, and the
-- lowest (sureLo) and highest (sureHi) level that we or two players saw.
-- Kept until players' data changes or we learn the creature again: a table can ask for hundreds of creatures per redraw.
-- An arrival forgets only the creatures whose texts it changed, by what was last read of each install
local seenCache, seenVersion = {}, nil
local seenNpcsOf, seenWho, seenLean = {}, {}, nil

-- nil forgets every creature
function CS:ForgetSeenNpc(npc)
    if npc then seenCache[npc] = nil else wipe(seenCache) end
end

local NONE = {}
local function Forget(old, new, all)
    if not next(seenCache) then return end
    old, new = old or NONE, new or NONE
    for npc, text in pairs(old) do
        if all or new[npc] ~= text then seenCache[npc] = nil end
    end
    for npc, text in pairs(new) do
        if all or old[npc] ~= text then seenCache[npc] = nil end
    end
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
end

function CS:SeenNpc(npc)
    local version = self.sourceVersion and self.sourceVersion.shared or 0
    if seenVersion ~= version then
        SeenChanged(self)
        seenVersion = version
    end
    local hit = seenCache[npc]
    if hit then return hit end
    local own = self.data.npcs[npc]
    local name, lo, hi, pin, times = own and own.n, own and own.lo, own and own.hi, own and own.p, {}
    local rank, faction = own and own.r, own and own.f
    local sureLo, sureHi, lows, highs = lo, hi, {}, {}
    for zone, n in pairs(own and own.z or {}) do times[zone] = n end
    local function Add(text, who)
        local e = self.ReadNpc(text, true)
        if e then
            -- the read's tables are refilled by the next one: the pin is copied
            if not pin and e.p then pin = { e.p[1], e.p[2], e.p[3] } end
            name, rank, faction = name or e.n, rank or e.r, faction or e.f
            if e.lo then Note(lows, e.lo, who) end
            if e.hi then Note(highs, -e.hi, who) end
            if e.lo and (not lo or e.lo < lo) then lo = e.lo end
            if e.hi and (not hi or e.hi > hi) then hi = e.hi end
            for zone, n in pairs(e.z or {}) do times[zone] = (times[zone] or 0) + n end
        end
    end
    -- by sender like SharedProof, so one player's several installs count once
    for install, peer in pairs(self.data.peers) do
        local text = peer.npcs and peer.npcs[npc]
        if text then Add(text, peer.from or install) end
    end
    for who, text in (self:GetModule("Share").LeanNpcs()[npc] or ""):gmatch("([^\n]*)\t([^\n]*)") do Add(text, who) end
    if lows.second then sureLo = math.min(sureLo or lows.second, lows.second) end
    if highs.second then sureHi = math.max(sureHi or -highs.second, -highs.second) end
    local zones = {}
    for zone in pairs(times) do zones[#zones + 1] = zone end
    table.sort(zones, function(a, b) return times[a] > times[b] end)
    local level = lo and (hi and hi > lo and (lo .. "-" .. hi) or tostring(lo)) or nil
    hit = { name = name, level = level, zones = zones, pin = pin and { pin[1], pin[2] / 1000, pin[3] / 1000 },
        rank = SEEN_RANK[rank or 0], faction = faction, sureLo = sureLo, sureHi = sureHi }
    seenCache[npc] = hit
    return hit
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
        local who = q.g and self:SeenNpc(q.g)
        local zones = q.g and self:GetPlaces(q.g) or {}
        -- ours, then the built-in name: others' saved by older versions may be in another language
        local built = self.BUILTIN_REWARDS and self.BUILTIN_REWARDS[id]
        local name = own and q.n ~= "" and q.n or built and built[1] ~= "" and built[1] or q.n ~= "" and q.n
        local e = { quest = id, name = name or ("Quest " .. id), unnamed = not name,
            giver = q.g and (self:NpcName(q.g) or who.name), zone = zones[1] or (who and who.zones[1]),
            pin = q.g and (self:GetPin(q.g) or who.pin), opposite = not ours }
        seen[id] = e
        out[#out + 1] = e
    end
    for id, q in pairs(self.data.quests) do Take(id, q, true) end
    for _, peer in pairs(self:Copies()) do
        for id, q in pairs(peer.quests or {}) do Take(id, q) end
    end
    return out
end

-- Where we or another Craftseeker user stood looting an object
function CS:SeenObjectPin(objectID)
    local p = self.data.objectPins[objectID]
    if not p then
        for _, peer in pairs(self:Copies()) do
            p = peer.objectPins and peer.objectPins[objectID]
            if p then break end
        end
    end
    return p and { p[1], p[2] / 1000, p[3] / 1000 } or nil
end

-- Zones an object was looted in, by us and other Craftseeker users, most loots first
function CS:SeenObjectZones(objectID)
    local times = {}
    for zone, n in pairs(self.data.objects[objectID] or {}) do times[zone] = n end
    for _, peer in pairs(self:Copies()) do
        for zone, n in pairs(peer.objects and peer.objects[objectID] or {}) do times[zone] = (times[zone] or 0) + n end
    end
    local out = {}
    for zone in pairs(times) do out[#out + 1] = zone end
    table.sort(out, function(a, b) return times[a] > times[b] end)
    return out
end

-- Zones an item is fished in: built-in ones (no count) and catches by us and other Craftseeker users;
-- { zone, n = catches, own }, most catches first
function CS:FishZones(itemID)
    local own = self.data.sources[itemID] and self.data.sources[itemID].fish or {}
    local times = {}
    for _, uiMap in ipairs(self.BUILTIN_FISH and self.BUILTIN_FISH[itemID] or {}) do
        local zone = MapName(uiMap)
        if zone then times[zone] = 0 end
    end
    for zone, n in pairs(own) do
        if zone ~= "?" then times[zone] = (times[zone] or 0) + n end
    end
    for _, peer in pairs(self:Copies()) do
        for zone, n in pairs(peer.fish and peer.fish[itemID] or {}) do times[zone] = (times[zone] or 0) + n end
    end
    local out = {}
    for zone, n in pairs(times) do out[#out + 1] = { zone = zone, n = n, own = own[zone] or 0 } end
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

-- One item's price texts as read, by the copy's prices table: stored copies are replaced whole, never changed, and an
-- item page asks for each four times a draw. Read-only: they are handed out as they are
local pricesItem, pricesRead = nil, setmetatable({}, { __mode = "k" })
local function CopyPrices(self, peer, itemID)
    local texts = peer.prices
    local text = texts and texts[itemID]
    if not text then return nil end
    if pricesItem ~= itemID then
        pricesItem = itemID
        wipe(pricesRead)
    end
    local hit = pricesRead[texts]
    if not hit then
        hit = self.ReadPrices(text)
        pricesRead[texts] = hit
    end
    return hit
end

-- Every price seen for an item: [npc] = { { copper, stack, tier, bartering }, ... }, built-in ones over ours over
-- other users'. One saved before standings were kept has no tier, and counts only where no other price is known
function CS:VendorPrices(itemID)
    local out, Add = PriceBook()
    local stacks, old = {}, {}
    local function AddSeen(prices)
        for npc, p in pairs(prices or {}) do
            if not p.s then old[#old + 1] = { npc, p } end
            for standing = 1, p.s and 8 or 0 do
                for rank = 0, 2 do Add(npc, p.s[standing * 10 + rank], p[2], PriceTier(standing), rank) end
            end
        end
    end
    local vendors = self.BUILTIN_VENDORS and self.BUILTIN_VENDORS[itemID] or {}
    for i = 1, #vendors, 6 do
        stacks[vendors[i]] = vendors[i + 5]
        Add(vendors[i], vendors[i + 4], vendors[i + 5], 5, 0)
    end
    local honored = self.BUILTIN_HONORED and self.BUILTIN_HONORED[itemID] or {}
    for i = 1, #honored, 2 do Add(honored[i], honored[i + 1], stacks[honored[i]] or 1, 6, 0) end
    AddSeen(self.data.prices[itemID])
    for _, peer in pairs(self:Copies()) do
        AddSeen(CopyPrices(self, peer, itemID))
    end
    for _, e in ipairs(old) do
        if not out[e[1]] then Add(e[1], e[2][1], e[2][2]) end
    end
    return out
end

-- The same for what trainers ask to teach a recipe; Bartering doesn't cut training (measured up to build 71139)
function CS:TrainerPrices(recipeID)
    local out, Add = PriceBook()
    local built = self.BUILTIN_TRAINERS and self.BUILTIN_TRAINERS[recipeID] or {}
    for i = 1, #built, 5 do Add(built[i], built[i + 4], 1, 5, 0) end
    local honored = self.BUILTIN_TRAINERS_HONORED and self.BUILTIN_TRAINERS_HONORED[recipeID] or {}
    for i = 1, #honored, 2 do Add(honored[i], honored[i + 1], 1, 6, 0) end
    local sources = { self.data }
    for _, peer in pairs(self:Copies()) do sources[#sources + 1] = peer end
    for _, src in ipairs(sources) do
        for npc, book in pairs(src.trainerPrices or {}) do
            local p = book[recipeID]
            for standing = 1, p and 8 or 0 do Add(npc, p[standing], 1, PriceTier(standing), 0) end
        end
    end
    for _, src in ipairs(sources) do
        for npc, book in pairs(src.trainers or {}) do
            if not out[npc] then Add(npc, book[recipeID], 1) end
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
    local faction = self:SeenNpc(npc).faction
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
    for _, peer in pairs(self:Copies()) do
        for npc, p in pairs(CopyPrices(self, peer, itemID) or NONE) do out[npc] = out[npc] or p end
    end
    return out, own
end

-- The vendors the built-in data, we or another player saw with an item's stock limited, [npc] = true
function CS:VendorsLimited(itemID)
    local out = {}
    for _, id in ipairs(self.BUILTIN_LIMITED and self.BUILTIN_LIMITED[itemID] or NONE) do out[id] = true end
    local function AddSeen(prices)
        for npc, p in pairs(prices or NONE) do
            if p.l then out[npc] = true end
        end
    end
    AddSeen(self.data.prices[itemID])
    for _, peer in pairs(self:Copies()) do AddSeen(CopyPrices(self, peer, itemID)) end
    return out
end

function CS:VendorLimited(itemID, npc)
    return self:VendorsLimited(itemID)[npc] == true
end

-- What vendors ask for an item besides money, [npc] = { kind, id, count, ..., stack = }, ours over others' over the
-- built-in ones; and ours
function CS:VendorCosts(itemID)
    local own, out = self.data.costs[itemID] or {}, {}
    for npc, c in pairs(own) do out[npc] = c end
    for _, peer in pairs(self:Copies()) do
        for npc, c in pairs(peer.costs and peer.costs[itemID] or {}) do out[npc] = out[npc] or c end
    end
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
    if how:find("[tdwcal]") or how == "" then return true end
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

CS.missingNames = {} -- [itemID] = true: shown before the client had its name
local requested = {} -- [itemID] = GetTime(), once a session: the server answers even for items it lacks, and each answer redraws

-- Only for an item the window shows; searches never ask, as they read thousands of names on every redraw
function CS:LoadItem(itemID)
    if requested[itemID] or C_Item.IsItemDataCachedByID(itemID) then return end
    requested[itemID] = GetTime()
    C_Item.RequestLoadItemDataByID(itemID)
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
                self:LoadItem(id)
            end
        end
    end
end

-- quiet: a search reading names, which marks nothing for a redraw
-- The name built in for an item the client hasn't cached yet: reagents and recipe items, or the containers and devices
-- they come from
local function Baked(self, itemID)
    return self.BUILTIN_ITEMS and self.BUILTIN_ITEMS[itemID] or self.BUILTIN_SOURCE_ITEMS and self.BUILTIN_SOURCE_ITEMS[itemID]
end

-- A cached item's name never changes in a session; searches and list sorts ask for thousands. nameEpoch moves with
-- each name learned, and named[epoch] is that item, so a search's kept matches look again at those alone
local nameCache, nameEpoch, named = {}, 0, {}
function CS:ItemName(itemID, quiet)
    local name = nameCache[itemID]
    if name then return name end
    name = C_Item.GetItemNameByID(itemID)
    if name then
        nameCache[itemID], nameEpoch = name, nameEpoch + 1
        named[nameEpoch] = itemID
        return name
    end
    if not quiet then self.missingNames[itemID] = true end
    local baked = Baked(self, itemID)
    return baked and baked[1]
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

-- Built-in quality first: the client's answer arrives late for uncached items
function CS:ItemQuality(itemID)
    local baked = Baked(self, itemID)
    return (baked and baked[2]) or C_Item.GetItemQualityByID(itemID)
end

function CS:KnownChanged()
    self.knownBy = nil
    self:VisibilityChanged()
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

-- True when the kept visibility answers still hold: ours and the shared proofs' versions are unchanged. Two numbers,
-- not a string, so the check makes no garbage on every call; the shared proofs are read again only once they moved
local function StillVisible(self, cache)
    local sv = self.sourceVersion
    local vis = self.visVersion or 0
    local shared = sharedProof and sharedProofFor == (sv and sv.shared or 0) and proofVersion or self:ProofVersion()
    if cache.vis == vis and cache.shared == shared then return true end
    cache.vis, cache.shared = vis, shared
    return false
end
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

function CS:IsShown(recipeID, who)
    local rec = self.recipes[recipeID]
    local settings = self.data.settings
    if not rec or settings.hidden[rec.p or "?"] then return false end
    if not (settings.unconfirmed or self:IsFavorite(recipeID) or self:IsProven(recipeID)) then return false end
    return (who or self:WhoKnows(recipeID)) == "me" or self.data.settings.opposite or self:IsObtainable(recipeID)
end

-- Favourites are ours, for any recipe and every character; tracking is the game's own objective tracker
function CS:IsFavorite(recipeID)
    return self.data.favorites[recipeID] == true
end

function CS:SetFavorite(recipeID, on)
    self.data.favorites[recipeID] = on or nil
    self:VisibilityChanged()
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

-- The Filter menu's Sources, as the learn data's letters; class spells come from class trainers
CS.SOURCE_FILTERS = { { "t", "Trainer" }, { "v", "Vendor" }, { "d", "Drop" }, { "q", "Quest" }, { "w", "World object" },
    { "c", "Crafted by another profession" }, { "a", "Learned with the profession" } }

-- Kept: built-in data only, and the Sources filter asks for every listed recipe on each redraw
local sourcesOf = {}
function CS:LearnSources(recipeID)
    local how = sourcesOf[recipeID]
    if how then return how end
    if self.BUILTIN_CLASS and self.BUILTIN_CLASS[recipeID] then
        how = "t"
    else
        local row = self:LearnRow(recipeID)
        -- a recipe learned with another (Goblin Mortar) files under Trainer, where that one is learned
        how = row and row[2]:gsub("l", "t") or ""
        if not how:find("t") and self.BUILTIN_TRAINERS and self.BUILTIN_TRAINERS[recipeID] then how = how .. "t" end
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

-- The browser's Filter menu: each ticked filter must hold for a recipe to be listed; sources and slots hold the
-- unticked entries
function CS:PassesFilters(recipeID)
    local filters, rec = self.data.settings.filters, self.recipes[recipeID]
    if not rec then return false end
    if filters.mine and not self:SkillOf(self.CharKey(), rec.p) then return false end
    if filters.skillUp and not self.SKILL_ATLAS[self:Difficulty(recipeID) or ""] then return false end
    if filters.unknown and self:WhoKnows(recipeID) == "me" then return false end
    if filters.materials and not self:HasMaterials(recipeID) then return false end
    local hidden = filters.sources
    if hidden and next(hidden) then
        -- a recipe without learn data stays: hiding it would hide it for a gap in the data
        local how, any = self:LearnSources(recipeID), false
        for i = 1, #how do
            if not hidden[how:sub(i, i)] then any = true end
        end
        if how ~= "" and not any then return false end
    end
    if filters.slots and filters.slots[self:RecipeSlot(recipeID)] then return false end
    return true
end

-- True when bags and bank hold every required reagent; optional reagents never block a craft. Reads this character's
-- counts as ItemCounts does, without its alts list: every listed recipe asks on each redraw
function CS:HasMaterials(recipeID)
    local rec = self.recipes[recipeID]
    if not rec or not rec.r then return false end
    local mine = self.data.items[self.CharKey()]
    for _, r in ipairs(rec.r) do
        if not r[3] and (mine and (mine.bags[r[1]] or 0) + (mine.bank[r[1]] or 0) or 0) < r[2] then return false end
    end
    return true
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

function Sorted(self, list)
    local out, rankOf = {}, {}
    local rank = { me = 0, alt = 1 }
    for i = 1, #list do
        local id = list[i]
        local who = self:WhoKnows(id)
        if self:Shown(id, who) then
            out[#out + 1] = id
            rankOf[id] = rank[who or ""] or 2
        end
    end
    if #out == 0 then return nil end
    local recipes = self.recipes
    table.sort(out, function(a, b)
        local ra, rb = rankOf[a], rankOf[b]
        if ra ~= rb then return ra < rb end
        local A, B = recipes[a], recipes[b]
        if A.p ~= B.p then return (A.p or "") < (B.p or "") end
        return (A.n or "") < (B.n or "")
    end)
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
        or self:GetDropRates(itemID) or self:GetGatherRates(itemID) or #(self:SeenQuests(itemID) or {}) > 0 then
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
local fishByName
function CS:FishSkill(zone)
    if not fishByName then
        fishByName = {}
        for uiMap, t in pairs(self.BUILTIN_FISH_SKILL or {}) do
            local info = C_Map.GetMapInfo(uiMap)
            if info and info.name then fishByName[info.name] = t end
        end
    end
    return fishByName[zone]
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
local function Kept(self, list, filtered, me)
    if not list then return nil end
    local kept, mine = {}, false
    for _, id in ipairs(list) do
        if not filtered or self:PassesFilters(id) then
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
    local filtered, me = self:AnyFilter(), self.CharKey()
    local ids = Matches(self, reagentMemo, text, self.usedIn, function(itemID, t) return ItemHas(self, itemID, t) end)
    for _, itemID in ipairs(ids) do
        local list, ours = Kept(self, self:GetUses(itemID), filtered, me)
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
    local filtered, me = self:AnyFilter(), self.CharKey()
    local ids = Matches(self, recipeItemMemo, text, self.recipeItems, function(itemID, t) return ItemHas(self, itemID, t) end)
    for _, itemID in ipairs(ids) do
        local taught, ours = Kept(self, self:GetTaught(itemID), filtered, me)
        if taught and not self:TrainerInstead(itemID) then
            hits[#hits + 1] = itemID
            names[itemID], profs[itemID], mine[itemID] = nameCache[itemID] or self:ItemName(itemID, true),
                self.recipes[taught[1]].p, ours
        end
    end
    SortHits(hits, names, mine)
    return hits, profs
end
