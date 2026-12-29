-- Craftseeker browser: the bestiary's list, creatures under the zones they live in, with its search and filters
local _, CS = ...
local Browser = CS:GetModule("Browser")
local private = Browser.private
local state, listedAll, IsCollapsed = private.state, private.listedAll, private.IsCollapsed
local GREY, GOLD, LIST_ROWS, BESTIARY = private.GREY, private.GOLD, private.LIST_ROWS, private.BESTIARY

-- Constants
local ICON = "Interface\\Icons\\INV_Misc_MonsterClaw_04"
local NORMAL = "Normal" -- the filter's word for a creature without a rank
local RANKS = { NORMAL, "Elite", "Rare", "Rare Elite", "Boss" }
local PROGRESS_EVERY = 0.25 -- seconds between redraws while the player waits on the list

-- A creature's level and rank, as item pages show them. Apart, as a filter asks 4,000: all players saw of each took
-- 100 ms, their levels alone 10
local function Level(npc)
    return CS.SeenLevel((CS:NpcLevel(npc)), CS:SeenNpcLevels(npc))
end
local function Rank(npc)
    return select(2, CS:NpcLevel(npc)) or CS:SeenNpc(npc).rank
end

-- Its row's text, read when a frame shows it: the zone in a list of all of them, else the level
function private.FillCreatureRow(data)
    local rank = Rank(data.npc)
    data.left = (CS:CreatureName(data.npc) or "?") .. (rank and (GOLD .. " " .. rank .. "|r") or "")
    if data.flat then
        local zones = CS:HomeZones(data.npc)
        data.right = (zones[1] or "") .. (#zones > 1 and " +" .. (#zones - 1) or "")
    else
        data.right = Level(data.npc)
    end
end

function private.CreatureTooltip(row)
    local level, rank = Level(row.npc), Rank(row.npc)
    local tip = { CS:CreatureName(row.npc) or "?" }
    if rank then tip[#tip + 1] = rank end
    if level then tip[#tip + 1] = "Level " .. level end
    private.ZoneTip(tip, CS:HomeZones(row.npc))
    row.tip = tip
    private.RowTooltip(row)
end

local waiting, watching = false, false -- the list shown says how far it is; a look at it is due

-- The list is ready, or further along
function private.BestiaryReady()
    if Browser:IsOpen() and state.tab == BESTIARY then private.Render(true, true) end
    CS.OnIndexProgress()
end

local function Watch()
    if watching then return end
    watching = true
    C_Timer.After(PROGRESS_EVERY, function()
        watching = false
        if waiting then private.BestiaryReady() end
    end)
end

-- Filters ------------------------------------------------------------------

local function Filters()
    local f = CS.data.settings.bstFilters or {}
    CS.data.settings.bstFilters = f
    return f
end

function private.AnyBestiaryFilter()
    local f = CS.data.settings.bstFilters
    return f ~= nil and (f.near or f.rank) ~= nil
end

-- Submenu: the Filter menu's own, a list of kinds all ticked at first
function private.BestiaryFilterMenu(root, Submenu)
    local near = root:CreateCheckbox("Near my level", function() return Filters().near == true end, function()
        Filters().near = not Filters().near or nil
        private.Render(true)
    end)
    near:SetTooltip(function(tip) GameTooltip_AddNormalLine(tip, private.NEAR_TIP) end)
    root:CreateDivider()
    local ranks = {}
    for i, rank in ipairs(RANKS) do ranks[i] = { rank, rank } end
    Submenu(root, "Rank", "rank", ranks, Filters)
end

-- The creatures of an index that pass, in the same shape. level: the player's, to list those near it; hidden: the
-- ranks unticked
local function Sift(index, level, hidden, Pause)
    local out = { list = {}, names = {}, byZone = {}, zones = {}, lookup = index.lookup }
    local passes = {}
    for i, npc in ipairs(index.list) do
        if (not level or private.NearLevel(Level(npc), level)) and not (hidden and hidden[Rank(npc) or NORMAL]) then
            passes[npc] = true
            out.list[#out.list + 1], out.names[#out.names + 1] = npc, index.names[i]
        end
        Pause(i / #index.list)
    end
    local function Passing(npcs)
        local kept = {}
        for _, npc in ipairs(npcs) do
            if passes[npc] then kept[#kept + 1] = npc end
        end
        return kept
    end
    for _, zone in ipairs(index.zones) do
        local npcs = Passing(index.byZone[zone])
        if #npcs > 0 then out.byZone[zone], out.zones[#out.zones + 1] = npcs, zone end
    end
    out.nowhere = Passing(index.nowhere)
    return out
end

-- What passes the filters, kept until they, the level or the index change. Reading 4,000 ranks for the first time takes
-- 50 ms and more, so it is done over a few frames: until then what was listed before, and the share done
local kept, sifting, before = nil, nil, nil
local function Filtered(index)
    local f = private.AnyBestiaryFilter() and CS.data.settings.bstFilters
    local level = f and f.near and UnitLevel("player") or nil
    local sig = f and tostring(level) or ""
    for _, rank in ipairs(RANKS) do sig = sig .. (f and f.rank and f.rank[rank] and "-" or "+") end
    if sifting and (sifting.sig ~= sig or sifting.index ~= index) then
        sifting.stop()
        sifting = nil
    end
    if not f then
        kept, before = nil, index
        return index
    end
    if not (kept and kept.sig == sig and kept.index == index) then
        if not sifting then
            local job, drawing = { sig = sig, index = index, share = 0 }, true
            sifting = job
            job.stop = CS:InFrames("Bestiary filters", function(pause)
                local new = Sift(index, level, f.rank, function(share)
                    job.share = share
                    pause()
                end)
                new.sig, new.index = sig, index
                kept, sifting = new, nil
                -- done in its first step, the drawing that asked goes on with it
                if not drawing then private.BestiaryReady() end
            end, true, true)
            drawing = false
        end
        if sifting then return before, sifting.share end
    end
    before = kept
    return kept
end

-- List ---------------------------------------------------------------------

-- The first rows, or all once asked for; the rest is only counted, as a search for one letter finds 3,000
local function AddRows(list, key, npcs, flat)
    local most = listedAll[key] and #npcs or math.min(#npcs, LIST_ROWS)
    for i = 1, most do list[#list + 1] = { unbuilt = true, npc = npcs[i], flat = flat } end
    if #npcs > most then list[#list + 1] = { held = #npcs - most } end
end

-- The creatures whose names hold the text, of those in pool or of all; a zone's stand in the whole list's order
local function Search(shown, text, pool)
    local found, at = {}, 1
    for i, npc in ipairs(shown.list) do
        if not pool or pool[at] == npc then
            at = at + 1
            if shown.names[i]:lower():find(text, 1, true) then found[#found + 1] = npc end
        end
    end
    return found
end

-- Another search lists other creatures, so it starts at the top
function private.NarrowBestiary(text)
    text = strtrim(text):lower()
    if text == state.bstSearch then return end
    state.bstSearch = text
    listedAll[""] = nil
    private.Render(true, true)
    state.scrollBox:ScrollToBegin(ScrollBoxConstants.NoScrollInterpolation)
end

-- Every zone folded, the one the player is in first and open
local function ZoneSections(list, shown)
    local here = CS.ZoneHereShown()
    here = here and shown.lookup[CS.ZoneKey(here)]
    if here and not shown.byZone[here] then here = nil end
    local function Section(key, title, npcs)
        list[#list + 1] = { header = true, key = key, text = title .. "  " .. GREY .. #npcs .. "|r" }
        if IsCollapsed(key) then return end
        AddRows(list, key, npcs)
        list[#list + 1] = { spacer = true }
    end
    if here then
        local at = #list + 1
        Section("creatures:here", here, shown.byZone[here])
        private.Title(list, at, "This zone")
    end
    local at = #list + 1
    for _, zone in ipairs(shown.zones) do
        if zone ~= here then Section("creatures:zone:" .. zone, zone, shown.byZone[zone]) end
    end
    if #shown.nowhere > 0 then Section("creatures:zone:?", "Unknown place", shown.nowhere) end
    if here and #list >= at then private.Title(list, at, "Other zones") end
end

-- The creatures that give something recipes use: by zone, those of one zone ("here" follows the player), or those a
-- search finds, each once
function private.BestiaryView(zone)
    if zone == "here" then zone = CS.ZoneHereShown() end
    if zone == "" then zone = nil end
    local index, share = CS:CreatureIndex(private.BestiaryReady)
    -- drawn hidden after login, nobody waits on it yet
    if not index and Browser:IsOpen() then CS.indexHurry = "bestiary" end
    -- one zone under several spellings is shown under the one the index keeps
    if zone and index then zone = index.lookup[CS.ZoneKey(zone)] or zone end
    local n = index and #(zone and index.byZone[zone] or not zone and index.list or {})
    private.SetHeading(ICON, "Bestiary", (n and ("%d creature%s "):format(n, n == 1 and "" or "s") or "Creatures ")
        .. (zone and "in " .. zone or "that give reagents or recipes"))
    local list = { { zoneMenu = true, zoneText = zone or "All zones" }, { spacer = true } }
    local shown = index
    if index then shown, share = Filtered(index) end
    waiting = shown == nil
    if waiting then
        list[3] = { left = GREY .. ("Listing creatures... %d%%|r"):format(share * 100) }
        Watch()
        return list
    end
    local search, pool = state.bstSearch, zone and (shown.byZone[zone] or {})
    if search ~= "" then
        AddRows(list, "", Search(shown, search, pool), not zone)
    elseif zone then
        AddRows(list, "", pool)
    else
        ZoneSections(list, shown)
    end
    if #list > 2 then return list end
    return list, private.AnyBestiaryFilter() and "No creature matches the filters."
        or search ~= "" and "No creature has that name."
        or zone and ("No creature in %s gives reagents or recipes."):format(zone) or "No creature is known yet."
end
