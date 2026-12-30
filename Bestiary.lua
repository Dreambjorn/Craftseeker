-- Craftseeker: the bestiary's index, which creatures give something recipes use and the zones they live in
local _, CS = ...
local private = CS.private

-- Constants
local STRAY = 0.05 -- a zone with less than this share of a creature's sightings is a stray: that takes over 20 of them
local REBUILD_AFTER = 300 -- seconds a finished index serves before new counts may rebuild it, as the compendium's
local QUIET_MS = 2 -- of a frame at most while nobody waits on it

-- Whether a creature's page lists an item: only one that has a recipe to show, or a clam, as elsewhere
function CS:IsListedDrop(itemID)
    return self.CLAM_ITEMS[itemID] or self:GetUses(itemID) ~= nil or self:GetTaught(itemID) ~= nil
end

-- A creature's name as item pages have it, or nil while the game hasn't sent it
function CS:CreatureName(npc)
    return self:NpcName(npc) or self:SeenNpcName(npc)
end

-- A creature's zones as lists spell them, without the strays: those it was hardly ever seen in and no game data names,
-- as a corpse looted across a border
function CS:HomeZones(npc)
    local zones = {}
    for _, zone in ipairs(self:CreatureZones(npc)) do zones[#zones + 1] = CS.ListedZone(zone) or nil end
    local seen = #zones > 1 and self.BUILTIN_SEEN_ZONES and self.BUILTIN_SEEN_ZONES[npc]
    if not seen then return zones end
    local times, sum = {}, 0
    for _, zone in ipairs(zones) do times[CS.ZoneKey(zone)] = 0 end
    for at, n in seen:gmatch("(%d+):(%d+)") do
        local zone = self.BUILTIN_SEEN_ZONE_NAMES[tonumber(at)]
        local key = CS.ZoneKey(CS.ZoneSpelling(CS.ZoneName(zone) or zone))
        if times[key] then times[key], sum = times[key] + n, sum + n end
    end
    local home, known = {}, nil
    for _, zone in ipairs(zones) do
        local key = CS.ZoneKey(zone)
        -- never seen there is no stray: such a zone comes from the game data or from newer copies
        local stray = times[key] > 0 and times[key] < sum * STRAY
        if stray and not known then
            known = {}
            for _, list in ipairs({ self:GetPlaces(npc), self:NpcZones(npc) or {} }) do
                for _, place in ipairs(list) do known[CS.ZoneKey(place)] = true end
            end
        end
        if not stray or known[key] then home[#home + 1] = zone end
    end
    return home
end

local index, building, builtAt, stale = nil, nil, 0, false

-- New counts may add creatures or zones; the next look after a while rebuilds
function CS:BestiaryStale()
    stale = true
end

local sliceUntil = 0
local function Pause()
    if debugprofilestop() > sliceUntil then coroutine.yield() end
end

-- Sorted by name, a first letter at a time: all 4,000 in one go took 5 ms
local function ByName(npcs, names)
    local byLetter, letters, out = {}, {}, {}
    for _, npc in ipairs(npcs) do
        local letter = names[npc]:sub(1, 1)
        if not byLetter[letter] then
            byLetter[letter] = {}
            letters[#letters + 1] = letter
        end
        table.insert(byLetter[letter], npc)
    end
    table.sort(letters)
    for _, letter in ipairs(letters) do
        Pause()
        table.sort(byLetter[letter], function(a, b)
            if names[a] ~= names[b] then return names[a] < names[b] end
            return a < b
        end)
        for _, npc in ipairs(byLetter[letter]) do out[#out + 1] = npc end
    end
    return out
end

-- The items creatures are listed for, sorted
local function ListedItems()
    local all, items = {}, {}
    for _, pool in ipairs({ CS.usedIn, CS.recipeItems, CS.CLAM_ITEMS }) do
        for itemID in pairs(pool) do all[itemID] = true end
    end
    for itemID in pairs(all) do
        if CS:IsListedDrop(itemID) then items[#items + 1] = itemID end
        Pause()
    end
    table.sort(items)
    return items
end

-- One build, in a coroutine: the new index, or nil when old serves on. old: the index before it, when only what is
-- shown changed since; most such changes, as a new favorite, list the same items
local function Build(job, old)
    local short = private.WaitForData()
    -- as in the compendium's index: or the first GetUses counts them all
    CS:TallyProofsAhead(Pause)
    local vis, shown = CS.visVersion or 0, CS:ShownVersion()
    local items = ListedItems()
    local listed = table.concat(items, ",")
    if old and old.items == listed then
        old.vis, old.shown = vis, shown
        return nil
    end
    -- half of the work is finding the creatures, half reading their zones
    local found, npcs = CS:CreaturesGiving(items, function(at)
        job.share = at / #items / 2
        Pause()
    end), {}
    for npc in pairs(found) do npcs[#npcs + 1] = npc end
    local new = { names = {}, byZone = {}, zones = {}, lookup = {}, nowhere = {}, unnamed = {},
        items = listed, vis = vis, shown = shown, short = short }
    local named, names, zonesOf = {}, {}, {}
    for i, npc in ipairs(npcs) do
        local name = CS:CreatureName(npc)
        if name then
            named[#named + 1], names[npc], zonesOf[npc] = npc, name, CS:HomeZones(npc)
        else
            table.insert(new.unnamed, npc)
        end
        job.share = 0.5 + i / #npcs / 2
        Pause()
    end
    new.list = ByName(named, names)
    for i, npc in ipairs(new.list) do
        new.names[i] = names[npc]
        for _, zone in ipairs(zonesOf[npc]) do
            if not new.byZone[zone] then
                new.byZone[zone], new.lookup[CS.ZoneKey(zone)] = {}, zone
                table.insert(new.zones, zone)
            end
            table.insert(new.byZone[zone], npc)
        end
        if #zonesOf[npc] == 0 then table.insert(new.nowhere, npc) end
    end
    table.sort(new.zones)
    return new
end

-- Why a look finds the index out of date, or nil. "data": it was built without some copies that are read now, the game
-- sent a name it lacked, or new counts came a while ago; "shown": what is shown changed
local function Outdated()
    if index.short and CS:GetModule("Share").LeanRead() then return "data" end
    for _, npc in ipairs(index.unnamed) do
        if CS:CreatureName(npc) then return "data" end
    end
    if stale and GetTime() - builtAt > REBUILD_AFTER then return "data" end
    if index.vis ~= (CS.visVersion or 0) or index.shown ~= CS:ShownVersion() then return "shown" end
end

-- The index: { list = { creature ids by name }, names = { theirs, in that order }, byZone = { [zone] = { creature ids
-- by name } }, zones = { sorted }, lookup = { [ZoneKey(zone)] = zone }, nowhere = { those of no known zone }, unnamed =
-- { those left out until the game names them } }, and the share done (0 to 1) while one is built a little each frame.
-- Until the new one is ready the old one serves, nil the first time; done() runs once there is a new one. The player
-- waits on it while CS.indexHurry is "bestiary"
function CS:CreatureIndex(done)
    if building then
        building.done = done or building.done
        return index, building.share
    end
    local why = index and Outdated()
    if index and not why then return index end
    -- counts that arrive from here on may miss the new index and ask for another
    if why ~= "shown" then stale = false end
    local job = { share = 0, done = done }
    building = job
    local work = coroutine.create(Build)
    local ticker
    ticker = C_Timer.NewTicker(0, CS.Profile("Bestiary index", function()
        local hurry = CS.indexHurry == "bestiary"
        if not hurry and UnitAffectingCombat("player") then return end
        local untilMs = CS:FrameShare("bestiary", hurry)
        if not untilMs then return end
        sliceUntil = hurry and untilMs or math.min(untilMs, debugprofilestop() + QUIET_MS)
        local ok, new = coroutine.resume(work, job, why == "shown" and index or nil)
        if ok and coroutine.status(work) ~= "dead" then return end
        ticker:Cancel()
        building = nil
        if not ok then
            geterrorhandler()(new)
        elseif new then
            index, builtAt = new, GetTime()
            CS.readyAt.bestiary = CS.readyAt.bestiary or GetTimePreciseSec()
            if job.done then job.done() end
        end
    end))
    return index, 0
end

-- For the reports: the bestiary's filters that are on, and what is listed
function CS:BestiaryFilters()
    local f, on = self.data.settings.bstFilters or {}, {}
    if f.near then on[1] = "near my level" end
    for rank in pairs(f.rank or {}) do on[#on + 1] = "no " .. rank end
    table.sort(on)
    return on
end

function CS:BestiaryLine()
    local on = self:BestiaryFilters()
    return (index and ("%d creatures in %d zones, %d without a name yet"):format(#index.list, #index.zones, #index.unnamed)
        or "not listed yet") .. "; sorted by " .. (self.data.settings.bstSort or "name") .. "; filters: "
        .. (#on > 0 and table.concat(on, ", ") or "none")
end
