-- Craftseeker: recipe index and lookups
local _, CS = ...

CS.recipes = {} -- [recipeID] = decoded record: built-in data, overlaid by what profession windows reported
CS.usedIn = {}  -- [reagentItemID] = { recipeID, ... }
CS.madeBy = {}  -- [outputItemID] = { recipeID, ... }

-- What the Recipes files use of each other's; each binds a name at load, so only one an earlier file set
local private = {}
CS.private = private
local AceEvent = LibStub("AceEvent-3.0")
local lowerNames = {} -- [itemID] or [-recipeID] = lower-case name, for search; a number key makes no string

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
-- the visibility and use lists kept below start over. why names it in /cs profiler
function CS:VisibilityChanged(why)
    self.Profiler:Note("Visibility answers cleared", why or "settings")
    self.visVersion = (self.visVersion or 0) + 1
    self:RefillVisibilitySoon()
end

-- quiet: RebuildIndex clears the answers once for all of them, as 2,500 notes swamped /cs profiler
function CS:IndexRecipe(recipeID, rec, quiet)
    if not quiet then self:VisibilityChanged("a new recipe") end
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
    self:VisibilityChanged("the recipe index")
    for recipeID, rec in pairs(self.recipes) do
        self:IndexRecipe(recipeID, rec, true)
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
    self:VisibilityChanged("a recipe proved")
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
-- proofVersion moves only when that list does: few arrivals prove anything new, and visibility is costly to redo.
-- shownVersion moves only when that changes whether a recipe is listed: a proof is asked again for its own recipe
-- alone (CS:ProofsChanged), as answering all 2,500 afresh took 46 ms of a redraw after login
local sharedProof, sharedProofFor, proofVersion, shownVersion = nil, nil, 0, 0
local recipeCount, countVis, countShared -- CS:CountRecipes below

local function SameSet(a, b)
    if a == b then return true end
    if not a or not b then return false end
    for k in pairs(a) do if not b[k] then return false end end
    for k in pairs(b) do if not a[k] then return false end end
    return true
end

-- Each copy's proofs are tallied once and taken out when it goes: rebuilding them all for every arrival took 20-55 ms
-- and 4 MB, as compact copies are read again into new tables. heldProof[install] = { who, proven, pass }
local heldProof, tally, whoCount, before, pass = {}, {}, {}, {}, 0
local aheadFor, aheadStop -- the copies' version a whole walk ahead counted; the walk under way
local function Mark(id)
    if before[id] == nil then before[id] = sharedProof[id] or false end
end
local function Tally(who, proven, step)
    for id in pairs(proven or {}) do
        local t = tally[id]
        if not t then
            t = {}
            tally[id] = t
        end
        local n = (t[who] or 0) + step
        if (n > 0) ~= ((t[who] or 0) > 0) then
            Mark(id)
            whoCount[id] = (whoCount[id] or 0) + step
        end
        t[who] = n > 0 and n or nil
    end
end

-- A copy's proofs counted, or counted again when they changed; its held entry
local function HoldCopy(install, peer)
    local who, proven, h = peer.from or install, peer.proven, heldProof[install]
    if h and h[1] == who and SameSet(h[2], proven) then
        h[2] = proven
        return h
    end
    if h then Tally(h[1], h[2], -1) end
    h = { who, proven, pass }
    heldProof[install] = h
    Tally(who, proven, 1)
    return h
end

local function ReadSharedProof(self)
    local version = self.sourceVersion and self.sourceVersion.shared or 0
    if sharedProofFor == version and sharedProof then return end
    local first = not sharedProof
    sharedProofFor, sharedProof, pass = version, sharedProof or {}, pass + 1
    for install, peer in pairs(self:Copies()) do HoldCopy(install, peer)[3] = pass end
    for install, h in pairs(heldProof) do
        if h[3] ~= pass then
            Tally(h[1], h[2], -1)
            heldProof[install] = nil
        end
    end
    local changed = {}
    for id, was in pairs(before) do
        local now = (whoCount[id] or 0) >= 2
        if now ~= was then changed[id] = true end
        sharedProof[id] = now or nil
        if not now and (whoCount[id] or 0) == 0 then tally[id], whoCount[id] = nil, nil end
    end
    wipe(before)
    if not first and not next(changed) then return end
    -- the proven count moves by the changed recipes nothing else proves; counted afresh it took 4 ms of a redraw
    if recipeCount and countShared == proofVersion and countVis == (self.visVersion or 0) then
        for id in pairs(changed) do
            if self.recipes[id] and self:NeedsProof(id) and not self.data.proven[id] and self:WhoKnows(id) == nil then
                recipeCount = recipeCount + (sharedProof[id] and 1 or -1)
            end
        end
        countShared = proofVersion + 1
    end
    proofVersion = proofVersion + 1
    if first or self:ProofsChanged(changed, shownVersion) then
        shownVersion = shownVersion + 1
        self.Profiler:Note("Visibility answers cleared", "shared proofs")
    end
end

-- Counts the copies' proofs a copy at a time, so the next read finds them counted: the compact copies read after login
-- brought 66,000 at once, 26 ms of one frame. What is listed changes only at that read
function CS:TallyProofsAhead(pause)
    local version = self.sourceVersion and self.sourceVersion.shared or 0
    -- done once the read came first or the copies changed meanwhile: what is left is that read's
    local function Done()
        return sharedProofFor == version or (self.sourceVersion and self.sourceVersion.shared or 0) ~= version
    end
    if not sharedProof or aheadFor == version or Done() then return end
    local copies, list = self:Copies(), {}
    for install in pairs(copies) do list[#list + 1] = install end
    for _, install in ipairs(list) do
        local peer = copies[install]
        if peer then HoldCopy(install, peer) end
        pause()
        if Done() then return end
    end
    -- and takes out the copies gone: a reset drops them all at once
    wipe(list)
    for install in pairs(heldProof) do
        if copies[install] == nil then list[#list + 1] = install end
    end
    for _, install in ipairs(list) do
        local h = heldProof[install]
        if h and copies[install] == nil then
            Tally(h[1], h[2], -1)
            heldProof[install] = nil
        end
        pause()
        if Done() then return end
    end
    aheadFor = version
end

-- Started as the copies change, not with the Visibility pass 3 s later: a click meanwhile read them all, 27 ms
function CS:TallyProofsAheadSoon()
    if aheadStop then aheadStop() end
    aheadStop = self:InFrames("Proofs ahead", function(pause)
        while UnitAffectingCombat("player") do coroutine.yield() end
        self:TallyProofsAhead(pause)
        aheadStop = nil
    end)
end

function CS:SharedProof(recipeID)
    ReadSharedProof(self)
    return sharedProof[recipeID] == true
end

function CS:ProofVersion()
    ReadSharedProof(self)
    return proofVersion
end

-- What is listed changes with this and visVersion; CS:ProofVersion for what reads the proofs themselves
function CS:ShownVersion()
    ReadSharedProof(self)
    return shownVersion
end

-- True when the kept visibility answers still hold: ours and the shared proofs' versions are unchanged. Two numbers,
-- not a string, so the check makes no garbage on every call; the shared proofs are read again only once they moved
local function StillVisible(self, cache)
    local sv = self.sourceVersion
    local vis = self.visVersion or 0
    local shared = sharedProof and sharedProofFor == (sv and sv.shared or 0) and shownVersion or self:ShownVersion()
    if cache.vis == vis and cache.shared == shared then return true end
    cache.vis, cache.shared = vis, shared
    return false
end

-- Kept until a recipe, proof or known list changes: the start page redraws on every bag change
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

-- Whether a quest is known to teach a recipe, or to give its recipe item, to either faction
function CS:IsQuestTaught(recipeID)
    local row = self:LearnRow(recipeID)
    return self.BUILTIN_QUESTS ~= nil and self.BUILTIN_QUESTS[recipeID] ~= nil or row ~= nil and row[2]:find("q") ~= nil
end

-- Whether a recipe has an item players get, which then taught it whatever a record without an NPC says: the item's use
-- goes unseen at times, and the place or the last mailbox hovered was taken for what taught it. One whose only source
-- is an object ("w") may be learned from it
function CS:IsItemTaught(recipeID)
    local row = self:LearnRow(recipeID)
    return row ~= nil and row[4] > 0 and row[2]:find("[vdfc]") ~= nil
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
--   dtTotals[npc] = { opened, items = { [itemID] = drops } }   Drop Tables users
--   sharedFrom, fdFrom, dtFrom, ownFrom [itemID] = { [npc] = true }
--   dtGrowth[npc]: the same, only what each install gained since the build behind BUILTIN_DT; filled as asked

-- for the later Recipes files
private.AceEvent, private.lowerNames, private.StillVisible = AceEvent, lowerNames, StillVisible
