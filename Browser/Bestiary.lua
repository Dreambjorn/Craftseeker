-- Craftseeker browser: the bestiary's list, creatures under the zones they live in, with its search and filters, and a
-- creature's page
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
local GAP = 4 -- under the zones, where no header follows
local SORTS = { { nil, "By name" }, { "level", "By level" } }
local SORT_W = 92
local PICTURE = 120 -- the side of the 3D model
local TURN = 0.61 -- it stands turned this far to its left, in radians, as the game's character window turns yours
-- the angle a scene of ours sees from corner to corner, in radians, how much of that a model may fill, and the seconds until
-- none is expected there
local SCENE_VIEW, SCENE_FILL, SCENE_WAIT = 0.8, 0.95, 1
-- seconds between looks whether the model came, before the game is asked again anyway, and until none is expected
local MODEL_LOOK, MODEL_AGAIN, MODEL_WAIT = 0.1, 1, 5

-- Model files, turned as above, that the game's own view cuts off: their camera stands too near, or they bring none. Any
-- other keeps the game's view
local TOO_LARGE = [[
122877 122886 122895 122953 122957 122968 123001 123004 123014 123020 123101 123105 123124 123129 123137 123170 123171
123182 123205 123235 123284 123285 123324 123344 123371 123372 123441 123443 123459 123460 123465 123496 123498 123553
123554 123577 123636 123661 123664 123673 123698 123705 123715 123766 123799 123814 123816 123818 123821 123839 123949
123977 124077 124160 124166 124186 124203 124209 124210 124225 124234 124247 124248 124272 124297 124324 124329 124366
124367 124368 124369 124387 124393 124421 124424 124437 124440 124442 124463 124467 124468 124482 124506 124521 124533
124552 124565 124569 124571 124572 124576 124670 124691 124695 124697 124753 124802 124857 124865 124903 124904 124928
124956 124957 124987 125009 125017 125021 125254 125259 125358 125374 125378 125427 125432 125435 125452 125454 125497
125498 125499 125504 125519 125522 125581 125795 125859 125869 125891 125892 125913 125957 125965 125991 125992 125993
125994 126009 126012 126013 126018 126020 126024 126032 126033 126036 126041 126045 126072 126075 126077 126124 126133
126136 126150 126169 126194 126215 126245 126246 126247 126248 126249 126267 126320 126369 126565 197134 199096 199097
200374 201271 204112 219507 234884 251866 306229 314949 314950 328197 328198 328199 328200 328323 328324 328325 328326
329291 329292 329293 329294 338494 353152 357810 357812 368596 404121 523669 586057 612480 660332 838728 915392 965217
977055 977059 1062688 1102558 1135153 1252028 1266661 1302532 1342090 1410363 1418496 1513627 1570137 1570694 1611389
1630218 1712371 2029316 2205594 3308649 3939973 4035893 4225490 4236958 4423740 4687804 4892090 5154480 5305977 5486691
5789476 6218499 6225205 6427292 7581788 7581790 7581805 7581807 7581809 7581813 7581815 7704360 7704362 7749917 7749922
7749924 7780531 7780533 7780534 7780535
]]

-- A creature's level and rank, as item pages show them. Each read alone, as a filter asks 4,000: all that players saw of
-- them takes the game a second
local function Level(npc)
    return CS.SeenLevel((CS:NpcLevel(npc)), CS:SeenNpcLevels(npc))
end
local function Rank(npc)
    return select(2, CS:NpcLevel(npc)) or CS:SeenNpcRank(npc)
end

local function Name(npc)
    return CS:CreatureName(npc) or ("NPC " .. npc)
end

local function SortedByLevel()
    return CS.data.settings.bstSort == "level"
end

-- Its row's text, read when a frame shows it
function private.FillCreatureRow(data)
    local rank = Rank(data.npc)
    data.left = Name(data.npc) .. (rank and (GOLD .. " " .. rank .. "|r") or "")
    data.right = Level(data.npc)
end

function private.CreatureTooltip(row)
    -- the server's answer is then on its way before a click asks for the model
    if CS.data.settings.models then CS:GameHasNpc(row.npc) end
    local level, rank = Level(row.npc), Rank(row.npc)
    local tip = { Name(row.npc) }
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

-- The menu beside the zones
function private.BestiarySortMenu(root)
    for _, choice in ipairs(SORTS) do
        root:CreateRadio(choice[2], function() return CS.data.settings.bstSort == choice[1] end, function()
            CS.data.settings.bstSort = choice[1]
            private.Render(true)
        end)
    end
end

-- What the filters and the sort ask of each creature, read once for an index: every tick of a filter read 4,000 again,
-- 13 ms a frame. A level is its range's ends, lo false when nobody recorded one
local traits = setmetatable({}, { __mode = "k" }) -- [index] = { lo =, hi =, rank = }, each by creature
local function Traits(index)
    local t = traits[index]
    if not t then
        t = { lo = {}, hi = {}, rank = {} }
        traits[index] = t
    end
    return t
end

local function LevelOf(t, npc)
    local lo = t.lo[npc]
    if lo == nil then
        lo, t.hi[npc] = CS.LevelRange(Level(npc))
        lo = lo or false
        t.lo[npc] = lo
    end
    return lo, t.hi[npc]
end

local function RankOf(t, npc)
    local rank = t.rank[npc]
    if not rank then
        rank = Rank(npc) or NORMAL
        t.rank[npc] = rank
    end
    return rank
end

-- Both of every creature, read in spare frames once the list is up, so the first filter or sort picked lists at once:
-- levels not kept from the last session take the game a second
local ahead, stopAhead -- the index last read for, and what stops that
local function ReadAhead(index)
    if ahead == index then return end
    if stopAhead then stopAhead() end
    ahead = index
    stopAhead = CS:InFrames("Bestiary ahead", function(pause)
        local t = Traits(index)
        for _, npc in ipairs(index.list) do
            while UnitAffectingCombat("player") do coroutine.yield() end
            LevelOf(t, npc)
            RankOf(t, npc)
            pause()
        end
    end)
end

-- Where a level sorts, one not recorded after all others
local function LevelKey(lo, hi)
    return lo and lo * 1000 + hi or math.huge
end

-- Low levels first; those of one level stay by name
local function ByLevel(npcs, t)
    local at, keys, out = {}, {}, {}
    for _, npc in ipairs(npcs) do
        local key = LevelKey(LevelOf(t, npc))
        if not at[key] then
            at[key] = {}
            keys[#keys + 1] = key
        end
        table.insert(at[key], npc)
    end
    table.sort(keys)
    for _, key in ipairs(keys) do
        for _, npc in ipairs(at[key]) do out[#out + 1] = npc end
    end
    return out
end

-- The creatures of an index that pass, in the same shape and sorted as picked. level: the player's, to list those near
-- it; hidden: the ranks unticked
local function Sift(index, level, hidden, Pause)
    local t, byLevel = Traits(index), SortedByLevel()
    local out = { list = {}, names = {}, byZone = {}, zones = {}, lookup = index.lookup }
    local passes = {} -- [creature] = its name
    for i, npc in ipairs(index.list) do
        local passing = true
        if level or byLevel then
            local lo, hi = LevelOf(t, npc)
            passing = not level or private.NearRange(lo, hi, level)
        end
        if passing and not (hidden and hidden[RankOf(t, npc)]) then
            passes[npc] = index.names[i]
            out.list[#out.list + 1] = npc
        end
        Pause(i / #index.list)
    end
    local function Sorted(npcs)
        return byLevel and ByLevel(npcs, t) or npcs
    end
    local function Passing(npcs)
        local kept = {}
        for _, npc in ipairs(npcs) do
            if passes[npc] then kept[#kept + 1] = npc end
        end
        return Sorted(kept)
    end
    Pause(1)
    out.list = Sorted(out.list)
    for i, npc in ipairs(out.list) do out.names[i] = passes[npc] end
    for _, zone in ipairs(index.zones) do
        Pause(1)
        local npcs = Passing(index.byZone[zone])
        if #npcs > 0 then out.byZone[zone], out.zones[#out.zones + 1] = npcs, zone end
    end
    out.nowhere = Passing(index.nowhere)
    return out
end

-- What passes the filters, sorted, kept until they, the sort, the level or the index change. What ReadAhead has not read
-- yet takes a few frames: until then what was listed before, and the share done
local kept, sifting, before = nil, nil, nil
local function Filtered(index)
    local f = private.AnyBestiaryFilter() and CS.data.settings.bstFilters
    local level = f and f.near and UnitLevel("player") or nil
    local byLevel = SortedByLevel()
    local sig = (byLevel and "level " or "") .. (f and tostring(level) or "")
    for _, rank in ipairs(RANKS) do sig = sig .. (f and f.rank and f.rank[rank] and "-" or "+") end
    if sifting and (sifting.sig ~= sig or sifting.index ~= index) then
        sifting.stop()
        sifting = nil
    end
    if not (f or byLevel) then
        kept, before = nil, index
        return index
    end
    if not (kept and kept.sig == sig and kept.index == index) then
        if not sifting then
            local job, drawing = { sig = sig, index = index, share = 0 }, true
            sifting = job
            job.stop = CS:InFrames("Bestiary filters", function(pause)
                local new = Sift(index, level, f and f.rank, function(share)
                    job.share = share
                    pause()
                end)
                pause() -- drawn in a frame of its own when this one's work is used up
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

-- The first rows and the creature picked, or all once asked for; the rest is only counted, as a search for one letter
-- finds 3,000
local function AddRows(list, key, npcs)
    local held = 0
    for i, npc in ipairs(npcs) do
        if i <= LIST_ROWS or listedAll[key] or npc == state.creature then
            list[#list + 1] = { unbuilt = true, npc = npc, flush = key == "" or nil }
        else
            held = held + 1
        end
    end
    if held > 0 then list[#list + 1] = { held = held } end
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

-- Another search lists other creatures, so it starts at the top, with every zone open and its first rows
function private.NarrowBestiary(text)
    text = strtrim(text):lower()
    if text == state.bstSearch then return end
    state.bstSearch = text
    for _, kept in ipairs({ listedAll, private.collapsed }) do
        for key in pairs(kept) do
            if key == "" or key:find("^found:") then kept[key] = nil end
        end
    end
    private.Render(true, true)
    state.scrollBox:ScrollToBegin(ScrollBoxConstants.NoScrollInterpolation)
end

local function Holds(npcs, npc)
    for _, other in ipairs(npcs or {}) do
        if other == npc then return true end
    end
    return false
end

-- What is listed and the creature picked, which a filter may hide or no loot be known of: the page beside the list
-- always has its row there
local function WithPicked(shown)
    local npc = state.creature
    if not npc or Holds(shown.list, npc) then return shown end
    local name, zones = Name(npc), CS:HomeZones(npc)
    local out = { byZone = setmetatable({}, { __index = shown.byZone }), lookup = setmetatable({}, { __index = shown.lookup }),
        zones = CopyTable(shown.zones), nowhere = shown.nowhere }
    local function Key(other)
        return SortedByLevel() and LevelKey(CS.LevelRange(Level(other))) or 0
    end
    local mine = Key(npc)
    local function Before(other)
        local theirs = Key(other)
        if mine ~= theirs then return mine < theirs end
        return name < Name(other)
    end
    local function With(npcs)
        local new, placed = {}, false
        for _, other in ipairs(npcs) do
            if not placed and Before(other) then new[#new + 1], placed = npc, true end
            new[#new + 1] = other
        end
        if not placed then new[#new + 1] = npc end
        return new
    end
    for _, zone in ipairs(zones) do
        local key = CS.ZoneKey(zone)
        zone = shown.lookup[key] or zone
        if not out.byZone[zone] then out.lookup[key], out.zones[#out.zones + 1] = zone, zone end
        out.byZone[zone] = With(shown.byZone[zone] or {})
    end
    if #zones == 0 then out.nowhere = With(shown.nowhere) end
    table.sort(out.zones)
    return out
end

-- The section to open for a creature opened from elsewhere: the player's zone where it lives there, else its first
local function SectionOf(npc, here, shown)
    local first
    for _, zone in ipairs(CS:HomeZones(npc)) do
        zone = shown.lookup[CS.ZoneKey(zone)] or zone
        if Holds(shown.byZone[zone], npc) then
            if zone == here then return "creatures:here" end
            first = first or zone
        end
    end
    return "creatures:zone:" .. (first or "?")
end

-- Its row comes into view once the list has it
function private.SeekCreature()
    if waiting then return end
    local npc = state.seek
    state.seek = nil
    state.scrollBox:ScrollToElementDataByPredicate(function(node) return node:GetData().npc == npc end,
        ScrollBoxConstants.AlignCenter, 0, ScrollBoxConstants.NoScrollInterpolation)
end

-- Every zone folded, the one the player is in first and open. Of a search, the zones where found, [npc] = true, has one,
-- all open: their folds are kept apart from the whole list's
local function ZoneSections(list, shown, found)
    local here = CS.ZoneHereShown()
    here = here and shown.lookup[CS.ZoneKey(here)]
    if here and not shown.byZone[here] then here = nil end
    if state.seek then private.collapsed[SectionOf(state.seek, here, shown)] = false end
    local function Section(key, title, npcs)
        if found then
            local all = npcs
            npcs = {}
            for _, npc in ipairs(all) do
                if found[npc] then npcs[#npcs + 1] = npc end
            end
        end
        if #npcs == 0 then return false end
        key = (found and "found:" or "creatures:") .. key
        list[#list + 1] = { header = true, key = key, text = title .. "  " .. GREY .. #npcs .. "|r" }
        if IsCollapsed(key) then return true end
        AddRows(list, key, npcs)
        list[#list + 1] = { spacer = true }
        return true
    end
    local at = #list + 1
    local titled = here and Section("here", here, shown.byZone[here])
    if titled then private.Title(list, at, "This zone") end
    at = #list + 1
    for _, zone in ipairs(shown.zones) do
        if zone ~= here then Section("zone:" .. zone, zone, shown.byZone[zone]) end
    end
    Section("zone:?", "Unknown place", shown.nowhere)
    if titled and #list >= at then private.Title(list, at, "Other zones") end
end

-- The creatures that give something recipes use, or those of them a search finds: by zone, or of one ("here" follows the
-- player)
function private.BestiaryView(zone)
    -- a redraw or Back keeps the picked creature on the right; a new visit starts without one
    if not (state.renderKeep or state.restoring) then state.creature = nil end
    if state.seek ~= state.creature then state.seek = nil end
    if zone == "here" then zone = CS.ZoneHereShown() end
    if zone == "" then zone = nil end
    local index, share = CS:CreatureIndex(private.BestiaryReady)
    -- drawn hidden after login, nobody waits on it yet
    if not index and Browser:IsOpen() then CS.indexHurry = "bestiary" end
    if index and Browser:IsOpen() then ReadAhead(index) end
    -- one zone under several spellings is shown under the one the index keeps
    if zone and index then zone = index.lookup[CS.ZoneKey(zone)] or zone end
    local n = index and #(zone and index.byZone[zone] or not zone and index.list or {})
    private.SetHeading(ICON, "Bestiary", (n and ("%d creature%s "):format(n, n == 1 and "" or "s") or "Creatures ")
        .. (zone and "in " .. zone or "that give reagents or recipes"))
    -- headers follow in the list of all zones alone: the gap under the zones and the rows' indent set those apart
    local headed = index and not zone
    local list = { { zoneMenu = true, zoneText = zone or "All zones", groupText = SORTS[SortedByLevel() and 2 or 1][2],
        groupWidth = SORT_W }, { spacer = headed or GAP } }
    local shown = index
    if index then shown, share = Filtered(index) end
    waiting = shown == nil
    if waiting then
        list[3] = { left = GREY .. ("Listing creatures... %d%%|r"):format(share * 100), flush = true }
        Watch()
        return list
    end
    local search = state.bstSearch
    if search == "" then shown = WithPicked(shown) end
    if zone then
        local npcs = shown.byZone[zone] or {}
        AddRows(list, "", search == "" and npcs or Search(shown, search, npcs))
    else
        local found
        if search ~= "" then
            found = {}
            for _, npc in ipairs(Search(shown, search)) do found[npc] = true end
        end
        ZoneSections(list, shown, found)
    end
    if #list > 2 then return list end
    return list, private.AnyBestiaryFilter() and "No creature matches the filters."
        or search ~= "" and "No creature has that name."
        or zone and ("No creature in %s gives reagents or recipes."):format(zone) or "No creature is known yet."
end

-- 3D model -----------------------------------------------------------------

-- The game's own model of a creature, an option. The game draws one anew every frame, so there is one frame for all, and it
-- holds a model only while it is seen
local picture, looking, waitingFrom -- the frame; the timer that looks whether its model came; since when, until it does
local scene, sceneFrom -- shows a model of TOO_LARGE in the frame's place; since when it waits for one

local function HasModel()
    return (picture:GetModelFileID() or 0) ~= 0
end

local function StopLoading()
    if looking then looking:Cancel() end
    looking = nil
    if scene then
        scene:Hide()
        scene.actor:ClearModel()
    end
end

-- All of it, turned. A model that loads brings its own camera
local function Look()
    picture:SetPortraitZoom(0)
    picture:SetRotation(TURN, false)
end

-- The scene's camera as far off as the box around its model asks, once it has one
local FitScene = CS.Profile("Creature model", function()
    local actor = scene.actor
    local x, y, z, toX, toY, toZ
    if actor:IsLoaded() then x, y, z, toX, toY, toZ = actor:GetActiveBoundingBox() end
    if not toZ or toZ <= z then
        if GetTime() - sceneFrom < SCENE_WAIT then return end
        -- cut off is better than none
        scene:Hide()
        return picture:SetModelAlpha(1)
    end
    scene:SetScript("OnUpdate", nil)
    local deep, wide, tall = (toX - x) / 2, (toY - y) / 2, (toZ - z) / 2
    local cos, sin, far = math.cos(TURN), math.sin(TURN), 0
    -- what it sees up and to a side of its middle, a yard off
    local sees = math.tan(SCENE_VIEW / math.sqrt(2) / 2) * SCENE_FILL
    for _, w in ipairs({ wide, -wide }) do
        far = math.max(far, math.abs(deep * cos - w * sin) + math.max(math.abs(deep * sin + w * cos), tall) / sees)
    end
    scene:SetCameraPosition(far, 0, 0)
    actor:SetAlpha(1)
    picture:ClearModel()
    CS.Profiler:Note("3D models fitted", ("%d, %.1f yards off"):format(scene.file, far))
end)

local function Scene()
    if scene then return scene end
    scene = CreateFrame("ModelScene", nil, picture:GetParent())
    scene:Hide()
    scene:SetAllPoints(picture)
    scene:EnableMouse(false)
    scene:SetCameraFieldOfView(SCENE_VIEW)
    scene:SetCameraNearClip(0.1)
    scene:SetCameraFarClip(500)
    scene:SetCameraOrientationByYawPitchRoll(math.pi, 0, 0) -- at yaw 0 a model faces the camera's side
    -- a scene starts without light; from over the camera's shoulder
    scene:SetLightVisible(true)
    scene:SetLightType(Enum.ModelLightType.Directional)
    scene:SetLightDirection(-0.7, 0.4, -0.6)
    scene:SetLightAmbientColor(0.7, 0.7, 0.7)
    scene:SetLightDiffuseColor(0.8, 0.8, 0.8)
    scene.actor = scene:CreateActor()
    scene.actor:SetUseCenterForOrigin(true, true, true)
    scene.actor:SetYaw(TURN)
    return scene
end

-- A model the game's view cuts off moves to the scene, unseen until it fits there
local function FitTooLarge()
    local file, display = picture:GetModelFileID(), picture:GetDisplayInfo()
    if not TOO_LARGE:find("%f[%d]" .. file .. "%f[%D]") or (display or 0) == 0 then return end
    picture:SetModelAlpha(0)
    Scene().file, sceneFrom = file, GetTime()
    scene.actor:SetAlpha(0)
    scene:Show() -- a hidden one may not load
    scene.actor:SetModelByCreatureDisplayID(display)
    scene:SetScript("OnUpdate", FitScene)
end

local Came -- the model asked for is there

-- The game asks its server about a creature it never met and shows nothing once told, so it is asked again as soon as it
-- knows the creature. A model loads in the background and is left to: a second ask too soon could start it over
local LoadModel = CS.Profile("Creature model", function()
    StopLoading()
    local npc, start = picture.npc, GetTime()
    local known, asked = CS:GameHasNpc(npc), start
    local function Ask()
        asked = GetTime()
        picture:SetCreature(npc)
        Look()
    end
    picture.Missing:Hide()
    picture:ClearModel()
    picture:SetModelAlpha(1)
    looking = C_Timer.NewTicker(MODEL_LOOK, CS.Profile("Creature model", function()
        if HasModel() then return Came() end
        local now = GetTime()
        if now - start > MODEL_WAIT then
            StopLoading()
            picture.Missing:Show()
        elseif not known and CS:GameHasNpc(npc) then
            known = true
            Ask()
        elseif now - asked > MODEL_AGAIN then
            Ask()
        end
    end))
    waitingFrom = start
    Ask()
end)

function Came()
    if not waitingFrom then return end
    CS.Profiler:Note("3D models shown", ("after a wait of %.2f s"):format(GetTime() - waitingFrom))
    waitingFrom = nil
    StopLoading()
    picture.Missing:Hide()
    FitTooLarge()
end

local function Picture()
    if picture then return picture end
    picture = CreateFrame("PlayerModel", nil, state.detail.scroll:GetScrollChild())
    picture:Hide()
    picture:SetSize(PICTURE, PICTURE)
    picture.Missing = picture:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    picture.Missing:SetPoint("CENTER")
    picture.Missing:SetText("No model")
    picture:SetScript("OnModelLoaded", function()
        Look()
        if HasModel() then Came() end
    end)
    picture:SetScript("OnShow", LoadModel)
    picture:SetScript("OnHide", function()
        StopLoading()
        picture:ClearModel()
    end)
    state.detail.Picture = picture
    return picture
end

local function ShowModel(npc)
    local other = picture.npc ~= npc
    picture.npc, state.detail.pictured = npc, true
    if not picture:IsShown() then
        picture:Show()
    elseif other and picture:IsVisible() then
        LoadModel()
    end
end

-- Page ---------------------------------------------------------------------

-- Where it lives, a zone a row; a click pins the known spot there that is nearest the player
local function AddZones(npc, name)
    private.AddSection("Where it lives")
    local zones, rows = CS:HomeZones(npc), {}
    if #zones == 0 then return private.AddText(GREY .. "Nobody recorded its zone yet.|r") end
    local builtin, seen, questie = CS:GetPin(npc), CS:SeenNpc(npc).pin, CS:QuestiePin(npc)
    for i, zone in ipairs(zones) do
        local pin, at = CS.PinIn({ zone }, builtin, seen, questie)
        pin = at and pin or nil -- without a spot in the zone it answers with one elsewhere
        rows[i] = { cells = { private.ZoneCell({ zone }), pin and (GOLD .. "Map pin|r") or "" }, tip = { name, zone }, pin = pin,
            at = { npc = npc, zones = { zone } } }
    end
    private.AddTable(nil, rows, { nil, "RIGHT" }, "creatureZones")
end

-- A table of items it gives, as the item pages show their rates. Of e.kills corpses looted, or e.k times a profession
-- took from one; lo and hi: its levels, for the skill that takes. heading takes the count
local function AddItems(key, heading, icon, list, lo, hi)
    local function Name(e) return CS:ItemName(e.item) or CS:QuestieItemName(e.item) or ("Item " .. e.item) end
    for _, e in ipairs(list) do CS:LoadItem(e.item) end
    local columns = { { function(e) return Name(e):lower() end }, nil, nil,
        { function(e) return CS.RateFloor(e.chance / 100, e.k or e.kills) end, true },
        { function(e) return e.k or e.kills end, true }, default = 4 }
    private.ApplySort(list, key, columns)
    local rows = {}
    for i, e in ipairs(list) do
        local name, color, times = Name(e), private.QualityColor(e.item), e.k or e.kills
        local tip, how = { name }, ""
        if e.k and lo then
            how = private.HowCell(tip, e.p, lo, hi ~= lo and hi or nil, CS.CorpseSkill(lo))
        elseif e.k then
            how = private.HowCell(tip, e.p)
        end
        tip[#tip + 1] = ("%.2f%% over %d %s"):format(e.chance, times, e.k and "times gathered" or "corpses looted")
        tip[#tip + 1] = (e.own or 0) > 0 and ("%d of those are your own"):format(e.own) or "All counted by other players"
        tip[#tip + 1] = GOLD .. "Click to see where else it comes from|r"
        rows[i] = { cells = { ("|T%s:16:16|t "):format(C_Item.GetItemIconByID(e.item) or 134400) .. (color and (color.hex .. name .. "|r") or name),
            how, "", ("%s%.2f%%|r"):format(GOLD, e.chance), ("%s(%d)|r"):format(GREY, times) }, tip = tip, item = e.item, lookup = e.item }
    end
    private.AddHeading(heading:format(#list, #list == 1 and "" or "s"), icon)
    private.AddTable({ "Item", list[1].k and "How" or "", "", "Chance", "" }, rows, private.SOURCE_COLUMNS, key, "sources", nil, columns)
end

-- Those of a creature's items that lists show
local function Listed(items)
    local out = {}
    for _, e in ipairs(items or {}) do
        if CS:IsListedDrop(e.item) then out[#out + 1] = e end
    end
    return out
end

-- A creature's page: who it is, where it lives, and what it gives, each rate as the item's own page has it
function private.DrawCreature(npc)
    local name, level, rank = Name(npc), Level(npc), Rank(npc)
    local function Who()
        private.AddText(name, "GameFontHighlightMed2")
        private.AddText((rank and (GOLD .. rank .. "|r   ") or "") .. (level and ("Level " .. level) or (GREY .. "Level not recorded|r")))
    end
    if CS.data.settings.models then
        private.AddPicture(Picture(), PICTURE, Who)
        ShowModel(npc)
    else
        Who()
    end
    AddZones(npc, name)
    private.AddSection("What it gives")
    if private.SumsPending() then return end
    local own, looted = CS:CorpsesLooted(npc)
    local dropped, gathered = CS:CreatureDrops(npc), CS:CreatureGathers(npc)
    local drops, gathers = Listed(dropped), Listed(gathered)
    if own > 0 then private.AddText(GREY .. (own == 1 and "You looted it once" or ("You looted it %d times"):format(own)) .. "|r") end
    if #drops > 0 then AddItems("creatureDrops", "Drops %d item%s", "attack", drops) end
    if #gathers > 0 then
        local by = gathers[1].p
        for _, e in ipairs(gathers) do by = by == e.p and by or nil end
        AddItems("creatureGathers", (by or "Gathering") .. " gives %d item%s", "mine", gathers, CS.LevelRange(level))
    end
    if #drops + #gathers == 0 then
        private.AddText(GREY .. ((looted or dropped or gathered) and "Nothing the professions use was found on it yet."
            or "Nobody has looted it yet.") .. "|r")
    end
end

-- Right-click menus --------------------------------------------------------

-- Nothing is added where the game hides the mob, as in dungeons: Blizzard's layout then fails on any addon's entry. In
-- controller mode one can block the menu's buttons. contextData is Blizzard's own: writing to it could block Set Focus
local function AddMenuEntry(_, root, contextData)
    local unit = contextData.unit
    if not CS.data.settings.unitMenu or InputUtil.IsGamepadUIEnabled() or CS.IsSecret(contextData.name) then return end
    local npc = CS.NpcFromGUID(UnitGUID(unit))
    -- no vendors, quest givers or totems; a corpse can no longer be attacked
    if not npc or UnitPlayerControlled(unit) or not (UnitCanAttack("player", unit) or UnitIsDead(unit)) then return end
    root:CreateDivider()
    root:CreateButton("Open bestiary", function() Browser:OpenCreature(npc) end)
end
local ProfiledEntry = CS.Profile("Bestiary menu entry", AddMenuEntry)
for _, tag in ipairs({ "MENU_UNIT_TARGET", "MENU_UNIT_FOCUS", "MENU_UNIT_BOSS" }) do Menu.ModifyMenu(tag, ProfiledEntry) end

-- Named apart from the other tabs' lists and pages in the profiler
private.BestiaryView, private.DrawCreature = CS.Profile("Bestiary list", private.BestiaryView),
    CS.Profile("Bestiary page", private.DrawCreature)
