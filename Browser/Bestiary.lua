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

-- Model files drawn small there or by the scene, and a few far to a side: how large to draw each instead, in percent, and
-- how far to the right and up it goes to stand in the middle, a long tail counted half
local TOO_SMALL = [[
117170 187 -42 13, 118798 124 0 3, 119063 116 -3 4, 119159 119 0 5, 121608 119 -2 4, 122738 129 6 9,
122886 116 0 3, 122893 167 0 -8, 122895 118 -1 3, 122977 121 -3 1, 123004 123 -7 0, 123020 142 4 -1,
123051 144 1 -3, 123101 142 2 5, 123105 152 0 0, 123129 121 -6 1, 123137 131 -2 -1, 123162 126 -24 18,
123194 131 -10 -12, 123200 173 4 -7, 123205 133 -3 -2, 123225 175 -5 -22, 123235 126 -3 2, 123249 116 6 3,
123284 144 -1 -1, 123288 133 -3 -5, 123291 152 14 6, 123324 146 5 -2, 123343 165 -2 3, 123344 118 0 -1,
123345 117 11 5, 123348 137 -3 11, 123362 170 -1 2, 123371 125 17 0, 123372 123 3 -2, 123375 143 2 -2,
123388 121 -14 2, 123418 119 -15 2, 123443 116 13 3, 123459 155 2 1, 123460 152 1 1, 123461 147 -15 31,
123465 137 -4 -1, 123496 152 0 1, 123498 152 0 1, 123553 135 6 1, 123554 133 6 1, 123577 135 -1 1,
123610 123 -2 -13, 123636 128 8 0, 123661 131 8 0, 123673 123 4 -6, 123682 128 -39 -1, 123688 128 -48 -1,
123705 121 2 2, 123715 135 5 -1, 123722 148 2 0, 123766 135 2 1, 123808 143 1 5, 123816 118 -1 -1,
123818 116 -1 -1, 123821 131 -1 4, 123839 131 -9 1, 123934 147 4 -11, 123939 144 -6 -16, 123961 120 4 14,
123977 118 -1 -2, 124004 125 -3 -2, 124008 195 6 -3, 124038 135 -12 0, 124052 134 -10 2, 124077 155 1 1,
124110 117 -8 5, 124131 135 6 -43, 124160 115 -5 0, 124166 127 2 3, 124186 118 2 2, 124204 122 -5 -6,
124207 155 1 1, 124208 152 -22 28, 124209 115 1 1, 124210 116 -6 8, 124225 120 -7 3, 124234 137 -13 3,
124235 121 6 -1, 124272 139 -19 0, 124297 135 1 2, 124298 138 -4 -10, 124317 250 -76 52, 124324 133 0 -2,
124329 116 -2 -3, 124366 137 3 -20, 124367 167 4 -34, 124368 163 4 -33, 124369 139 1 -20, 124377 144 2 -10,
124378 168 0 -21, 124379 168 0 -21, 124380 144 2 -10, 124387 127 1 1, 124393 159 -7 -3, 124421 133 -5 1,
124427 118 -3 -2, 124494 129 6 -20, 124515 170 12 -4, 124576 139 7 -16, 124581 121 -18 3, 124622 135 -11 5,
124691 152 -8 1, 124695 139 -3 4, 124697 142 -3 2, 124739 236 -4 2, 124753 123 -3 0, 124765 131 -6 1,
124777 121 -8 -4, 124790 170 2 -9, 124802 127 17 1, 124850 149 8 -9, 124872 131 1 2, 124880 117 -2 2,
124903 129 -3 3, 124904 129 -3 3, 124928 133 7 0, 124952 127 3 -1, 125023 132 -7 -7, 125140 100 -31 0,
125217 121 -10 10, 125227 119 -3 -6, 125257 131 4 -2, 125358 149 2 2, 125377 121 2 6, 125378 133 -5 -2,
125389 121 -1 2, 125395 162 -5 -32, 125420 159 -5 -1, 125427 131 -3 1, 125432 127 0 1, 125434 129 -6 -8,
125435 127 -4 1, 125444 152 -5 1, 125512 198 -5 -6, 125531 125 -10 2, 125546 138 -10 -3, 125559 161 0 1,
125578 123 -18 5, 125583 175 -4 8, 125603 127 1 -11, 125614 118 -7 -1, 125620 116 -4 -3, 125649 179 -18 -2,
125680 183 -18 -1, 125687 130 -7 3, 125715 148 -5 9, 125782 118 -15 3, 125796 137 -5 0, 125837 129 -6 5,
125851 100 -14 0, 125859 161 3 1, 125865 149 2 -5, 125891 125 -12 1, 125892 139 -4 4, 125902 131 -4 -6,
125912 123 2 1, 125931 100 5 -14, 125932 116 3 -6, 125956 202 -11 -19, 125957 120 -2 28, 125958 185 -1 16,
125965 139 -2 12, 125967 125 9 27, 125969 155 -6 6, 125988 168 -9 -7, 125989 160 -13 2, 125990 250 -1 83,
125991 142 -1 0, 125992 139 -1 -1, 125993 139 -1 -1, 125994 142 -1 0, 126011 250 -11 -42, 126012 192 -3 43,
126032 114 -4 12, 126045 121 4 1, 126061 250 -14 22, 126065 116 -5 1, 126075 126 3 3, 126077 135 2 0,
126081 118 3 -2, 126117 133 -2 1, 126124 121 7 3, 126131 100 0 -17, 126133 142 3 -16, 126150 127 -3 5,
126158 139 9 -12, 126169 148 0 3, 126171 135 -27 5, 126195 125 -7 1, 126277 155 7 7, 126281 144 -4 5,
126289 195 2 -22, 126304 122 -7 -3, 126306 122 -6 -3, 126369 120 -1 1, 126407 124 -8 -3, 126426 129 7 -6,
126444 181 5 -1, 126511 116 9 0, 126512 100 -14 0, 126530 196 -6 -16, 126547 126 -2 1, 126561 155 -4 3,
126565 250 2 1, 126571 100 25 0, 201124 160 -3 -1, 232863 117 2 7, 234639 138 5 7, 306229 137 5 0,
307529 123 -35 -3, 307530 125 -42 -2, 314949 123 -1 1, 330503 133 5 -2, 357810 133 7 2, 357812 133 7 5,
368580 116 -12 0, 368596 152 19 3, 378543 163 4 -3, 382368 202 -9 30, 404121 155 2 1, 405301 143 1 -6,
410346 143 2 -6, 424056 147 3 -6, 426122 156 6 -2, 426123 150 6 -4, 429123 148 -1 -5, 464001 122 -7 -3,
464148 128 4 0, 523669 133 -5 -2, 524328 100 -22 -10, 534430 250 0 6, 534432 250 2 -2, 535052 119 4 7,
538435 134 -6 2, 579264 119 13 -11, 660332 129 -8 -1, 772750 221 -1 -3, 838728 125 17 0, 852887 148 -10 -8,
880043 100 -11 19, 900914 118 6 4, 915392 187 -14 1, 926354 124 -12 -4, 940356 118 -5 4, 943218 250 -1 -56,
948417 172 -22 -2, 970920 142 -10 -6, 977051 144 5 -9, 997378 121 0 4, 1043712 191 -20 2, 1048975 142 -8 -3,
1062239 137 0 -14, 1085582 147 4 -11, 1098889 127 -12 -2, 1120974 118 2 -7, 1133999 135 -5 0, 1134000 143 -5 3,
1135153 133 4 4, 1266661 155 -3 3, 1273658 183 -11 0, 1302532 155 -4 0, 1315646 143 19 27, 1380189 100 -38 0,
1385709 191 -21 2, 1385710 191 -21 2, 1385711 191 -21 2, 1401005 168 9 7, 1418496 131 -2 0, 1504055 124 -22 17,
1513627 127 -3 2, 1537045 207 -11 -14, 1570694 152 -7 -5, 1579537 123 4 0, 1593262 153 0 -8, 1611389 130 -4 1,
1670968 120 -11 9, 1709753 100 19 0, 1712371 145 0 -1, 1721534 162 7 -14, 1733375 215 11 -52,
1733378 215 11 -52, 1793470 120 -1 4, 1890759 121 -12 11, 1890761 130 -12 12, 1890763 116 3 5,
2029316 128 -14 0, 2061672 162 -10 -14, 2127028 126 -21 18, 2323979 128 -6 -1, 2404848 138 -1 -15,
2530432 122 4 0, 2622502 116 1 4, 4035893 142 6 -1, 4214990 152 -10 8, 4225490 133 1 -1, 4252337 100 -9 16,
4252339 133 -24 16, 4268207 175 -15 2, 4278602 172 -19 29, 4281540 168 -15 5, 4292136 117 14 0,
4382565 117 15 0, 4423740 142 -1 2, 4687804 142 -7 5, 4892090 152 -4 2, 5486691 152 6 31, 5548259 121 -3 7,
5548261 116 -3 10, 5789476 137 1 7, 6120989 100 -23 -7, 6218499 125 0 0, 6427292 136 9 4, 6597704 160 -4 -11,
7455216 119 0 5, 7506756 221 11 -51, 7579665 183 -1 -4, 7581774 122 -18 10, 7581779 122 -1 1,
7581781 162 -10 -3, 7581783 140 -1 -5, 7581785 149 12 1, 7581790 142 -7 1, 7581791 100 -19 0, 7581792 167 0 -28,
7581805 250 48 -14, 7581807 148 -2 2, 7581809 129 -4 2, 7581811 159 -15 -5, 7581815 155 -4 0, 7704339 250 -3 54,
7704354 133 -10 3, 7704360 149 1 1, 7704362 155 -3 3, 7749917 155 -9 -1, 7749919 159 -19 -2, 7749920 159 -19 -2,
7749921 159 -19 -5, 7749922 131 -7 1, 7749924 135 -8 1, 7780798 124 -2 -18, 7811194 133 -10 3, 7958137 170 -8 -6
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

local waiting, watching = false, false -- the list is still being made; a look at it is due

-- The list is ready, or further along
function private.BestiaryReady()
    if Browser:IsOpen() and state.tab == BESTIARY then private.Render(true, true) else private.ReadBestiary() end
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

-- level: the player's, to list those near it; hidden: the ranks unticked
local function Passes(t, npc, level, hidden)
    if level then
        local lo, hi = LevelOf(t, npc)
        if not private.NearRange(lo, hi, level) then return false end
    end
    return not (hidden and hidden[RankOf(t, npc)])
end

-- The creatures of an index that pass, in the same shape and sorted as picked
local function Sift(index, level, hidden, Pause)
    local t, byLevel = Traits(index), SortedByLevel()
    local out = { list = {}, names = {}, byZone = {}, zones = {}, lookup = index.lookup }
    local passes = {} -- [creature] = its name
    for i, npc in ipairs(index.list) do
        if byLevel then LevelOf(t, npc) end -- read for the sort in here, where it may pause
        if Passes(t, npc, level, hidden) then
            passes[npc] = index.names[i]
            out.list[#out.list + 1] = npc
        end
        Pause()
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
    Pause()
    out.list = Sorted(out.list)
    for i, npc in ipairs(out.list) do out.names[i] = passes[npc] end
    for _, zone in ipairs(index.zones) do
        Pause()
        local npcs = Passing(index.byZone[zone])
        if #npcs > 0 then out.byZone[zone], out.zones[#out.zones + 1] = npcs, zone end
    end
    out.nowhere = Passing(index.nowhere)
    return out
end

-- What the filters ask for now, as Passes takes it
local function Wanted()
    local f = CS.data.settings.bstFilters
    return f and f.near and UnitLevel("player") or nil, f and f.rank
end

local function FilterKey()
    local f = CS.data.settings.bstFilters
    local key = f and f.near and "near " or ""
    for _, rank in ipairs(RANKS) do key = key .. (f and f.rank and f.rank[rank] and "-" or "+") end
    return key
end

-- What passes the filters, sorted, kept until they, the sort, the level or the index change. What ReadAhead has not read
-- yet takes a few frames: until then what was listed before
local kept, sifting, before = nil, nil, nil
local function Filtered(index)
    local level, hidden = Wanted()
    local byLevel = SortedByLevel()
    local sig = (byLevel and "level " or "") .. tostring(level) .. FilterKey()
    -- nobody waits on it with the tab closed, or while the same is listed from the index before
    local quiet = not (Browser:IsOpen() and state.tab == BESTIARY) or before ~= nil and before.sig == sig
    if sifting and (sifting.sig ~= sig or sifting.index ~= index or sifting.quiet and not quiet) then
        sifting.stop()
        sifting = nil
    end
    if not (byLevel or private.AnyBestiaryFilter()) then
        kept, before = nil, index
        return index
    end
    if not (kept and kept.sig == sig and kept.index == index) then
        if not sifting then
            local job, drawing = { sig = sig, index = index, quiet = quiet }, true
            sifting = job
            job.stop = CS:InFrames("Bestiary filters", function(pause)
                local new = Sift(index, level, hidden, function()
                    while quiet and UnitAffectingCombat("player") do coroutine.yield() end
                    pause()
                end)
                pause() -- drawn in a frame of its own when this one's work is used up
                new.sig, new.index = sig, index
                kept, sifting = new, nil
                -- done in its first step, the drawing that asked goes on with it
                if not drawing then private.BestiaryReady() end
            end, not quiet, not quiet)
            drawing = false
        end
        if sifting then return before end
    end
    before = kept
    return kept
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
        Filtered(index) -- sorted too, so that opening the tab only draws
    end)
end

-- The same before its tab is opened, as after login, if the sort or a filter kept from last time asks for them: the first
-- opening read them in seven frames of 12 ms
function private.ReadBestiary()
    local index = (SortedByLevel() or private.AnyBestiaryFilter()) and CS:CreatureIndex(private.BestiaryReady)
    if index then ReadAhead(index) end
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

-- Creatures opened from elsewhere since a filter was last clicked, [npc] = true: they have a row though a filter hides them
local opened, openedUnder = {}, nil
local function Opened()
    local key = FilterKey()
    if openedUnder ~= key then opened, openedUnder = {}, key end
    return opened
end

function private.KeepRow(npc)
    Opened()[npc] = true
end

-- What is listed and the creature picked, which no loot may be known of. One the filters hide loses its row as any other,
-- its page stays, as in the compendium and the game's own mount list
local function WithPicked(shown, index, stays)
    local npc = state.creature
    if not npc or Holds(shown.list, npc) then return shown end
    if not (stays[npc] or Passes(Traits(index), npc, Wanted())) then return shown end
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
    local index = CS:CreatureIndex(private.BestiaryReady)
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
    local shown = index and Filtered(index)
    waiting = shown == nil
    if waiting then
        list[3] = { left = GREY .. "Finding creatures...|r", flush = true }
        Watch()
        return list
    end
    local search, stays = state.bstSearch, Opened()
    if search == "" then shown = WithPicked(shown, index, stays) end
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
local picture, place -- the frame, larger than its place on the page for a model of TOO_SMALL
local looking, waitingFrom -- the timer that looks whether its model came; since when, until it does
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

-- A model drawn small gets a larger frame, set so that it stands in the middle of the picture's place
local function Resize()
    local percent, x, y = TOO_SMALL:match("%f[%d]" .. picture:GetModelFileID() .. " (%d+) (%-?%d+) (%-?%d+)")
    local side = PICTURE * (percent or 100) / 100
    picture:SetSize(side, side)
    picture:SetPoint("CENTER", place, "CENTER", tonumber(x) or 0, tonumber(y) or 0)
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
    Resize()
    FitTooLarge()
end

local function Picture()
    if picture then return picture end
    place = CreateFrame("Frame", nil, state.detail.scroll:GetScrollChild())
    place:SetSize(PICTURE, PICTURE)
    picture = CreateFrame("PlayerModel", nil, state.detail.scroll:GetScrollChild())
    picture:Hide()
    picture:SetSize(PICTURE, PICTURE)
    picture:SetPoint("CENTER", place)
    picture.Missing = picture:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    picture.Missing:SetPoint("CENTER", place)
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
        tip[#tip + 1] = ("%s over %d %s"):format(CS.ChanceText(e.chance), times, e.k and "times gathered" or "corpses looted")
        tip[#tip + 1] = (e.own or 0) > 0 and ("%d of those are your own"):format(e.own) or "All counted by other players"
        tip[#tip + 1] = GOLD .. "Click to see where else it comes from|r"
        rows[i] = { cells = { ("|T%s:16:16|t "):format(C_Item.GetItemIconByID(e.item) or 134400) .. (color and (color.hex .. name .. "|r") or name),
            how, "", GOLD .. CS.ChanceText(e.chance) .. "|r", ("%s(%d)|r"):format(GREY, times) }, tip = tip, item = e.item, lookup = e.item }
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
        Picture()
        private.AddPicture(place, PICTURE, Who)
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
