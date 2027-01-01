-- Craftseeker browser: the panel on the right, a recipe's or an item's page
local _, CS = ...
local Browser = CS:GetModule("Browser")
local private = Browser.private
local state = private.state
local AddSkill
local AddReagents, AddMakers
local SLOT, REAGENT_COL, REAGENT_STEP, GOLD = private.SLOT, private.REAGENT_COL, private.REAGENT_STEP, private.GOLD
local GREY, RED, FACTION_NAME, expanded = private.GREY, private.RED, private.FACTION_NAME, private.expanded
local TABLE_ROWS, PlaceTip, ShowItemTooltip = private.TABLE_ROWS, private.PlaceTip, private.ShowItemTooltip
local COMPENDIUM = private.COMPENDIUM
local LinkOrLookup, QualityColor, GoldLine = private.LinkOrLookup, private.QualityColor, private.GoldLine

-- Detail panel ---------------------------------------------------------------
-- The right pane scrolls, so every source can be listed in full: drops, vendors and trainers are tables.

local PAD, DETAIL_W, ROW = 28, 614, 21
local pool = { text = {}, rows = {}, slots = {}, lines = {} } -- widgets reused across selections
local used = { text = 0, rows = 0, slots = 0, lines = 0 }
local content, cursor
local indent = 0 -- of texts, which stand beside a picture

local function ItemSlot(parent)
    local b = CreateFrame("ItemButton", nil, parent)
    b:SetSize(SLOT, SLOT)
    -- the ItemButton intrinsic sizes its quality border 37 px; stretched to the slot it frames the icon like the bags
    b.IconBorder:SetAllPoints()
    b.IconOverlay:SetAllPoints()
    b:SetScript("OnEnter", ShowItemTooltip)
    b:SetScript("OnLeave", GameTooltip_Hide)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:SetScript("OnClick", LinkOrLookup)
    return b
end

local function FillSlot(slot, itemID, spellID)
    slot.itemID, slot.spellID, slot.lookup = itemID, spellID, itemID
    if itemID then
        slot:SetItemButtonTexture(C_Item.GetItemIconByID(itemID))
        slot:SetItemButtonQuality(CS:ItemQuality(itemID), itemID)
    else
        slot:SetItemButtonTexture(spellID and C_Spell.GetSpellTexture(spellID) or 134400)
        slot:SetItemButtonQuality(nil)
    end
    slot:Show()
end

-- An offset on the nearest whole screen pixel, as Blizzard's PixelUtil.SetPoint places its own: text between
-- pixels is drawn soft, and a page that scrolls by whole pixels then moves it evenly
local function Px(v)
    return PixelUtil.GetNearestPixelSize(v, content:GetEffectiveScale())
end

local function Text(parent, font)
    local fs = parent:CreateFontString(nil, "OVERLAY", font)
    fs:SetJustifyH("LEFT")
    return fs
end

-- Flow layout: each call places a widget at the cursor and moves the cursor down
local function NextText(font)
    used.text = used.text + 1
    local fs = pool.text[used.text]
    if not fs then
        fs = Text(content, font)
        pool.text[used.text] = fs
    end
    fs:SetFontObject(font)
    fs:ClearAllPoints()
    fs:SetWidth(DETAIL_W - indent)
    fs:SetWordWrap(true)
    fs:Show()
    return fs
end

local function AddText(text, font, gap)
    local fs = NextText(font or "GameFontHighlight")
    fs:SetPoint("TOPLEFT", indent, Px(cursor))
    fs:SetText(text)
    cursor = cursor - fs:GetStringHeight() - (gap or 7)
    return fs
end

-- A square picture at the left edge, with the texts Draw adds beside it; what comes next goes under both
function private.AddPicture(frame, size, Draw)
    local top = cursor
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", content, 0, Px(top))
    indent = size + 14
    Draw()
    indent, cursor = 0, math.min(cursor, top - size)
end

-- A source table's heading, led by the game cursor that goes with it (buy, attack, mine...) so kinds tell apart
local function AddHeading(text, cursorIcon)
    cursor = cursor - 14
    AddText((cursorIcon and ("|A:cursor_%s_32:18:18|a "):format(cursorIcon) or "") .. text, "GameFontNormal", 7)
end

-- A main section: its title over the gold divider of the profession window's recipe list
local function AddSection(text)
    cursor = cursor - 16
    AddText(text, "GameFontNormalMed2", 5)
    used.lines = used.lines + 1
    local line = pool.lines[used.lines]
    if not line then
        line = GoldLine(content)
        line:SetWidth(DETAIL_W)
        pool.lines[used.lines] = line
    end
    line:ClearAllPoints()
    line:SetPoint("TOPLEFT", 0, Px(cursor))
    line:Show()
    cursor = cursor - 2 - 6
end

-- A table row naming an item shows the item's tooltip with the row's lines under it. Its own frame: Blizzard
-- compares items only on tooltips with supportsItemComparison, which GameTooltip has and GameTooltipTemplate lacks.
local ItemRowTooltip, HideRowTooltip
do
    local itemTip
    function ItemRowTooltip(self)
        if not itemTip then
            itemTip = CreateFrame("GameTooltip", "CraftseekerItemTooltip", UIParent, "GameTooltipTemplate")
            itemTip:SetFrameStrata("TOOLTIP")
            -- once what it shows has loaded: the template only marks itself, and GameTooltip alone redraws for that mark
            -- (GameTooltip_OnUpdate, forever branch), without the lines added here
            local waiting = false
            function itemTip:RefreshDataNextUpdate()
                if waiting then return end
                waiting = true
                C_Timer.After(0, function()
                    waiting = false
                    local row = itemTip:IsShown() and itemTip:GetOwner()
                    if row and row.item and row.tip then ItemRowTooltip(row) end
                end)
            end
        end
        GameTooltip:Hide()
        itemTip:SetOwner(self, "ANCHOR_NONE")
        itemTip:SetItemByID(self.item)
        for i = 2, #self.tip do itemTip:AddLine(self.tip[i], 0.8, 0.8, 0.8, true) end
        itemTip:Show()
        PlaceTip(self, itemTip)
    end

    function HideRowTooltip()
        GameTooltip:Hide()
        if itemTip then itemTip:Hide() end
    end
end

local function RowTooltip(self)
    if not self.tip then return end
    if self.item then return ItemRowTooltip(self) end
    GameTooltip:SetOwner(self, "ANCHOR_NONE")
    GameTooltip:AddLine(self.tip[1], 1, 1, 1)
    for i = 2, #self.tip do
        local line = self.tip[i]
        if type(line) == "table" then
            GameTooltip:AddDoubleLine(line[1], line[2] or "", 1, 1, 1, 1, 1, 1)
        else
            GameTooltip:AddLine(line, 0.8, 0.8, 0.8, true)
        end
    end
    GameTooltip:Show()
    PlaceTip(self)
end

-- Only our last TomTom waypoint is replaced; the player's own stay
local tomtomWaypoint

local function SetTomTomPin(uiMap, x, y, name)
    if not (TomTom and TomTom.AddWaypoint) then return false end
    if tomtomWaypoint and TomTom.RemoveWaypoint then pcall(TomTom.RemoveWaypoint, TomTom, tomtomWaypoint) end
    local ok, uid = pcall(TomTom.AddWaypoint, TomTom, uiMap, x, y,
        { title = name, from = "Craftseeker", crazy = true, silent = true })
    tomtomWaypoint = ok and uid or nil
    return tomtomWaypoint ~= nil
end

-- A waypoint on the map for a source row's NPC or object, and in TomTom when it is installed
local function SetPin(pin, name)
    local uiMap, x, y = pin[1], pin[2], pin[3]
    local info = C_Map.GetMapInfo(uiMap)
    local tomtom = info and SetTomTomPin(uiMap, x, y, name)
    if not (info and C_Map.CanSetUserWaypointOnMap(uiMap)) then
        if not tomtom then
            CS:Print((name or "That place") .. " can't be pinned on the map.")
            return
        end
    else
        C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(uiMap, x, y))
        C_SuperTrack.SetSuperTrackedUserWaypoint(true)
    end
    CS:Print(("%s set: %s, %s (%.1f, %.1f)"):format(tomtom and "map and TomTom pin" or "map pin",
        name or "?", info.name, x * 100, y * 100))
end

-- The column under the mouse, for clicks on a table's header
local function ColumnAt(row)
    local x = GetCursorPosition() / row:GetEffectiveScale() - row:GetLeft()
    for i, edge in ipairs(row.edges) do
        if x < edge then return i end
    end
    return #row.edges
end

-- A cell set only where it differs from what it shows: a page drawn again for Show more set its hundreds of rows again
-- as they were, 15 ms of a 56 ms frame. Blizzard's list keeps a frame's drawing while its row stays the same too
local function Cell(fs, font, x, width, justify, text)
    if fs.csFont ~= font then fs:SetFontObject(font) fs.csFont = font end
    if fs.csX ~= x then
        fs:ClearAllPoints()
        fs:SetPoint("LEFT", Px(x), 0)
        fs.csX = x
    end
    if fs.csWidth ~= width then fs:SetWidth(width) fs.csWidth = width end
    if fs.csJustify ~= justify then fs:SetJustifyH(justify) fs.csJustify = justify end
    if fs.csText ~= text then fs:SetText(text) fs.csText = text end
    if not fs.csShown then fs:Show() fs.csShown = true end
end

-- A row's cells at the columns' widths, again when a later table of its group widens them
local function PlaceColumns(row, columns, font, arrow)
    wipe(row.edges)
    if row.arrowShown then
        row.Arrow:Hide()
        row.arrowShown = false
    end
    local x = 0
    for i, col in ipairs(columns) do
        local fs = row.cols[i]
        if not fs then
            fs = Text(row, font or "GameFontHighlight")
            fs:SetWordWrap(false)
            row.cols[i] = fs
        end
        Cell(fs, font or "GameFontHighlight", x, col[2] - 6, col[3] or "LEFT", col[1] or "")
        x = x + col[2]
        row.edges[i] = x
    end
    for i = #columns + 1, #row.cols do
        row.cols[i]:Hide()
        row.cols[i].csShown = false
    end
    local fs = arrow and row.cols[arrow[1]]
    if fs then
        -- beside the title's text: after it when left-aligned, before it when right-aligned
        local w = math.min(fs:GetStringWidth(), fs:GetWidth())
        row.Arrow:ClearAllPoints()
        if columns[arrow[1]][3] == "RIGHT" then
            row.Arrow:SetPoint("RIGHT", fs, "RIGHT", -(w + 3), 0)
        else
            row.Arrow:SetPoint("LEFT", fs, "LEFT", w + 3, 0)
        end
        if arrow[2] then row.Arrow:SetTexCoord(0, 1, 0, 1) else row.Arrow:SetTexCoord(0, 1, 1, 0) end
        row.Arrow:Show()
        row.arrowShown = true
    end
end

-- One table row: columns are { text, width, justify }; tip is shown on hover; onClick gets the column a left click hit.
-- arrow = { column, reversed } marks a header's sorted column like the auction house does; item gives the row its
-- tooltip; a right click opens creature in the bestiary, and does nothing on a row without one, as a header.
local function NewRow()
    local row = CreateFrame("Button", nil, content)
    row:SetSize(DETAIL_W, ROW)
    local hl = row:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAtlas("Professions_Recipe_Hover")
    hl:SetAllPoints()
    hl:SetAlpha(0.4)
    row.cols, row.edges = {}, {}
    row.Arrow = row:CreateTexture(nil, "OVERLAY")
    row.Arrow:SetAtlas("auctionhouse-ui-sortarrow", true)
    row:SetScript("OnEnter", RowTooltip)
    row:SetScript("OnLeave", HideRowTooltip)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row:SetScript("OnClick", function(self, button)
        if button == "RightButton" then
            if self.creature then Browser:OpenCreature(self.creature) end
        elseif self.onClick then
            self.onClick(ColumnAt(self))
        end
    end)
    return row
end

local function PlaceRow(row, y, columns, tip, font, onClick, arrow, item, creature)
    if row.csY ~= y then
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", 0, Px(y))
        row.csY = y
    end
    row.tip, row.onClick, row.item, row.creature = tip, onClick, item, creature
    PlaceColumns(row, columns, font, arrow)
    row:Show()
end

local function AddRow(columns, tip, font, onClick, arrow, item)
    used.rows = used.rows + 1
    local row = pool.rows[used.rows]
    if not row then
        row = NewRow()
        pool.rows[used.rows] = row
    end
    PlaceRow(row, cursor, columns, tip, font, onClick, arrow, item)
    cursor = cursor - ROW
    return row
end

-- A table's body rows are laid out as bands and drawn only near the view, as Blizzard's lists do: a 600-row
-- table built every row on each Show more. A drawn row keeps its frame while it stays in view, found by its data as
-- Blizzard's list does (ValidateDataRange)
local bands, drawnRows, spareRows, spareAt = {}, {}, {}, {}
local redrawn -- the page was drawn again since the last paint
local wanted = {}
local NEAR = 2 * ROW

local function PaintRows()
    if not content then return end
    local scroll = content:GetParent()
    local top, view = scroll:GetVerticalScroll() or 0, scroll:GetHeight() or 0
    -- before the window has a size, everything is drawn as before
    local lo, hi = -math.huge, math.huge
    if view > 0 then lo, hi = top - NEAR, top + view + NEAR end
    -- most scroll steps move less than a row: nothing to draw then, as Blizzard's list checks (ValidateDataRange)
    local changed = redrawn
    redrawn = false
    for _, band in ipairs(bands) do
        local y0 = -band.top
        local first = math.max(1, math.floor((lo - y0) / ROW) + 1)
        local last = math.min(band.shown, math.ceil((hi - y0) / ROW))
        if band.first ~= first or band.last ~= last then changed = true end
        band.first, band.last = first, last
    end
    if not changed then return end
    wipe(wanted)
    for _, band in ipairs(bands) do
        for i = band.first, band.last do wanted[band.rows[i]] = band end
    end
    -- a row new to its place takes the frame last there when it can, so its cells mostly stay as they are
    wipe(spareAt)
    for r, row in pairs(drawnRows) do
        if not wanted[r] then
            drawnRows[r] = nil
            spareRows[#spareRows + 1] = row
            if row.csY then spareAt[row.csY] = row end
        end
    end
    for _, band in ipairs(bands) do
        for i = band.first, band.last do
            local r, y = band.rows[i], band.top - (i - 1) * ROW
            local row = drawnRows[r]
            -- a row already drawn here, at these widths, stays as it is
            if not (row and row.csY == y and band.widths and row.drawnWith == band.widths) then
                if not row then
                    row = spareAt[y]
                    if row then
                        spareAt[y] = nil
                        for k = #spareRows, 1, -1 do
                            if spareRows[k] == row then table.remove(spareRows, k) break end
                        end
                    else
                        row = table.remove(spareRows) or NewRow()
                        if row.csY then spareAt[row.csY] = nil end
                    end
                    drawnRows[r] = row
                end
                band.Prepare(r)
                local was = row.tip
                PlaceRow(row, y, r.columns, r.tip, nil, r.click or nil, nil, r.item, r.creature)
                row.painted, row.drawnWith = true, band.widths
                if r.item then CS:LoadRecipe(r.item) end
                -- the frame under the mouse now shows another row; IsMouseOver is true for a hidden one too
                if was ~= r.tip and row:IsVisible() and row:IsMouseOver() then RowTooltip(row) end
            end
        end
    end
    for _, row in ipairs(spareRows) do
        if row.painted then
            row:Hide()
            row.painted = false
        end
    end
end
private.PaintRows = PaintRows

-- Table columns are as wide as their longest cell, measured here; the first column takes the room left over. Widths
-- are kept: the same cells come back on every draw of a page
local measure
local widthOf, widthsKept = {}, 0
local function TextWidth(text, font)
    local byText = widthOf[font]
    if not byText then
        byText = {}
        widthOf[font] = byText
    end
    local w = byText[text]
    if w then return w end
    if widthsKept > 5000 then
        wipe(widthOf)
        widthsKept, byText = 0, {}
        widthOf[font] = byText
    end
    measure:SetFontObject(font)
    measure:SetText(text)
    w = measure:GetUnboundedStringWidth()
    byText[text], widthsKept = w, widthsKept + 1
    return w
end

-- Too wide in total: the widest columns share what the narrow ones leave and cut their text (the tooltip has it all)
local function ColumnWidths(need)
    local n, total, widths = #need, 0, {}
    for i = 1, n do total = total + need[i] end
    if total <= DETAIL_W then
        for i = 1, n do widths[i] = need[i] end
        widths[1] = widths[1] + DETAIL_W - total
        return widths
    end
    -- too wide: the name column gives way first (names cut short), then every column shares what is left
    local overflow = total - DETAIL_W
    local first = math.max(need[1] - overflow, math.min(need[1], 140))
    if total - need[1] + first <= DETAIL_W then
        for i = 1, n do widths[i] = need[i] end
        widths[1] = DETAIL_W - (total - need[1])
        return widths
    end
    local order, room = {}, DETAIL_W
    for i = 1, n do order[i] = i end
    table.sort(order, function(a, b) return need[a] < need[b] end)
    for k, i in ipairs(order) do
        widths[i] = math.floor(math.min(need[i], room / (n - k + 1)))
        room = room - widths[i]
    end
    return widths
end

-- Tables of one group share column widths, so vendor, trainer, creature and object columns line up down the pane:
-- name, level, zone, chance or price, count
local SOURCE_COLUMNS = { nil, nil, nil, "RIGHT", "RIGHT" }
local groupNeed, groupDrawn = {}, {} -- [group] = widest cells; the group's tables drawn: { n, justify, rows }

-- header: column titles or nil; rows: { cells = { text, ... }, tip = { line, ... }, pin }; justify: per column.
-- Long tables show their first rows and grow TABLE_MORE at a time, so a reagent dropped by hundreds of creatures
-- never builds hundreds of row frames at once; key names the table for its buttons. total, when given, counts rows
-- the caller left unbuilt past TableLimit(key).
local TABLE_MORE = 50
local function TableLimit(key)
    return expanded[key] or TABLE_ROWS
end

-- The creatures of the rows a Show more press draws next, read in spare frames: each read every copy's text of it, and
-- 50 new rows took 30-60 ms of the press
local readAhead, stopAhead = {}, nil
local function Ahead(part, from, n, idOf)
    for i = from + 1, math.min(#part, from + n) do
        local id = idOf(part[i])
        if id then readAhead[#readAhead + 1] = id end
    end
end
local function NpcOf(e) return e.npc end
local function ReadAhead()
    if stopAhead then stopAhead() end
    stopAhead = nil
    if #readAhead == 0 then return end
    local list = { unpack(readAhead) }
    stopAhead = CS:InFrames("Rows ahead", function(pause)
        for _, npc in ipairs(list) do
            -- or a list no row needed in order yet, whose first rows a click on its line shows
            local ids = type(npc) == "function" and npc(pause) or { npc }
            for i = 1, math.min(#ids, TABLE_ROWS) do
                CS:SeenNpc(ids[i])
                pause()
            end
        end
    end)
end

-- Sortable columns of a source table: [column] = { function(entry) return value end, descending first }, and
-- default = the column used until the player picks one. The choice per table is kept across sessions.
local function SortChoice(key, columns)
    local s = CS.data.settings.sorts[key]
    local column = s and s[1] or columns and columns.default
    local c = columns and column and columns[column]
    if c then return column, (c[2] == true) ~= (s and s[2] == true), c[1] end
end

local function ApplySort(list, key, columns)
    local _, descending, get = SortChoice(key, columns)
    if get then CS.SortBy(list, get, descending) end
end

-- A click on a column title sorts by it, a second reverses it, a third goes back to the table's default
local function ClickSort(key, column, columns)
    if not (columns and columns[column]) then return end
    local sorts = CS.data.settings.sorts
    local s = sorts[key] or (columns.default and { columns.default, false })
    local pick
    if not s or s[1] ~= column then
        pick = { column, false }
    elseif not s[2] then
        pick = { column, true }
    end
    -- the default is kept as no choice
    if pick and pick[1] == columns.default and not pick[2] then pick = nil end
    sorts[key] = pick
    private.OpenDetail(true)
end

local SORT_TIP = { "Sort", "Click a column title to sort by it, again to reverse, a third time for the usual order" }

-- The reagent sources' switches: only the player's zone, only creatures within NEAR_LEVELS of the player's level.
-- Set while those tables draw; a creature of unknown level stays listed.
local NEAR_LEVELS = 5
local sourceFilter

private.NEAR_TIP = ("Only creatures within %d levels of yours; those of unknown level stay listed"):format(NEAR_LEVELS)
function private.NearRange(lo, hi, mine)
    return not lo or hi >= mine - NEAR_LEVELS and lo <= mine + NEAR_LEVELS
end
function private.NearLevel(level, mine)
    local lo, hi = CS.LevelRange(level)
    return private.NearRange(lo, hi, mine)
end

-- zones: a list, or a function that tells whether the zone of a key is among them; level: a text, or a function giving it
local function Passes(zones, level)
    if not sourceFilter then return true end
    if sourceFilter.zone then
        local here = false
        if type(zones) == "function" then
            here = zones(sourceFilter.zone)
        else
            for _, z in ipairs(zones or {}) do
                if CS.ZoneKey(z) == sourceFilter.zone then here = true end
            end
        end
        if not here then return false end
    end
    if not sourceFilter.level then return true end
    if type(level) == "function" then level = level() end
    return private.NearLevel(level, sourceFilter.level)
end

local function Keep(list, test)
    if not sourceFilter then return list end
    local out = {}
    for _, e in ipairs(list) do
        if test(e) then out[#out + 1] = e end
    end
    return out
end

local function Lower(text)
    return text and text:lower()
end

local function AddTable(header, rows, justify, key, group, total, columns)
    total = total or #rows
    local shown = math.min(#rows, TableLimit(key))
    local need = {}
    local function Measure(cells, font)
        for i = 1, #cells do need[i] = math.max(need[i] or 0, math.ceil(TextWidth(cells[i], font)) + 13) end
    end
    if header then
        Measure(header, "GameFontDisable")
        -- room for the sort arrow, so a column never widens when it is picked
        for i in pairs(columns or {}) do
            if header[i] and header[i] ~= "" then need[i] = need[i] + 12 end
        end
    end
    for i = 1, shown do
        local r = rows[i]
        -- a kept row is measured once
        local w = r.need
        if not w then
            w = {}
            for c = 1, #r.cells do w[c] = math.ceil(TextWidth(r.cells[c], "GameFontHighlight")) + 13 end
            r.need = w
        end
        for c = 1, #w do
            if (need[c] or 0) < w[c] then need[c] = w[c] end
        end
    end
    measure:SetText("") -- the alpha alone does not hide it
    local drawn
    if group then
        local g, grew = groupNeed[group] or {}, false
        groupNeed[group] = g
        for i = 1, #need do
            if need[i] > (g[i] or 0) then g[i], grew = need[i], true end
            need[i] = g[i]
        end
        drawn = groupDrawn[group] or {}
        groupDrawn[group] = drawn
        -- the group's earlier tables take the wider columns in place: drawing the page again for them was 45% of
        -- its draws, as Blizzard's auction tables arrange their cells again (TableBuilderMixin:Arrange)
        if grew then
            for _, t in ipairs(drawn) do
                local widths = ColumnWidths({ unpack(g, 1, t.n) })
                for _, r in ipairs(t.rows) do
                    local cols = {}
                    for i = 1, t.n do cols[i] = { r.cells[i] or "", widths[i], t.justify and t.justify[i] } end
                    PlaceColumns(r.row, cols, r.font, r.arrow)
                end
            end
        end
        drawn[#drawn + 1] = { n = #need, justify = justify, rows = {} }
    end
    local widths = ColumnWidths(need)
    local function Columns(cells, cols, w)
        cols, w = cols or {}, w or widths
        for i = 1, #w do
            local col = cols[i] or {}
            col[1], col[2], col[3] = cells[i] or "", w[i], justify and justify[i]
            cols[i] = col
        end
        for i = #w + 1, #cols do cols[i] = nil end
        return cols
    end
    local function Track(row, cells, font, arrow)
        if drawn then table.insert(drawn[#drawn].rows, { row = row, cells = cells, font = font, arrow = arrow }) end
    end
    if header and columns then
        local column, descending = SortChoice(key, columns)
        local arrow = column and { column, descending }
        Track(AddRow(Columns(header), SORT_TIP, "GameFontDisable", function(c) ClickSort(key, c, columns) end, arrow),
            header, "GameFontDisable", arrow)
    elseif header then
        Track(AddRow(Columns(header), nil, "GameFontDisable"), header, "GameFontDisable")
    end
    -- the body: its rows are drawn by PaintRows, at the widths the whole group ends with
    local band = { top = cursor, rows = rows, shown = shown }
    function band.Prepare(r)
        if not band.widths then
            band.widths = group and ColumnWidths({ unpack(groupNeed[group], 1, #need) }) or widths
        end
        -- once: a kept row comes back on every draw
        if r.click == nil then
            if r.pin then
                r.tip[#r.tip + 1] = GOLD .. "Click to set a map pin|r"
                r.click = function() SetPin(r.at and CS:NearestPin(r.at) or r.pin, r.tip[1]) end
            elseif r.lookup then
                r.click = function() Browser:ShowItem(r.lookup) end
            else
                r.click = false
            end
            if r.creature then r.tip[#r.tip + 1] = GOLD .. "Right-click to open it in the bestiary|r" end
        end
        if r.columnsFor ~= band.widths then
            r.columns, r.columnsFor = Columns(r.cells, r.columns, band.widths), band.widths
        end
    end
    bands[#bands + 1] = band
    cursor = cursor - shown * ROW
    local left = total - shown
    if left > 0 then
        local more = math.min(left, TABLE_MORE)
        AddRow({ { GOLD .. ("Show %d more|r%s"):format(more, GREY .. ", " .. total .. " total|r"), DETAIL_W } }, nil, nil,
            function()
                expanded[key] = shown + more
                private.ShowDetail(true)
            end)
    end
    if shown > TABLE_ROWS then
        AddRow({ { GOLD .. "Show fewer|r", DETAIL_W } }, nil, nil, function()
            expanded[key] = nil
            private.ShowDetail(true)
        end)
    end
    if total > TABLE_ROWS then cursor = cursor - 10 end -- keeps the buttons apart from the next heading
end

local function AddSlot(itemID, spellID, label)
    used.slots = used.slots + 1
    local slot = pool.slots[used.slots]
    if not slot then
        slot = ItemSlot(content)
        slot.Text = Text(content, "GameFontHighlight")
        slot.Text:SetPoint("LEFT", slot, "RIGHT", 10, 0)
        slot.Text:SetMaxLines(2)
        pool.slots[used.slots] = slot
    end
    FillSlot(slot, itemID, spellID)
    slot.Text:SetMaxLines(2)
    slot.Text:SetText(label or "")
    slot.Text:Show()
    return slot
end

local function Money(copper)
    return copper and copper > 0 and CS.Money(copper) or ""
end

-- Zones players saw first, most seen first, then the database's: QuestieDB and AllTheThings hold classic spawns,
-- and Forever moved many. Never changes either list
local function WithSeen(seen, zones)
    return #seen == 0 and zones or CS.JoinZones(seen, zones)
end

-- Adds what we and other Craftseeker users saw: zones and wider levels always, rank where the game data left it
-- blank, and the map pin of the zone then first; seen, when given, is SeenNpc(npc) already asked
local function FillSeen(entry, npc, seen)
    if not npc then return end
    seen = seen or CS:SeenNpc(npc)
    entry.zones = WithSeen(seen.zones, entry.zones)
    if entry.npc then entry.level = CS.SeenLevel(entry.level, seen) end
    if entry.npc and not entry.rank then entry.rank = seen.rank end
    local at
    entry.pin, at = CS.PinIn(entry.zones, entry.pin, seen.pin)
    -- QuestieDB's spawns are slow to read: asked once, and only when no other pin is in the zone the row shows
    if at ~= 1 and not entry.askedPin and not (CS.BUILTIN_INSTANCES and CS.BUILTIN_INSTANCES[entry.zones[1]]) then
        entry.askedPin = true
        local pin, pinAt = CS.PinIn(entry.zones, CS:QuestiePin(npc))
        if pinAt and pinAt < (at or math.huge) then entry.pin = pin end
    end
end

-- The world map's dungeon and raid icons in front of an instance's name
local INSTANCE_ICON = { "|A:Dungeon:14:14|a ", "|A:Raid:14:14|a " }

local function ZoneCell(zones)
    if not zones or #zones == 0 then return GREY .. "unknown|r" end
    local icon = INSTANCE_ICON[CS.BUILTIN_INSTANCES and CS.BUILTIN_INSTANCES[zones[1]] or 0] or ""
    return icon .. zones[1] .. (#zones > 1 and (GREY .. " +" .. (#zones - 1) .. "|r") or "")
end

-- Adds a row tooltip's zones: one by name, several two to a line, so a long list scans at a glance
local function ZoneTip(tip, zones)
    if #zones < 2 then
        tip[#tip + 1] = zones[1] and ("Zone: |cffffffff" .. zones[1] .. "|r") or "Zone not recorded"
        return
    end
    tip[#tip + 1] = ("%d zones:"):format(#zones)
    for i = 1, #zones, 2 do tip[#tip + 1] = { zones[i], zones[i + 1] } end
end

-- Chests and other objects an item comes from, and bag items that hold it when opened (clams, lockboxes), with how
-- often each gave it where players counted; QuestieDB lacks spawns for many objects, and where players looted them
-- fills in. Counted sources the lists lack are added, so whatever gave the item shows.
local function IsLooted(g)
    return g.kind == "c" or g.kind == "g" and g.p == "Chest"
end

-- Only tauren cast Cultivation, so its nodes are nobody else's source
local function CanCultivate()
    return select(2, UnitRace("player")) == "Tauren"
end

-- QuestieDB lists herb and ore nodes among an item's objects. Gathered ones show under gathering, and so do known
-- nodes and nodes named like gathered ones: returns those, and every node id kept out of loot
local function NodesOf(qs, rates)
    local ids, names, spare, tauren = {}, {}, {}, CanCultivate()
    for _, g in ipairs(rates or {}) do
        if g.kind == "g" and not IsLooted(g) then
            ids[g.id] = true
            local name = CS:ObjectInfo(g.id) or g.n
            if name then names[name] = true end
        end
    end
    for _, o in ipairs(qs and qs.objects or {}) do
        if not ids[o.id] and (names[o.name] or CS:NodeProf(o.id)) then
            if tauren or not CS.CULTIVATION_NODES[o.id] then spare[#spare + 1] = o end
            ids[o.id] = true
        end
    end
    return spare, ids
end

-- The line that folds away the sources nobody got the item from, under the table above it, and their own table when
-- open. Table draws a part of the list under a key; idOf gives an entry's creature, read ahead while the line is shut;
-- order, when given, puts misses in order then, and gives their creatures
local function AddMisses(key, above, misses, what, tip, Table, idOf, order)
    if #misses == 0 then return end
    local open, missKey = key .. "MissesOpen", key .. "Misses"
    if order and not expanded[open] then
        readAhead[#readAhead + 1] = order
    elseif idOf and not expanded[open] then
        Ahead(misses, 0, TABLE_ROWS, idOf)
    end
    if above > TABLE_ROWS then cursor = cursor + 10 end -- the line belongs to the table above
    local label = ("%s %d %s%s with no drops yet"):format(expanded[open] and "Hide" or "Show", #misses, what, #misses == 1 and "" or "s")
    AddRow({ { GOLD .. label .. "|r", DETAIL_W } }, { "No drops yet", tip }, nil, function()
        expanded[open], expanded[missKey] = not expanded[open] or nil, nil
        private.ShowDetail(true)
    end)
    if expanded[open] then Table(nil, misses, missKey) end
    if not (expanded[open] and #misses > TABLE_ROWS) then cursor = cursor - 10 end
end

local function AddObjects(itemID, qs, heading, key, rates)
    local byKey, list = {}, {}
    local function Entry(kind, id)
        local e = byKey[kind .. id]
        if not e then
            e = { kind = kind, id = id }
            byKey[kind .. id] = e
            list[#list + 1] = e
        end
        return e
    end
    if rates == nil then rates = CS:GetGatherRates(itemID) end
    local _, nodes = NodesOf(qs, rates)
    for _, o in ipairs(qs and qs.objects or {}) do
        if not nodes[o.id] then
            local e = Entry("g", o.id)
            e.name, e.zones, e.pin = o.name, o.zones, o.pin
        end
    end
    for _, c in ipairs(qs and qs.containers or {}) do Entry("c", c.id) end
    for _, g in ipairs(rates or {}) do
        if IsLooted(g) then
            local e = Entry(g.kind, g.id)
            e.chance, e.k, e.own, e.n = g.chance, g.k, g.own, g.n
        end
    end
    if #list == 0 then return false end
    -- one chest name spans several object ids (one per zone or model); a row each read as duplicates, so they merge
    local byName, merged = {}, {}
    for _, e in ipairs(list) do
        if e.kind == "c" then
            CS:LoadItem(e.id)
            -- a recorded container keeps the name it was looted under, until the client has the item
            e.name = CS:ItemName(e.id) or e.n or CS:QuestieItemName(e.id) or ("Item " .. e.id)
        else
            if not e.name then
                local qname, qzones, qpin = CS:ObjectInfo(e.id)
                e.name, e.zones, e.pin = qname or e.n or (e.id == CS.FISHING_BOBBER and "Fishing Bobber")
                    or ("Object " .. e.id), qzones, qpin
            end
            e.zones = WithSeen(CS:SeenObjectZones(e.id), e.zones)
            e.pin = CS.PinIn(e.zones, e.pin, CS:SeenObjectPin(e.id))
        end
        local m = byName[e.kind .. e.name]
        if not m then
            m = { kind = e.kind, name = e.name, zones = {}, hasZone = {}, objects = {}, k = 0, drops = 0, own = 0 }
            byName[e.kind .. e.name] = m
            merged[#merged + 1] = m
        end
        for _, z in ipairs(e.zones or {}) do
            if not m.hasZone[z] then m.zones[#m.zones + 1], m.hasZone[z] = z, true end
        end
        m.pin = CS.PinIn(m.zones, m.pin, e.pin)
        if e.kind == "g" then m.objects[#m.objects + 1] = e.id else m.id = m.id or e.id end
        if e.chance then
            m.k, m.drops, m.own = m.k + e.k, m.drops + e.chance / 100 * e.k, m.own + (e.own or 0)
        else
            -- one that never gave it counts too: a player can't tell it from the others of its name
            local k, own = CS:TimesOpened(itemID, e.kind, e.id)
            if k then m.k, m.own, m.counted = m.k + k, m.own + own, true end
        end
    end
    list = merged
    local measured = false
    for _, e in ipairs(list) do
        if e.k > 0 then e.chance = math.min(e.drops / e.k, 1) * 100 end
        e.unopened = e.counted and e.k == 0
        measured = measured or key == "reagentObjects" and e.chance ~= nil
    end
    table.sort(list, function(a, b)
        if (a.chance or -1) ~= (b.chance or -1) then return (a.chance or -1) > (b.chance or -1) end
        return a.name < b.name
    end)
    list = Keep(list, function(e) return Passes(e.zones) end)
    if #list == 0 then return false end
    local columns = { { function(e) return Lower(e.name) end }, nil, { function(e) return Lower(e.zones[1]) end },
        { function(e) return CS.RateFloor(e.chance and e.chance / 100, e.k) end, true },
        { function(e) return e.chance and e.k end, true }, default = 4 }
    ApplySort(list, key, columns)
    local function Row(e)
        local zones, tip
        if e.kind == "c" then
            tip = { e.name, "Can contain " .. (CS:ItemName(itemID) or "this item") }
            if CS.JUNKBOXES[e.id] then tip[#tip + 1] = "Rogues pickpocket it" end
        else
            zones = e.zones
            tip = { e.name }
            ZoneTip(tip, zones)
        end
        tip[#tip + 1] = e.unopened and "Nobody has opened it yet" or not e.chance and "No measured rate yet"
            or e.chance > 0 and ("%s over %d times opened"):format(CS.ChanceText(e.chance), e.k)
            or ("None in %d time%s opened"):format(e.k, e.k < 2 and "" or "s")
        if e.own and e.own > 0 then
            tip[#tip + 1] = ("%d of those are your own"):format(e.own)
        elseif e.chance then
            tip[#tip + 1] = "All counted by other players"
        end
        -- a clam or crate is an item of its own: its page says where it comes from
        if e.kind == "c" then tip[#tip + 1] = GOLD .. "Click to see where to get it|r" end
        return { cells = { e.name, "",
            zones and ZoneCell(zones) or CS.JUNKBOXES[e.id] and GREY .. "Pickpocketed|r" or "",
            e.chance and (e.chance > 0 and GOLD or GREY) .. CS.ChanceText(e.chance) .. "|r"
                or GREY .. (e.unopened and "unopened|r" or "no data|r"),
            e.chance and ("%s(%d)|r"):format(GREY, e.k) or "" }, tip = tip, pin = e.pin, at = e,
            lookup = e.kind == "c" and e.id or nil }
    end
    local function Table(header, part, tableKey)
        local rows = {}
        for i = 1, math.min(#part, TableLimit(tableKey)) do rows[i] = Row(part[i]) end
        AddTable(header, rows, SOURCE_COLUMNS, tableKey, "sources", #part, header and columns)
    end
    -- as with creatures: those nobody opened wait there too, but not on a recipe's page
    local listed, misses = {}, {}
    for _, e in ipairs(list) do
        table.insert((e.chance == 0 or measured and not e.chance) and misses or listed, e)
    end
    AddHeading(heading .. (#listed == 0 and " (none recorded yet)" or ""), "lootall")
    if #listed > 0 then Table({ "Source", "", "Zone", "Chance", "" }, listed, key) end
    AddMisses(key, #listed, misses, "source", "Said to hold it, but no player got it from them", Table)
    return true
end

-- A gathering row's profession and skill, coloured by this character's, with the skill levels added to its tooltip;
-- lo and hi: a corpse's levels, hi nil when it has one
do
    local function Need(rank, learn, ...)
        local color = rank and CS.DIFFICULTY_COLOR[CS.SkillStep(rank, learn, ...) or ""]
        return color and (color .. learn .. "|r") or tostring(learn)
    end
    local function SkillLine(learn, yellow, green, grey)
        local c = CS.DIFFICULTY_COLOR
        if not yellow then return ("Skill  %s%d|r"):format(c.orange, learn) end
        return ("Skill  %s%d|r  %s%d|r  %s%d|r  %s%d|r"):format(c.orange, learn, c.yellow, yellow, c.green, green, c.grey, grey)
    end
    function private.HowCell(tip, p, lo, hi, learn, yellow, green, grey)
        local how = p and (GREY .. p .. "|r") or ""
        if not learn then return how end
        local rank = (CS.data.skills[CS.CharKey()] or {})[p]
        how = how .. " " .. Need(rank, learn, yellow, green, grey)
        local hiLearn = learn
        if hi and CS.CorpseSkill(hi) == learn then hi = nil end -- low levels all ask the same skill
        if hi then
            hiLearn = CS.CorpseSkill(hi)
            how = how .. "-" .. Need(rank, CS.CorpseSkill(hi))
            tip[#tip + 1] = ("Level %d:  %s"):format(lo, SkillLine(learn, yellow, green, grey))
            tip[#tip + 1] = ("Level %d:  %s"):format(hi, SkillLine(CS.CorpseSkill(hi)))
        else
            tip[#tip + 1] = SkillLine(learn, yellow, green, grey)
        end
        if rank and rank < learn then
            tip[#tip + 1] = ("You %sneed %d more skill|r (%s %d)"):format(RED, learn - rank, p, rank)
        elseif rank then
            tip[#tip + 1] = ("You %s%s|r (%s %d)"):format(CS.DIFFICULTY_COLOR[CS.SkillStep(rank, learn, yellow, green, grey) or ""] or "",
                rank >= hiLearn and "can gather it now" or "can gather the lower levels now", p, rank)
        end
        return how
    end
end

-- Skinning, mining and herb gathering corpses and nodes, with how often each gave the item; chests go with the objects
local function AddGathering(itemID, rates, qs)
    local list = {}
    if rates == nil then rates = CS:GetGatherRates(itemID) end
    local tauren = CanCultivate()
    for _, g in ipairs(rates or {}) do
        if not IsLooted(g) and g.kind ~= "e" and (tauren or g.p ~= "Cultivation") then list[#list + 1] = g end
    end
    for _, o in ipairs((NodesOf(qs, rates))) do
        local zones = WithSeen(CS:SeenObjectZones(o.id), WithSeen(CS:NodeZones(o.id) or {}, o.zones))
        -- a node with no spawn anywhere and never seen isn't in the game
        if #zones > 0 then
            -- named like a gathered node: opened the same way; a cultivated plant shares the herb's name but never spawns
            local p = CS:NodeProf(o.id)
            for _, g in ipairs(p and {} or rates or {}) do
                if g.kind == "g" and not IsLooted(g) and g.p ~= "Cultivation" and (CS:ObjectInfo(g.id) or g.n) == o.name then
                    p = g.p
                end
            end
            -- gathered without ever giving it: 0%, as with creatures and chests
            local k, own = CS:TimesOpened(itemID, "g", o.id)
            list[#list + 1] = { kind = "g", id = o.id, label = o.name, zones = zones,
                pin = CS.PinIn(zones, o.pin, CS:SeenObjectPin(o.id)), k = k or 0, own = own or 0, p = p,
                chance = k and k > 0 and 0 or nil }
        end
    end
    if #list == 0 then return false end
    -- the game data's zones of a corpse, before players' join them
    local function Places(npc)
        local zones = CS:GetPlaces(npc)
        return #zones == 0 and CS:NpcZones(npc) or zones
    end
    -- a row's name, places and level; skinning lists hundreds of creatures, so only shown rows get them. A sort or the
    -- switches ask the rest for what they need alone
    local function Complete(g)
        -- for a corpse, a new table once anyone, or a look of ours, adds to what was seen
        local seen = g.kind == "k" and CS:SeenNpc(g.id)
        if g.label and (not seen or g.seen == seen) and g.label ~= "NPC " .. g.id then return end
        g.seen = seen
        if g.kind == "k" then
            g.label = CS:NpcName(g.id) or CS:SeenNpcName(g.id) or ("NPC " .. g.id)
            local entry = { zones = Places(g.id), npc = g.id, level = CS:NpcLevel(g.id) }
            FillSeen(entry, g.id)
            g.zones, g.pin, g.level = entry.zones, CS.PinIn(entry.zones, entry.pin, CS:GetPin(g.id)), entry.level
        else
            local qname, qzones, qpin = CS:ObjectInfo(g.id)
            g.label = qname or g.n or ("Object " .. g.id)
            -- players' zones, then Forever's from the built-in data, then QuestieDB's, which are classic's
            g.zones = WithSeen(CS:SeenObjectZones(g.id), WithSeen(CS:NodeZones(g.id) or {}, qzones))
            g.pin = CS.PinIn(g.zones, qpin, CS:SeenObjectPin(g.id))
        end
    end
    local function LevelOf(g)
        return CS.SeenLevel(CS:NpcLevel(g.id), CS:SeenNpcLevels(g.id))
    end
    -- a node's skill levels, or a corpse's at its lowest level after its highest level when it has a range
    local function Levels(g)
        if g.p == "Cultivation" then return nil end
        if g.kind == "g" then return nil, CS:NodeSkill(g.id) end
        local lo, hi = CS.LevelRange(g.kind == "k" and LevelOf(g))
        if not lo then return nil end
        return hi ~= lo and hi or nil, CS.CorpseSkill(lo)
    end
    local function ZoneOf(g)
        if g.kind == "k" then return CS:RowZone(g.id, function() return Places(g.id) end) end
        return g.zones[1]
    end
    local columns = { { function(g) return Lower(g.label or CS:NpcName(g.id)) end },
        { function(g) return ("%s%04d"):format(g.p or "", select(2, Levels(g)) or 0) end },
        { function(g) return Lower(ZoneOf(g)) end }, { function(g) return CS.RateFloor(g.chance and g.chance / 100, g.k) end, true },
        { function(g) return g.k end, true }, default = 4 }
    local sortBy = SortChoice("gathering", columns)
    if sourceFilter or sortBy then
        -- chance and count need nothing more; names, places and levels do
        if sourceFilter or sortBy <= 3 then
            for _, g in ipairs(list) do
                if g.kind ~= "k" or not CS:NpcName(g.id) then Complete(g) end
            end
        end
        list = Keep(list, function(g)
            if g.kind ~= "k" then return Passes(g.zones, g.level) end
            return Passes(function(key) return CS:RowInZone(g.id, key, function() return Places(g.id) end) end,
                function() return LevelOf(g) end)
        end)
        if #list == 0 then return false end
        ApplySort(list, "gathering", columns)
    end
    local function Row(g)
        Complete(g)
        local label, zones, pin = g.label, g.zones, g.pin
        local tip = { label .. (g.p and (" - " .. g.p) or "") }
        if g.p == "Cultivation" then tip[2] = "Grows where a tauren casts Cultivation on a herb" end
        local how = private.HowCell(tip, g.p, CS.LevelRange(g.level), Levels(g))
        ZoneTip(tip, zones)
        tip[#tip + 1] = not g.chance and "Nobody gathered it yet"
            or g.chance > 0 and ("%s over %d times gathered"):format(CS.ChanceText(g.chance), g.k)
            or ("None in %d time%s gathered"):format(g.k, g.k < 2 and "" or "s")
        if g.chance then
            tip[#tip + 1] = g.own > 0 and ("%d of those are your own"):format(g.own) or "All counted by other players"
        end
        -- the profession sits in the level column, so names keep their room
        return { cells = { label, how, ZoneCell(zones),
            g.chance and (g.chance > 0 and GOLD or GREY) .. CS.ChanceText(g.chance) .. "|r" or (GREY .. "no data|r"),
            g.chance and ("%s(%d)|r"):format(GREY, g.k) or "" }, tip = tip, pin = pin,
            at = { zones = zones, npc = g.kind == "k" and g.id or nil, objects = g.kind == "g" and { g.id } or nil },
            creature = g.kind == "k" and g.id or nil }
    end
    local function Corpse(g) return g.kind == "k" and g.id or nil end
    local function Table(header, part, tableKey)
        local rows, shown = {}, math.min(#part, TableLimit(tableKey))
        for i = 1, shown do rows[i] = Row(part[i]) end
        Ahead(part, shown, TABLE_MORE, Corpse)
        AddTable(header, rows, SOURCE_COLUMNS, tableKey, "sources", #part, header and columns)
    end
    -- as with creatures: those nobody got it from wait below the table, unless no source gave it
    local measured, listed, misses = false, {}, {}
    for _, g in ipairs(list) do measured = measured or g.chance ~= nil end
    for _, g in ipairs(list) do
        table.insert((g.chance == 0 or measured and not g.chance) and misses or listed, g)
    end
    AddHeading(#listed == 0 and "Gathered from (none recorded yet)"
        or ("Gathered from %d source%s"):format(#listed, #listed == 1 and "" or "s"), "mine")
    if #listed > 0 then Table({ "Source", "How", "Zone", "Chance", "" }, listed, "gathering") end
    AddMisses("gathering", #listed, misses, "source", "Said to hold it, but no player got it from them", Table, Corpse)
    return true
end

-- Zones an item was fished in, ours and other users' catches; casts aren't counted, so there is no rate
-- Disenchant tiers read as an item's required level, which tooltips show; item level runs about 5 above it
-- (Forever's items, checked per tier)
local QUALITY_NAME = { "White", "Green", "Blue", "Purple" }
local function TierLevels(low, high)
    low, high = low - 5, high == 99 and 60 or high - 5
    return low <= 0 and ("up to about level %d"):format(high) or ("about level %d to %d"):format(low, high)
end

-- Before the warm-up has added up the loot counts, a note where they go and the page drawn again once they are
function private.SumsReady()
    if state.f and state.f:IsShown() then private.Render(true) end
end

local function SumsPending()
    if not CS:SumsPending(private.SumsReady) then return false end
    AddText(GREY .. "Adding up loot counts...|r")
    return true
end

local AddDisenchants, AddDisenchantsInto
do
    -- "Green armor", and the levels it is for
    local function TierName(tier, class)
        return ("%s %s"):format(QUALITY_NAME[tier[1]], class == 2 and "weapons" or "armor"), TierLevels(tier[2], tier[3])
    end

    -- Chances would change as each item loads, so the list waits for them all; one that never comes ends the wait
    local retry = false
    local function AddLoading()
        AddText(GREY .. "Loading items...|r")
        if retry then return end
        retry = true
        C_Timer.After(CS.ITEM_WAIT + 0.1, function()
            retry = false
            if state.f and state.f:IsShown() then private.Render(true) end
        end)
    end

    -- Rows of equal chance: the sum's own order, which any change can turn, had them trade places
    local function MoreFirst(x, y)
        if x.k ~= y.k then return x.k > y.k end
        if x.id ~= y.id then return (x.id or 0) < (y.id or 0) end
        return (x.name or "") < (y.name or "")
    end

    local function Entry(id, t, itemID)
        local drops = t.items[itemID]
        local rate = math.min(drops / t.k, 1)
        return { id = id, k = t.k, drops = drops, own = t.own, chance = rate * 100, floor = CS.RateFloor(rate, t.k) }
    end

    -- An item's name as the client has it by now; true when it changed
    local function Name(e)
        local name = CS:ItemName(e.id) or CS:QuestieItemName(e.id) or ("Item " .. e.id)
        local changed = e.name ~= name
        e.name = name
        return changed
    end

    -- The items that gave the last material asked for, and the orders its table took, kept until the counts change: some
    -- give 750, which took 12 ms a redraw to read and put in order
    local given = {}
    local function Given(itemID)
        local all, version = CS:Disenchants()
        if version and given.version == version and given.itemID == itemID then return given end
        given = { itemID = itemID, version = version, byID = {}, orders = {} }
        for id, t in pairs(all) do
            if t.items[itemID] then
                local e = Entry(id, t, itemID)
                given[#given + 1], given.byID[id] = e, e
            end
        end
        table.sort(given, MoreFirst)
        return given
    end

    local COLUMNS = { { function(e) return Lower(e.name) end }, nil, nil, { function(e) return e.floor end, true },
        { function(e) return e.k end, true }, default = 4 }
    local function Ordered(items, column, descending, get)
        local key = (column or 0) * (descending and -1 or 1)
        local order = items.orders[key]
        if order then return order end
        order = {}
        for i, e in ipairs(items) do order[i] = e end
        if get then CS.SortBy(order, get, descending) end
        items.orders[key] = order
        return order
    end

    -- The items "Each item" would show first load with the page: switched to it, they showed QuestieDB's names for a
    -- moment, which Forever changed for some
    local ahead = {}
    local function LoadAhead(items)
        if ahead[items.itemID] then return end
        ahead[items.itemID] = true
        local list = Ordered(items, 4, true, COLUMNS[4][1])
        for i = 1, math.min(#list, TableLimit("disenchants")) do CS:LoadItem(list[i].id, true) end
    end

    -- "Each item", in the order picked. A name is read for the rows drawn alone, unless the names order them
    local function EachItem(items)
        if not items.asked then
            items.asked = true
            for _, e in ipairs(items) do CS:LoadItem(e.id, true) end
        end
        local column, descending, get = SortChoice("disenchants", COLUMNS)
        if column == 1 then
            local changed = false
            for _, e in ipairs(items) do changed = Name(e) or changed end
            if changed then items.orders[1], items.orders[-1] = nil, nil end
        end
        return Ordered(items, column, descending, get)
    end

    -- Items players disenchanted into this one, with how often each gave it: by tier, or each item on its own. Items of
    -- one tier share a loot table, so their counts add up to one surer chance
    function AddDisenchants(itemID)
        local items, list = Given(itemID), {}
        if #items == 0 then return false end
        local byItem = CS.data.settings.deByItem
        if byItem then
            list = EachItem(items)
        else
            local pools, loose = CS:DisenchantPools()
            for _, p in ipairs(pools or {}) do
                if p.items[itemID] then
                    local e = Entry(nil, p, itemID)
                    e.quality, e.kind, e.levels = p.tier[1], TierName(p.tier, p.class)
                    e.name = e.kind .. " for " .. e.levels
                    list[#list + 1] = e
                end
            end
            for id, t in pairs(loose or {}) do
                if t.items[itemID] then
                    CS:LoadItem(id, true)
                    local e = items.byID[id] or Entry(id, t, itemID)
                    Name(e)
                    list[#list + 1] = e
                end
            end
            LoadAhead(items)
            -- every item that gives it still loads
            if #list == 0 then
                AddHeading(("Disenchanted from %d item%s"):format(#items, #items == 1 and "" or "s"), "enchant")
                AddLoading()
                return true
            end
            table.sort(list, MoreFirst)
            ApplySort(list, "disenchants", COLUMNS)
        end
        local rows = {}
        for i = 1, math.min(#list, TableLimit("disenchants")) do
            local e = list[i]
            local name
            if e.id then
                CS:LoadItem(e.id)
                Name(e)
                local color = QualityColor(e.id)
                name = color and (color.hex .. e.name .. "|r") or e.name
            else
                name = ITEM_QUALITY_COLORS[e.quality].hex .. e.kind .. "|r for " .. e.levels
            end
            -- a kept item's row stays until its name or color arrives
            if not e.row or e.row.cells[1] ~= name then
                e.row = { cells = { name, "", "", GOLD .. CS.ChanceText(e.chance) .. "|r", ("%s(%d)|r"):format(GREY, e.k) },
                    tip = { e.name, ("%s over %d disenchanted"):format(CS.ChanceText(e.chance), e.k),
                        e.own > 0 and ("%d of those are your own"):format(e.own) or "All counted by other players" },
                    item = e.id }
            end
            rows[i] = e.row
        end
        local top = cursor - 14
        AddHeading(("Disenchanted from %d item%s"):format(#items, #items == 1 and "" or "s"), "enchant")
        -- the switch sits on the heading's line, clear of the table's own Show more rows
        local switch = state.detail.ByItem
        switch.Text:SetText(LIGHTGRAY_FONT_COLOR:WrapTextInColorCode("Each item"))
        switch:SetChecked(byItem)
        switch:SetPoint("TOPLEFT", DETAIL_W - 90, top + 3)
        switch:Show()
        AddTable({ byItem and "Item" or "Item type", "", "", "Chance", "" }, rows, SOURCE_COLUMNS, "disenchants", "sources",
            #list, COLUMNS)
        return true
    end

    -- What a weapon or armor piece disenchants into, from every counted disenchant of its type. Enchanters also see
    -- what the loot rules name but nobody has counted, as only they see those rules elsewhere
    function AddDisenchantsInto(itemID)
        if not CS:MayDisenchant(itemID) then return end
        AddSection("What it disenchants into")
        if SumsPending() then return end
        local tier, class = CS:CanDisenchant(itemID)
        local pools = CS:DisenchantPools()
        if not (tier and pools) then return AddLoading() end
        local tierPool = { k = 0, own = 0, items = {} }
        for _, p in ipairs(pools) do
            if p.tier == tier and p.class == class then tierPool = p end
        end
        local list, has = {}, {}
        local function Add(id, drops, rare)
            if has[id] then
                has[id].rare = rare
                return
            end
            CS:LoadItem(id)
            has[id] = { id = id, name = CS:ItemName(id) or CS:QuestieItemName(id) or ("Item " .. id), k = tierPool.k, rare = rare,
                chance = drops and math.min(drops / tierPool.k, 1) * 100 }
            list[#list + 1] = has[id]
        end
        for id, drops in pairs(tierPool.items) do Add(id, drops) end
        if CS:SkillOf(CS.CharKey(), "Enchanting") then
            for id, rules in pairs(CS.DISENCHANT_RULES) do
                for _, r in ipairs(rules) do
                    -- one band of a rule can span two tiers, and the last one is open-ended
                    if r[1] == tier[1] and r[2] <= tier[3] and r[3] >= tier[2] then Add(id, nil, r[4]) end
                end
            end
        end
        local kind, levels = TierName(tier, class)
        AddText(("%s%s|r for %s %s these chances."):format(ITEM_QUALITY_COLORS[tier[1]].hex, kind, levels,
            class == 2 and "share" or "shares"))
        if #list == 0 then return AddText(GREY .. "Nobody has counted a disenchant of this type yet.|r") end
        table.sort(list, function(a, b)
            if (a.chance or -1) ~= (b.chance or -1) then return (a.chance or -1) > (b.chance or -1) end
            return a.name < b.name
        end)
        local columns = { { function(e) return Lower(e.name) end }, nil, nil,
            { function(e) return CS.RateFloor(e.chance and e.chance / 100, e.k) end, true }, nil, default = 4 }
        ApplySort(list, "disenchantsInto", columns)
        local rows = {}
        for i, e in ipairs(list) do
            local color = QualityColor(e.id)
            local tip = { e.name, e.chance and ("%s over %d disenchanted"):format(CS.ChanceText(e.chance), e.k) or "Nobody has counted it yet" }
            if e.chance then
                tip[#tip + 1] = tierPool.own > 0 and ("%d of those are your own"):format(tierPool.own)
                    or "All counted by other players"
            end
            if e.rare then tip[#tip + 1] = "Only now and then" end
            tip[#tip + 1] = GOLD .. "Click to see where else it comes from|r"
            rows[i] = { cells = { color and (color.hex .. e.name .. "|r") or e.name, "", "",
                e.chance and GOLD .. CS.ChanceText(e.chance) .. "|r" or (GREY .. "no data|r"),
                e.chance and ("%s(%d)|r"):format(GREY, e.k) or "" }, tip = tip, item = e.id, lookup = e.id }
        end
        AddTable({ "Material", "", "", "Chance", "" }, rows, SOURCE_COLUMNS, "disenchantsInto", "sources", nil, columns)
    end
end

-- Which items an enchanter disenchants for it, by quality and item level; only enchanters see it
local function AddDisenchantRule(itemID)
    local rules = CS.DISENCHANT_RULES[itemID]
    if not rules or not CS:SkillOf(CS.CharKey(), "Enchanting") then return false end
    AddHeading(("Disenchanted from %d item type%s"):format(#rules, #rules == 1 and "" or "s"), "enchant")
    for _, r in ipairs(rules) do
        local color = ITEM_QUALITY_COLORS[r[1]]
        AddText(("%s%s items|r for %s%s"):format(color.hex, QUALITY_NAME[r[1]], TierLevels(r[2], r[3]),
            r[4] and ", now and then" or ""))
    end
    -- this character's own gear that gives it; the addon reads item level the tooltip hides
    local mine, rows = CS.data.items[CS.CharKey()] or {}, {}
    for _, place in ipairs({ { "bagGear", "Bags" }, { "bankGear", "Bank" } }) do
        for id, n in pairs(mine[place[1]] or {}) do
            local name, _, quality, level = C_Item.GetItemInfo(id)
            for _, r in ipairs(CS:CanDisenchant(id) and rules or {}) do
                if r[1] == quality and level >= r[2] and level <= r[3] then
                    rows[#rows + 1] = { cells = { ITEM_QUALITY_COLORS[quality].hex .. name .. "|r",
                        GREY .. place[2] .. (n > 1 and (" " .. n) or "") .. "|r" }, tip = { name, r[4] and
                        "Gives it now and then" or nil }, name = name, item = id }
                    break
                end
            end
        end
    end
    if #rows > 0 then
        table.sort(rows, function(a, b) return a.name < b.name end)
        AddHeading(("In your bags and bank, %d item%s"):format(#rows, #rows == 1 and "" or "s"), "pickup")
        AddTable(nil, rows, { nil, "RIGHT" }, "deGear")
    end
    return true
end

-- A class ability that makes it: a warlock's Drain Soul gives a Soul Shard
local function AddAbility(itemID)
    local a = CS.ABILITY_SOURCES[itemID]
    if not a then return false end
    AddHeading("Made by a class ability", "cast")
    cursor = cursor - 2
    local name = C_Spell.GetSpellName(a[1]) or ("spell " .. a[1])
    local slot = AddSlot(nil, a[1], name .. "\n" .. GREY .. ("A %s ability|r"):format(a[2]))
    slot:SetPoint("TOPLEFT", 0, Px(cursor))
    slot.Text:SetWidth(DETAIL_W - SLOT - 20)
    cursor = cursor - SLOT - 8
    return true
end

-- An item as a slot with its quality-coloured name and a grey note: hover for its tooltip, click for its page
local function ItemSlotLine(itemID, note, col)
    CS:LoadItem(itemID)
    local name, q = CS:ItemName(itemID) or ("item " .. itemID), QualityColor(itemID)
    local slot = AddSlot(itemID, nil, (q and (q.hex .. name .. "|r") or name) .. "\n" .. GREY .. note .. "|r")
    slot:SetPoint("TOPLEFT", col * REAGENT_COL, Px(cursor))
    slot.Text:SetWidth(REAGENT_COL - SLOT - 20)
end

-- Items whose use makes it: the Salt Shaker refines Deeprock Salt, essences turn lesser or greater. Each device:
-- { item, spell, skill, rank, reagent, count, consumed }
local function AddDevice(itemID)
    local d = CS.BUILTIN_DEVICES and CS.BUILTIN_DEVICES[itemID]
    if not d then return false end
    AddHeading(#d > 7 and "Made with items" or "Made with an item", "repair")
    cursor = cursor - 2
    for i = 1, #d, 7 do
        local device, skill, rank, reagent, count, consumed = d[i], d[i + 2], d[i + 3], d[i + 4], d[i + 5], d[i + 6]
        if reagent == device then
            -- the essences: combining spends the one used as well
            ItemSlotLine(device, ("%d used up each time"):format(count + consumed), 0)
        else
            local note = rank > 0 and ("Needs %s %d"):format(skill, rank) or consumed == 1 and "Used up each time"
                or "Use it"
            ItemSlotLine(device, note, 0)
            if reagent > 0 then ItemSlotLine(reagent, ("%d used up each time"):format(count), 1) end
        end
        cursor = cursor - REAGENT_STEP
    end
    return true
end

local function AddFishing(itemID)
    local list = Keep(CS:FishZones(itemID), function(z) return Passes({ z.zone }) end)
    if #list == 0 then return false end
    local columns = { { function(z) return Lower(z.zone) end },
        { function(z) local s = CS:FishSkill(z.zone) return s and s[1] or 999 end }, nil, { function(z) return z.n end, true } }
    ApplySort(list, "fishing", columns)
    local c, rank = CS.DIFFICULTY_COLOR, (CS.data.skills[CS.CharKey()] or {}).Fishing
    local rows = {}
    for i = 1, math.min(#list, TableLimit("fishing")) do
        local z = list[i]
        local tip = { z.zone, z.n > 0 and ("Caught here %d time%s"):format(z.n, z.n == 1 and "" or "s")
            or "Known fishing zone, no catches counted yet" }
        if z.n > 0 then tip[3] = z.own > 0 and ("%d of those are your own"):format(z.own) or "All counted by other players" end
        -- red while nothing bites, yellow while some fish get away
        local skill, how = CS:FishSkill(z.zone), ""
        if skill then
            local catch, clean = CS.FishCatch(skill[1])
            local color = rank and (rank < catch and c.learn or rank < clean and c.yellow or c.green)
            how = ("%sFishing|r %s%d%s"):format(GREY, color or "", catch, color and "|r" or "")
            tip[#tip + 1] = ("Fish bite from %d, none get away from %d"):format(catch, clean)
            for j = 2, #skill, 2 do
                local area = C_Map.GetAreaInfo(skill[j])
                local from, to = CS.FishCatch(skill[j + 1])
                if area then tip[#tip + 1] = ("%s: from %d, none get away from %d"):format(area, from, to) end
            end
            if rank then
                tip[#tip + 1] = ("%s|r (Fishing %d)"):format(rank < catch and (c.learn .. "You need " .. (catch - rank) .. " more skill")
                    or rank < clean and (c.yellow .. "Some fish get away from you") or (c.green .. "No fish get away from you"), rank)
            end
        end
        rows[#rows + 1] = { cells = { ZoneCell({ z.zone }), how, "", z.n > 0 and tostring(z.n) or (GREY .. "none yet|r"), "" },
            tip = tip }
    end
    AddHeading(("Fished in %d zone%s"):format(#list, #list == 1 and "" or "s"), "fishing")
    AddTable({ "Zone", "Skill", "", "Caught", "" }, rows, SOURCE_COLUMNS, "fishing", "sources", #list, columns)
    return true
end

-- An item's creature list, kept per table until the counts change: a pane redraws on every loot, and rebuilding 1,700
-- entries each time made megabytes of garbage. Entries keep what Complete fills in. Only the 20 tables used last are
-- kept, most recent last in order, and the shown page's: 250 pages held 10 MB. One table, as this file has no locals
-- to spare
local dropLists = { lists = {}, order = {}, shown = {} }

local function DropList(itemID, qs, key, reading)
    local slot, kept = key .. itemID, dropLists
    if kept.version ~= CS.countsVersion then kept.version, kept.lists, kept.order = CS.countsVersion, {}, {} end
    local order = kept.order
    for i = #order, 1, -1 do
        if order[i] == slot then
            table.remove(order, i)
            break
        end
    end
    order[#order + 1] = slot
    if not reading then kept.shown[slot] = true end
    if #order > 20 then
        local oldest = 1
        while kept.shown[order[oldest]] do oldest = oldest + 1 end
        kept.lists[table.remove(order, oldest)] = nil
    end
    local lists = kept.lists -- counts that change during a pause start others: this one is then left behind
    kept = lists[slot]
    if kept and kept.qs == qs then return kept.list end
    local byNpc, list = {}, {}
    for _, e in ipairs(qs and qs.drops or {}) do
        local entry = { npc = e.npc, name = e.name, level = e.level, rank = e.rank, zones = e.zones, pin = e.pin,
            main = e.main, source = e.lazy and e or nil }
        byNpc[e.npc] = entry
        list[#list + 1] = entry
    end
    for _, r in ipairs(CS:GetDropRates(itemID) or {}) do
        local entry = byNpc[r.npc]
        if not entry then
            entry = { npc = r.npc, name = r.name, zones = {}, pin = CS:GetPin(r.npc) }
            byNpc[r.npc] = entry
            list[#list + 1] = entry
        end
        entry.chance, entry.kills, entry.own = r.chance, r.kills, r.own
    end
    for from = 1, #list, reading and 200 or math.max(#list, 1) do
        if reading then reading() end
        CS:FillDropMisses(itemID, reading and { unpack(list, from, math.min(from + 199, #list)) } or list)
    end
    -- QuestieDB has no spawns for many Forever creatures; the built-in places, then its main zone, fill in
    for i, e in ipairs(list) do
        if reading and i % 50 == 0 then reading() end
        if e.zones and #e.zones == 0 then e.zones = CS:GetPlaces(e.npc) end
        if e.zones and #e.zones == 0 then e.zones = CS:NpcZones(e.npc) or {} end
    end
    lists[slot] = { qs = qs, list = list }
    return list
end

-- A creature's row in a drop table, kept on its entry until the entry changes
local function DropRow(e)
    local name = e.rank and (e.name .. GOLD .. " " .. e.rank .. "|r") or e.name
    -- rate and corpse count in their own right-aligned columns, so digits and % signs line up
    local chance = e.chance and (e.chance > 0 and GOLD or GREY) .. CS.ChanceText(e.chance) .. "|r"
        or GREY .. (e.unlooted and "not looted yet|r" or "no data|r")
    local corpses = e.chance and ("%s(%d)|r"):format(GREY, e.kills) or ""
    local tip = { e.name }
    if e.rank then tip[#tip + 1] = e.rank end
    if e.level then tip[#tip + 1] = "Level " .. e.level end
    ZoneTip(tip, e.zones)
    tip[#tip + 1] = e.unlooted and "Nobody has looted it yet" or not e.chance and "No measured drop rate yet"
        or e.chance > 0 and ("%s over %d corpses looted"):format(CS.ChanceText(e.chance), e.kills)
        or ("None in %d corpse%s looted"):format(e.kills, e.kills < 2 and "" or "s")
    if e.own and e.own > 0 then tip[#tip + 1] = ("%d of those corpses are your own"):format(e.own) end
    e.row = { cells = { name, e.level and tostring(e.level) or "", ZoneCell(e.zones), chance, corpses }, tip = tip,
        pin = e.pin, at = e, creature = e.npc }
    return e.row
end

-- Every creature that drops an item, best measured rate first, then this zone's, then by name; nothing is cut, but the
-- ones nobody got it from wait behind a line of their own. heading formats the count ("Recipe dropped by %d creature%s"
-- when nil); key names the table. With reading, a pause, the first rows are read and nothing is drawn
local function AddDrops(itemID, qs, heading, key, reading)
    key = key or "drops"
    local list = DropList(itemID, qs, key, reading)
    if #list == 0 then return false end
    local here = CS.ZoneHereShown()
    -- a light entry's main zone stands in for its places until a row shows it
    local function ZoneOf(e) return e.zones and e.zones[1] or e.main end
    local all = list
    -- what players saw is asked again only when the generation moves: every Show more asked it of every shown row
    local generation = CS:SeenGeneration()
    -- the game data's zones of a light entry with the rest it lacks
    local function Known(e)
        if e.source then
            CS:FillDropper(e.source)
            e.zones, e.pin, e.level, e.rank, e.source = e.source.zones, e.source.pin, e.source.level, e.source.rank, nil
            e.askedPin = true
        end
        return e.zones
    end
    local function Fill(e)
        Known(e)
        if not e.level and not e.levelAsked then
            local level, rank = CS:NpcLevel(e.npc)
            e.level, e.rank, e.levelAsked = level, e.rank or rank, true
        end
        -- a new table once anyone, or a look of ours, adds to what was seen
        local seen = CS:SeenNpc(e.npc)
        if e.seen ~= seen then
            e.seen = seen
            FillSeen(e, e.npc, seen)
        end
        e.generation = generation
    end
    local columns, sortBy, descending, value
    local bySeen -- the order follows what players saw: a level or zone sort, or the switches
    -- a row's cells are built again only once something on it changed; the game's own name can arrive any time
    local function Complete(e)
        local zone, name, wasLevel, wasRank, wasPin, wasZones = ZoneOf(e), e.name, e.level, e.rank, e.pin, e.zones
        if e.generation ~= generation or e.source then Fill(e) end
        if e.name == "NPC " .. e.npc then e.name = CS:SeenNpcName(e.npc) or e.name end
        if e.name ~= name or not bySeen and ZoneOf(e) ~= zone then
            all.sorted[e.part], all.changes[e.part] = nil, all.changes[e.part] + 1
        end
        if e.zones ~= wasZones or e.name ~= name or e.level ~= wasLevel or e.rank ~= wasRank or e.pin ~= wasPin then
            e.row = nil
        end
    end
    -- the zone and level a row would show, asked of every row by the sorts and switches: read whole, they took 345 ms
    local function FirstZone(e)
        if e.generation == generation then return e.zones[1] end
        return CS:RowZone(e.npc, function() return Known(e) end)
    end
    local function LevelOf(e)
        if e.generation == generation then return e.level end
        if e.gameLevel == nil then e.gameLevel = CS:NpcLevel(e.npc) or false end
        return CS.SeenLevel(e.level or e.gameLevel or nil, CS:SeenNpcLevels(e.npc))
    end
    columns = { { function(e) return Lower(e.name) end }, { function(e) return (CS.LevelRange(LevelOf(e))) end },
        { function(e) return Lower(FirstZone(e)) end }, { function(e) return CS.RateFloor(e.chance and e.chance / 100, e.kills) end, true },
        { function(e) return e.chance and e.kills end, true }, default = 4 }
    sortBy, descending, value = SortChoice(key, columns)
    bySeen = sourceFilter ~= nil or sortBy == 2 or sortBy == 3
    -- creatures nobody got it from wait behind a line, and those nobody looted too, but not on a recipe's page, whose
    -- rare drop few have seen, nor where nobody looted any of them: that list is all there is to show
    if not all.listed then
        local measured = false
        for _, e in ipairs(all) do measured = measured or key == "reagentDrops" and e.chance ~= nil end
        all.listed, all.misses, all.changes = {}, {}, { listed = 0, misses = 0 }
        for _, e in ipairs(all) do
            e.part = (e.chance == 0 or measured and not e.chance) and "misses" or "listed"
            table.insert(all[e.part], e)
        end
    end
    -- the order is kept until the zone, the sort or a shown row's name or zone changes, one by what players saw until
    -- that does: sorted by level, Aquamarine's 1,900 creatures took 43 ms a redraw. No zone here (a cave the map can't
    -- place) keys an order of its own
    local order = table.concat({ tostring(here), sortBy, tostring(descending), bySeen and generation or "",
        sourceFilter and sourceFilter.zone or "", sourceFilter and sourceFilter.level or "" }, "|")
    if all.order ~= order then all.order, all.sorted = order, {} end
    local function Fits(e)
        if e.generation == generation then return Passes(e.zones, e.level) end
        return Passes(function(zone) return CS:RowInZone(e.npc, zone, function() return Known(e) end) end,
            function() return LevelOf(e) end)
    end
    -- one part's rows as the table lists them; pause, if given, is called between creatures
    local function Sorted(part, pause)
        local sorted, changes = all.order == order and all.sorted[part], all.changes[part]
        if sorted then return sorted end
        sorted = {}
        local values, first = {}, {}
        -- each row's own zone settles ties, or the order changed once more rows were read
        local function IsHere(e)
            if first[e] == nil then
                local zone
                if bySeen then zone = FirstZone(e) else zone = ZoneOf(e) end
                first[e] = zone == here
            end
            return first[e]
        end
        for _, e in ipairs(all[part]) do
            if bySeen and e.name == "NPC " .. e.npc then Complete(e) end
            if not sourceFilter or Fits(e) then
                sorted[#sorted + 1], values[e] = e, value(e)
                if pause then IsHere(e) end
            end
            if pause then pause() end
        end
        table.sort(sorted, function(a, b)
            local x, y = values[a], values[b]
            if x ~= y then
                if x == nil or y == nil then return y == nil end
                if descending then return x > y end
                return x < y
            end
            if (a.chance or -1) ~= (b.chance or -1) then return (a.chance or -1) > (b.chance or -1) end
            local ah, bh = IsHere(a), IsHere(b)
            if ah ~= bh then return ah end
            if a.name ~= b.name then return a.name < b.name end
            return a.npc < b.npc
        end)
        -- a draw during a pause may have changed a row, or moved on to another order
        if all.order == order and all.changes[part] == changes then all.sorted[part] = sorted end
        return sorted
    end
    local open = expanded[key .. "MissesOpen"]
    if reading then
        -- the rows a draw shows, in order again when one's name or zone, only now read, changed it
        local function Read(part, limit)
            for _ = 1, 3 do
                local rows = Sorted(part, reading)
                for i = 1, math.min(#rows, limit) do
                    Complete(rows[i])
                    reading()
                end
                if all.sorted[part] == rows then return end
            end
        end
        Read("listed", TableLimit(key))
        if sourceFilter or open then Read("misses", open and TableLimit(key .. "Misses") or 0) end
        return
    end
    -- those behind the line are put in order once it opens, or in spare frames: most of Aquamarine's
    local listed, misses = Sorted("listed"), all.misses
    if sourceFilter or open then misses = Sorted("misses") end
    if #listed + #misses == 0 then return false end
    local function Table(header, part, tableKey)
        local rows = {}
        for i = 1, math.min(#part, TableLimit(tableKey)) do
            local e = part[i]
            Complete(e)
            rows[#rows + 1] = e.row or DropRow(e)
        end
        Ahead(part, #rows, TABLE_MORE, NpcOf)
        AddTable(header, rows, SOURCE_COLUMNS, tableKey, "sources", #part, header and columns)
    end
    if #listed > 0 then
        AddHeading((heading or "Recipe dropped by %d creature%s"):format(#listed, #listed == 1 and "" or "s"), "attack")
        Table({ "Creature", "Level", "Zone", "Chance", "" }, listed, key)
    else
        AddHeading("Drops from creatures (none recorded yet)", "attack")
    end
    AddMisses(key, #listed, misses, "creature", "Said to drop it, but no player got it from them", Table, NpcOf,
        not sourceFilter and function(pause)
            local ids = {}
            for i, e in ipairs(Sorted("misses", pause)) do ids[i] = e.npc end
            return ids
        end)
    return true
end

-- Adds a vendor or trainer row's prices to its tooltip, dearest first, each with the reputation and Bartering it takes
local function PriceTip(tip, v)
    local lines = {}
    for _, p in ipairs(v.prices or {}) do lines[#lines + 1] = p end
    table.sort(lines, function(a, b) return a.copper > b.copper end)
    for _, p in ipairs(lines) do
        local needs = CS:PriceNeeds(p, v.id)
        -- two columns: a wrapped line can part the coins from their amounts
        tip[#tip + 1] = { "|cffcccccc" .. (needs and "Requires " .. needs or "Price") .. "|r", CS.PriceText(p) }
        if not p.tier then tip[#tip + 1] = "Reputation for this price not recorded" end
    end
    if v.cost then
        tip[#tip + 1] = { "|cffcccccc" .. (lines[1] and "Also costs" or "Costs") .. "|r", CS.CostText(v.cost, true) }
    end
    if v.limited then tip[#tip + 1] = "Limited stock: can sell out, restocks over time" end
end

-- Vendors of an item, this faction only: what players saw (with price) joined with QuestieDB's list; heading takes the
-- count. With reading, a pause, the first rows are read and nothing is drawn
local function AddVendors(itemID, qs, heading, reading)
    local byNpc, list = {}, {}
    for _, v in ipairs(CS:GetVendors(itemID) or {}) do
        local entry = { name = v.name, zones = v.zone and { v.zone } or {}, pin = v.pin }
        byNpc[v.npc] = entry
        list[#list + 1] = entry
    end
    local notSold, held = CS:NotSoldBy(itemID), {}
    local function Listed(e)
        local entry = { name = e.name, zones = e.zones, pin = e.pin }
        byNpc[e.npc] = entry
        list[#list + 1] = entry
    end
    for _, e in ipairs(qs and qs.vendors or {}) do
        local entry = byNpc[e.npc]
        if entry then
            if #entry.zones == 0 then entry.zones = e.zones end
            entry.pin = entry.pin or e.pin
        elseif notSold[e.npc] then
            held[#held + 1] = e
        elseif not (e.givesIt and CS:StoreLacks(e.npc, itemID)) then
            Listed(e)
        end
    end
    -- a vendor only players have seen joins the list when this character can buy there
    local function Seen(npc, name, visited)
        if byNpc[npc] or not CS:CanBuyFrom(npc, visited) then return end
        local entry = { name = name or CS:NpcName(npc) or CS:GameNpcName(npc) or ("NPC " .. npc),
            zones = CS:GetPlaces(npc), pin = CS:GetPin(npc) }
        byNpc[npc] = entry
        list[#list + 1] = entry
    end
    local seen, own = CS:SeenPrices(itemID)
    for npc, p in pairs(seen) do
        Seen(npc, p[3], own[npc] ~= nil)
        if reading then reading() end
    end
    local costs, ownCosts = CS:VendorCosts(itemID)
    for npc, c in pairs(costs) do Seen(npc, c.name, ownCosts[npc] ~= nil) end
    -- vendors recorded without it come back when no other is left: a doubtful row beats none
    if #list == 0 then
        for _, e in ipairs(held) do Listed(e) end
    end
    if #list == 0 then return false end
    local prices, limited = CS:VendorPrices(itemID), CS:VendorsLimited(itemID)
    if reading then reading() end
    for npc, entry in pairs(byNpc) do
        local p, cost = CS:PickPrice(prices[npc], npc), costs[npc]
        entry.id, entry.prices, entry.cost, entry.limited = npc, prices[npc], cost, limited[npc] == true
        entry.price = p and cost and (CS.Money(p.copper) .. " " .. CS.CostText(cost)) or p and CS.PriceText(p)
            or cost and CS.CostText(cost) or ""
        -- one asking tokens sorts after those asking money alone
        entry.unit = p and not cost and p.copper / p.stack or nil
        entry.label = p and CS.PriceLabel(p.tier, p.bartering)
        if #entry.zones == 0 then entry.zones = CS:NpcZones(npc) or {} end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    local key = heading and "buy" or "vendors"
    local columns = { { function(v) return Lower(v.name) end }, nil, { function(v) return Lower(v.zones[1]) end },
        { function(v) return v.unit end } }
    -- rows past the fold read nothing players saw: Leaded Vial's 57 vendors took 20 ms after an arrival. The zone
    -- switch and a zone sort need every row's zones: those alone are read then, and the rest of the rows drawn
    local every = sourceFilter or SortChoice(key, columns) == 3
    if every and #list <= TableLimit(key) then
        for _, v in ipairs(list) do FillSeen(v, v.id) end
    elseif every then
        for _, v in ipairs(list) do v.listed, v.zones = v.zones, WithSeen(CS:SeenNpcZones(v.id), v.zones) end
    end
    list = Keep(list, function(v) return Passes(v.zones) end)
    if #list == 0 then return false end
    ApplySort(list, key, columns)
    if reading then
        for i = 1, math.min(#list, TableLimit(key)) do
            CS:SeenNpc(list[i].id)
            reading()
        end
        return
    end
    AddHeading((heading or "Recipe sold by %d vendor%s"):format(#list, #list == 1 and "" or "s"), "buy")
    local rows = {}
    for i = 1, math.min(#list, TableLimit(key)) do
        local v = list[i]
        if v.listed or not every then
            v.zones = v.listed or v.zones
            FillSeen(v, v.id)
        end
        local tip = { v.name }
        ZoneTip(tip, v.zones)
        PriceTip(tip, v)
        rows[#rows + 1] = { cells = { v.name, "", ZoneCell(v.zones), v.price, v.label and (GREY .. v.label .. "|r") or "" },
            tip = tip, pin = v.pin }
    end
    AddTable({ "Vendor", "", "Zone", "Price", "" }, rows, SOURCE_COLUMNS, key, "sources", #list, columns)
    return true
end

-- Quests that teach a recipe or reward an item (a recipe's item): name, who gives it and where; one per quest id
local function AddQuests(recipeID, qs, teach, heading)
    local list, seen = {}, {}
    local function Take(q)
        if not seen[q.quest] then
            list[#list + 1] = q
            seen[q.quest] = true
        end
    end
    for _, q in ipairs(recipeID and CS:GetRecipeQuests(recipeID) or {}) do Take(q) end
    -- then the item sources' quests and the ones players saw offering the item
    for _, q in ipairs(qs and qs.quests or {}) do Take(q) end
    for _, q in ipairs(teach and teach > 0 and CS:SeenQuests(teach) or {}) do Take(q) end
    list = Keep(list, function(q) return Passes({ q.zone }) end)
    if #list == 0 then return false end
    AddHeading(heading and heading:format(#list, #list == 1 and "" or "s") or #list == 1 and "Quest"
        or ("%d quests"):format(#list), "quest")
    local rows = {}
    for _, q in ipairs(list) do
        -- the opposite faction's quests (listed with the setting on) are greyed
        local name = (q.opposite and GREY or "") .. q.name .. (q.opposite and "|r" or "")
            .. (q.level and (GREY .. " (" .. q.level .. ")|r") or "")
        local tip = { q.name, q.giver and ("Given by " .. q.giver) or "Giver not recorded" }
        if q.zone then tip[#tip + 1] = "In " .. q.zone end
        if q.level then tip[#tip + 1] = "Level " .. q.level end
        if q.opposite then tip[#tip + 1] = "Only the opposite faction gets this quest" end
        rows[#rows + 1] = { cells = { name, q.giver or (GREY .. "unknown|r"), q.zone or (GREY .. "unknown|r") },
            tip = tip, pin = q.pin }
    end
    AddTable({ "Quest", "Given by", "Zone" }, rows, nil, "quests")
    return true
end

-- likely: no one saw this recipe taught, so the profession's trainers who teach its level stand in, said so
local function AddTrainers(recipeID, likely)
    local list = likely and CS:LikelyTrainers(recipeID) or not likely and CS:GetTrainers(recipeID)
    if not list then return false end
    -- a trainer listed without a map (players' records) still has its built-in or QuestieDB place
    for _, t in ipairs(list) do
        local seen = { zones = t.zone and { t.zone } or CS:GetPlaces(t.npc), pin = t.pin }
        if #seen.zones == 0 then seen.zones = CS:NpcZones(t.npc) or {} end
        FillSeen(seen, t.npc)
        t.zone, t.pin = seen.zones[1], seen.pin
    end
    -- by zone once every zone is known, then name, as the drop table breaks its ties
    table.sort(list, function(a, b)
        if (a.zone or "~") ~= (b.zone or "~") then return (a.zone or "~") < (b.zone or "~") end
        if a.name ~= b.name then return a.name < b.name end
        return a.npc < b.npc
    end)
    if likely then
        AddHeading(("Likely taught by %d %s trainer%s"):format(#list, CS.recipes[recipeID].p, #list == 1 and "" or "s"),
            "trainer")
        AddText(GREY .. "Not seen taught yet; these teach recipes of this level or higher.|r")
    else
        AddHeading(("Taught by %d trainer%s"):format(#list, #list == 1 and "" or "s"), "trainer")
    end
    local rows = {}
    -- likely trainers show no price: none was seen for this recipe
    local prices = likely and {} or CS:TrainerPrices(recipeID, list)
    for _, t in ipairs(list) do
        local p = CS:PickPrice(prices[t.npc], t.npc)
        local label = p and CS.PriceLabel(p.tier, p.bartering)
        local tip = { t.name, t.zone or "Zone not recorded" }
        PriceTip(tip, { id = t.npc, prices = prices[t.npc] })
        rows[#rows + 1] = { cells = { t.name, "", t.zone or (GREY .. "unknown|r"), p and CS.PriceText(p) or "",
            label and (GREY .. label .. "|r") or "" }, tip = tip, pin = t.pin }
    end
    AddTable(nil, rows, SOURCE_COLUMNS, "trainers", "sources")
    return true
end

-- Zone names from a flat area, faction[, level] list, keeping this character's faction only
local function AreaList(list, perEntry, withLevel)
    local mine = CS.PlayerFaction()
    local out, seen = {}, {}
    for i = 1, #list, perEntry do
        if CS.ForMe(list[i + 1], mine) then
            local area = list[i]
            local name = (area > 0 and C_Map.GetAreaInfo(area)) or "an unknown zone"
            if withLevel and list[i + 2] > 0 then name = name .. " (level " .. list[i + 2] .. ")" end
            if not seen[name] then
                seen[name] = true
                out[#out + 1] = name
            end
        end
    end
    return table.concat(out, ", ")
end

-- One character's standing with a recipe: knows it, can learn it, or how much skill is missing; you: said to the player
local function SkillStatus(recipeID, rec, char, you)
    local known = rawget(CS.data.known, char)
    if known and known[recipeID] then return you and "know it" or "knows it" end
    local diff, rank = CS:Difficulty(recipeID, char)
    if not rank then return nil end
    local learn = CS:SkillRange(recipeID)
    if diff == "learn" then
        return ("%s%s %d more skill|r (%s %d)"):format(RED, you and "need" or "needs", learn - rank, rec.p, rank)
    end
    local need, reached = CS:LevelNeeded(recipeID), CS:LevelReached(char, recipeID)
    if reached == false then
        local level = char == CS.CharKey() and UnitLevel("player") or CS.data.levels[char]
        return ("%s%s level %d|r (level %d)"):format(RED, you and "need" or "needs", need, level)
    elseif reached == nil then
        return ("%scan learn it from level %d|r"):format(GREY, need)
    end
    return ("%scan learn it now|r (%s %d)"):format(CS.DIFFICULTY_COLOR[diff or ""] or "", rec.p, rank)
end

-- The skill colours, then where this character and each alt with the profession stand
function AddSkill(recipeID, rec)
    local learn, yellow, green, grey = CS:SkillRange(recipeID)
    local c = CS.DIFFICULTY_COLOR
    if yellow then
        -- a poison asks no skill: the client's rank 1
        if CS:LevelNeeded(recipeID) then learn = math.max(learn, 1) end
        AddText(("Skill  %s%d|r  %s%d|r  %s%d|r  %s%d|r"):format(c.orange, learn, c.yellow, yellow, c.green, green, c.grey, grey))
    end
    local me = CS.CharKey()
    local mine = SkillStatus(recipeID, rec, me, true)
    AddText(mine and ("You " .. mine) or (GREY .. "You don't have " .. (rec.p or "this profession") .. "|r"))
    local alts = {}
    for char in pairs(CS.data.skills) do
        local status = char ~= me and SkillStatus(recipeID, rec, char)
        if status then alts[#alts + 1] = (char:match("^[^-]+") or char) .. ": " .. status end
    end
    table.sort(alts)
    for _, line in ipairs(alts) do AddText(line) end
end

-- A class spell that uses reagents: who learns it and at what level
local function AddClassSpell(recipeID, rec, level)
    AddSection("How to learn it")
    AddText(("%s spell, taught by %s trainers from level %d"):format(rec.p, rec.p, level))
    if CS.ClassName() == rec.p then
        local mine = UnitLevel("player")
        AddText(mine >= level and "You can learn it" or ("You can learn it %sat level %d|r (you are %d)"):format(RED, level, mine))
    end
end

-- Where players learned it with no trainer, recipe item or quest: an object (a book on the ground) or an NPC's gossip
local function AddLearnedAt(recipeID)
    local list = {}
    for _, e in ipairs(CS:LearnedAt(recipeID)) do
        local zones, best = {}, nil
        for zone, n in pairs(e.zones) do
            if not best or n > e.zones[best] then best = zone end
        end
        if best then zones[1] = best end
        if #zones == 0 and e.npc then zones = CS:GetPlaces(e.npc) end
        -- a known name first: a player's can be in another language
        e.name = e.npc and CS:NpcName(e.npc) or e.name or e.npc and CS:GameNpcName(e.npc)
        e.zone, e.pin = zones[1], CS.PinIn(zones, e.pin, e.npc and CS:GetPin(e.npc) or nil)
        list[#list + 1] = e
    end
    list = Keep(list, function(e) return Passes({ e.zone }) end)
    if #list == 0 then return false end
    table.sort(list, function(a, b) return (a.name or "~") < (b.name or "~") end)
    AddHeading("Learned in the world", "interact")
    local rows = {}
    for _, e in ipairs(list) do
        local tip = { e.name or "Not named", "Players learned it here, with no trainer, recipe item or quest" }
        if e.zone then tip[#tip + 1] = "In " .. e.zone end
        rows[#rows + 1] = { cells = { e.name or (GREY .. "not named|r"), e.zone or (GREY .. "unknown|r") }, tip = tip,
            pin = e.pin }
    end
    AddTable({ "From", "Zone" }, rows, nil, "learned")
    return true
end

-- The trainers of a recipe, or which kind teaches it where none is recorded; false when trainers don't
local function AddTaughtBy(recipeID, rec, info)
    if AddTrainers(recipeID) then return true end
    if not info.how:find("t") then return false end
    -- special trainers (a specialization, Shadoweave) have none recorded; say which kind teaches it
    local special = CS.BUILTIN_TRAINED_BY and CS.BUILTIN_TRAINED_BY[recipeID]
    special = type(special) == "string" and special or nil
    AddText((rec.p == "Poisons" and "Taught by Rogue trainers" or special and ("Taught by %s trainers"):format(special)
        or "Trainer") .. (info.cost > 0 and ("  " .. Money(info.cost)) or ""))
    AddTrainers(recipeID, true)
    return true
end

local function AddLearn(recipeID, rec)
    local classLevel = CS.BUILTIN_CLASS and CS.BUILTIN_CLASS[recipeID]
    if classLevel then return AddClassSpell(recipeID, rec, classLevel) end
    AddSection("How to learn it")
    local info = CS:GetLearnInfo(recipeID)
    if not info then
        AddText(GREY .. "Not recorded in the built-in data.|r")
        return
    end
    local how = info.how
    if info.teach > 0 and SumsPending() then return end
    if info.teach > 0 and not CS:TrainerInstead(info.teach) then
        local name = CS:ItemName(info.teach) or "Recipe item"
        local tq = QualityColor(info.teach)
        if tq then name = tq.hex .. name .. "|r" end
        local slot = AddSlot(info.teach, nil, name .. (info.bound and (GREY .. "  (binds when picked up)|r") or ""))
        slot:SetPoint("TOPLEFT", 0, Px(cursor))
        slot.Text:SetWidth(DETAIL_W - SLOT - 20)
        cursor = cursor - SLOT - 8
    end
    if info.skill > 0 then AddText(("Requires %s (%d)"):format(rec.p or "?", info.skill)) end
    if CS:LevelNeeded(recipeID) then AddText(("Requires level %d"):format(CS:LevelNeeded(recipeID))) end
    AddSkill(recipeID, rec)
    -- your side's standing only, unless the recipe is the other side's alone (listed with Show opposite faction)
    local mineOnly = false
    for i = 1, #info.rep, 2 do mineOnly = mineOnly or CS:ForMyFaction(info.rep[i]) end
    for i = 1, #info.rep, 2 do
        if not mineOnly or CS:ForMyFaction(info.rep[i]) then
            local fdata = C_Reputation.GetFactionDataByID(info.rep[i])
            local standing = _G["FACTION_STANDING_LABEL" .. info.rep[i + 1]] or info.rep[i + 1]
            -- the client names only factions in this character's reputation list, not the other side's
            local name = fdata and fdata.name or CS.BUILTIN_FACTION_NAMES and CS.BUILTIN_FACTION_NAMES[info.rep[i]]
            AddText(("Requires %s with %s"):format(standing, name or ("faction " .. info.rep[i])))
        end
    end
    if info.favor > 0 then AddText(("Costs %d Merchant's Favor"):format(info.favor)) end
    if info.side > 0 then AddText(FACTION_NAME[info.side] .. " only") end
    -- poisons are the rogue's class skill: one comes with the skill, the rest from rogue trainers
    local poisons = rec.p == "Poisons"
    if how:find("a") then
        AddText(poisons and "Learned with the Poisons skill" or "Learned automatically with the profession")
    end
    if how:find("l") then
        local with = CS.BUILTIN[CS.BUILTIN_LEARNED_WITH[recipeID]]
        AddText("Learned automatically with " .. (with and with[1] or "another recipe"))
    end

    local qs = info.teach > 0 and CS:GetItemSources(info.teach) or nil
    local shown = AddTaughtBy(recipeID, rec, info)
    if info.teach > 0 and CS.BUILTIN_AH and CS.BUILTIN_AH[info.teach] then
        AddHeading("Bought from the auction house", "buy")
        AddText("Seen for sale there. Either faction can buy it.")
        shown = true
    end
    if info.teach > 0 and AddVendors(info.teach, qs) then
        shown = true
    elseif how:find("v") then
        -- each line below heads its own kind, or it reads as part of the table above it
        local zones = AreaList(info.vendors, 2)
        AddHeading(zones ~= "" and ("Vendor: " .. zones) or "Sold only to the opposite faction", "buy")
        shown = true
    end
    if AddQuests(recipeID, qs, info.teach) then
        shown = true
    elseif how:find("q") then
        local zones = AreaList(info.quests, 3, true)
        AddHeading(zones ~= "" and ("Quest in " .. zones) or "Quest for the opposite faction only", "quest")
        shown = true
    end
    if info.teach > 0 and AddDrops(info.teach, qs) then
        shown = true
    elseif how:find("d") and not (qs and #qs.containers > 0) then
        -- a "d" from a container only: its table below says where
        AddHeading("Drops from creatures (none recorded yet)", "attack")
        shown = true
    end
    if info.teach > 0 and AddFishing(info.teach) then
        shown = true
    elseif how:find("f") then
        AddHeading("Caught while fishing", "fishing")
        shown = true
    end
    local learned = AddLearnedAt(recipeID)
    if AddObjects(info.teach, qs, "Found in", "objects") then
        shown = true
    elseif how:find("w") and not learned then
        AddHeading("Found in a world object", "lootall")
        shown = true
    end
    shown = shown or learned
    if how:find("c") then
        AddHeading("Crafted by another profession", "repair")
        shown = true
    end
    if not shown and not how:find("[al]") then
        AddText(GREY .. (info.teach > 0 and "Where the recipe item comes from isn't recorded yet"
            or "No recipe item teaches it, so most likely a trainer; none recorded yet") .. "|r")
    end
end

local function BuildDetail(panel)
    state.detail = {}
    -- Textures load in the background and draw nothing until then (checked in game 2026-11-30): a new background goes
    -- on the second texture and takes over once its file is in, so the pane never shows empty
    state.detail.Background, state.detail.BackgroundNext = panel:CreateTexture(nil, "BACKGROUND"), panel:CreateTexture(nil, "BACKGROUND")
    state.detail.Background:SetAllPoints()
    state.detail.BackgroundNext:SetAllPoints()
    state.detail.BackgroundNext:SetAlpha(0)
    local watcher, waited = CreateFrame("Frame", nil, panel), 0
    local function Swap()
        watcher:SetScript("OnUpdate", nil)
        state.detail.Background, state.detail.BackgroundNext = state.detail.BackgroundNext, state.detail.Background
        state.detail.Background:SetAlpha(1)
        state.detail.BackgroundNext:SetAlpha(0)
    end
    function state.detail.SetBackground(atlas)
        if state.detail.atlas == atlas then return end
        state.detail.atlas = atlas
        state.detail.BackgroundNext:SetAtlas(atlas)
        if state.detail.BackgroundNext:IsObjectLoaded() then return Swap() end
        -- a second at most, then shown however far it got; a frame counts 0.1 s at most, or one hitch ends the wait
        waited = 0
        watcher:SetScript("OnUpdate", function(_, elapsed)
            waited = waited + math.min(elapsed, 0.1)
            if state.detail.BackgroundNext:IsObjectLoaded() or waited > 1 then Swap() end
        end)
    end
    local border = CreateFrame("Frame", nil, panel, "NineSlicePanelTemplate")
    border:SetAllPoints()
    NineSliceUtil.ApplyLayoutByName(border, "InsetFrameTemplate")

    local scroll = CreateFrame("ScrollFrame", nil, panel)
    scroll:SetPoint("TOPLEFT", PAD, -20)
    scroll:SetPoint("BOTTOMRIGHT", -24, 8)
    local bar = CreateFrame("EventFrame", nil, panel, "MinimalScrollBar")
    bar:SetPoint("TOPLEFT", scroll, "TOPRIGHT", 6, 0)
    bar:SetPoint("BOTTOMLEFT", scroll, "BOTTOMRIGHT", 6, 0)
    content = CreateFrame("Frame", nil, scroll)
    content:SetSize(DETAIL_W, 1)
    measure = content:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    measure:SetPoint("TOPLEFT")
    measure:SetAlpha(0)
    scroll:SetScrollChild(content)
    ScrollUtil.InitScrollFrameWithScrollBar(scroll, bar)
    -- hooked: the scroll bar's own handler stays
    scroll:HookScript("OnVerticalScroll", PaintRows)
    -- the bar's glide stops on whole screen pixels: between them the page's text jumped a pixel
    -- back and forth while it scrolled. Same owner, so this replaces the bar's own callback
    bar:RegisterCallback(BaseScrollBoxEvents.OnScroll, function(_, percentage)
        local offset = percentage * scroll:GetVerticalScrollRange()
        scroll:SetVerticalScroll(PixelUtil.GetNearestPixelSize(offset, scroll:GetEffectiveScale()))
    end, scroll)
    scroll:HookScript("OnSizeChanged", PaintRows)
    state.detail.scroll = scroll

    state.detail.Output = ItemSlot(content)
    state.detail.Output:SetPoint("TOPLEFT", 0, -6)
    state.detail.Name = Text(content, "GameFontHighlightMed2")
    state.detail.Name:SetPoint("TOPLEFT", state.detail.Output, "TOPRIGHT", 12, -2)
    state.detail.Name:SetWidth(DETAIL_W - SLOT - 12)
    state.detail.Name:SetWordWrap(false)
    state.detail.Sub = Text(content, "GameFontHighlight")
    state.detail.Sub:SetPoint("TOPLEFT", state.detail.Name, "BOTTOMLEFT", 0, -5)
    state.detail.Sub:SetWidth(DETAIL_W - SLOT - 12)
    state.detail.Name:SetWidth(DETAIL_W - SLOT - 12 - 120)
    -- the tools and station a recipe needs, as the profession window shows them; one that is an item links to its page,
    -- on a frame that takes the mouse only while it holds a link
    local needsLinks = CreateFrame("Frame", nil, content)
    needsLinks:SetHyperlinksEnabled(true)
    state.detail.NeedsLinks = needsLinks
    state.detail.Needs = Text(needsLinks, "GameFontHighlight")
    state.detail.Needs:SetPoint("TOPLEFT", state.detail.Sub, "BOTTOMLEFT", 0, -4)
    state.detail.Needs:SetWidth(DETAIL_W - SLOT - 12)
    needsLinks:SetAllPoints(state.detail.Needs)
    needsLinks:SetScript("OnHyperlinkClick", function(_, link)
        local id = link:match("^item:(%d+)")
        if id then Browser:ShowItem(tonumber(id)) end
    end)
    needsLinks:SetScript("OnHyperlinkEnter", function(self, link)
        local id = tonumber(link:match("^item:(%d+)"))
        if not id then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetItemByID(id)
        GameTooltip_AddInstructionLine(GameTooltip, "Click to see how to get it")
        GameTooltip:Show()
    end)
    needsLinks:SetScript("OnHyperlinkLeave", GameTooltip_Hide)

    -- the profession window's favourite star and "Track" checkbox
    local star = CreateFrame("Button", nil, content)
    star:SetSize(20, 18)
    star:SetPoint("TOPRIGHT", 0, -6)
    star.Icon = star:CreateTexture(nil, "ARTWORK")
    star.Icon:SetAllPoints()
    star:SetHighlightAtlas("auctionhouse-icon-favorite-off", "ADD")
    star:SetScript("OnClick", function()
        CS:SetFavorite(state.selectedRecipe, not CS:IsFavorite(state.selectedRecipe))
        private.Render(true)
    end)
    star:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_NONE")
        GameTooltip_AddHighlightLine(GameTooltip, CS:IsFavorite(state.selectedRecipe) and "Remove from favorites" or "Add to favorites")
        GameTooltip:Show()
        PlaceTip(self)
    end)
    star:SetScript("OnLeave", GameTooltip_Hide)
    state.detail.Favorite = star

    local track = CreateFrame("CheckButton", nil, content, "CheckboxWithLabelTemplate")
    track:SetSize(26, 26)
    track.Text:SetText(LIGHTGRAY_FONT_COLOR:WrapTextInColorCode("Track"))
    -- one line with the star: the box, its label, then the star at the right edge
    track:SetPoint("RIGHT", star, "LEFT", -(track.Text:GetStringWidth() + 14), 0)
    track:SetScript("OnClick", function(self)
        CS:SetTracked(state.selectedRecipe, self:GetChecked())
        private.Render(true)
    end)
    state.detail.Track = track

    -- the reagent sources' switches, placed in the flow above the source tables
    local function Switch(setting, tip)
        local box = CreateFrame("CheckButton", nil, content, "CheckboxWithLabelTemplate")
        box:SetSize(24, 24)
        box:SetScript("OnClick", function(self)
            CS.data.settings[setting] = self:GetChecked()
            private.OpenDetail(true)
        end)
        box:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_NONE")
            GameTooltip_AddHighlightLine(GameTooltip, tip())
            GameTooltip:Show()
            PlaceTip(self)
        end)
        box:SetScript("OnLeave", GameTooltip_Hide)
        return box
    end
    state.detail.ZoneOnly = Switch("zoneOnly", function()
        return "Only sources in " .. (CS.ZoneHereShown() or "this zone") .. ", where you are now"
    end)
    state.detail.NearLevel = Switch("nearLevel", function() return private.NEAR_TIP end)
    state.detail.ByItem = Switch("deByItem", function()
        return "Each item's own chance, instead of items of one type added up"
    end)
end

-- Widgets stay shown while the page is drawn again and only those left over are hidden after: hiding and showing
-- again every row of a 600-row table cost each Show more press its layout. Blizzard's lists keep their frames too
local drawnBefore = {}
local function ResetDetail()
    wipe(bands)
    wipe(dropLists.shown)
    redrawn = true
    for kind in pairs(pool) do
        drawnBefore[kind] = math.max(drawnBefore[kind] or 0, used[kind] or 0)
        used[kind] = 0
    end
    state.detail.Output:Hide()
    state.detail.Name:SetText("")
    state.detail.Sub:SetText("")
    state.detail.Needs:SetText("")
    state.detail.NeedsLinks:EnableMouse(false)
    state.detail.Favorite:Hide()
    state.detail.Track:Hide()
    state.detail.ZoneOnly:Hide()
    state.detail.NearLevel:Hide()
    state.detail.ByItem:Hide()
    state.detail.pictured = false
end

-- keep: a redraw of the same recipe (show-more, new bag counts, a list refresh) stays where the reader is
local shownRecipe
local function ShownKey()
    if state.tab == private.BESTIARY then return state.creature and ("creature:" .. state.creature) end
    return state.itemPage and state.currentItem and ("item:" .. state.currentItem) or state.selectedRecipe
end

function private.ShowDetail(keep)
    CS.Profiler:Tally("Page beside the list drawn", "Browser ShowDetail")
    if not keep or ShownKey() ~= shownRecipe then wipe(groupNeed) end
    wipe(groupDrawn)
    wipe(readAhead)
    private.DrawDetail(keep)
    -- not hidden before: a redraw of the same page would load the model anew
    if state.detail.Picture and not state.detail.pictured then state.detail.Picture:Hide() end
    ReadAhead()
    for kind, list in pairs(pool) do
        for i = used[kind] + 1, drawnBefore[kind] or 0 do
            list[i]:Hide()
            if list[i].Text then list[i].Text:Hide() end
        end
        drawnBefore[kind] = used[kind]
    end
    PaintRows()
    wipe(groupDrawn) -- holds the pane's row frames only while drawing
end

-- A recipe's reagents as the profession window shows them, two to a line, with what this character and its alts have
function AddReagents(rec)
    for i, r in ipairs(rec.r) do
        local id, qty = r[1], r[2]
        local name = CS:ItemName(id) or ("item " .. id)
        local have, alts, bank = CS:ItemCounts(id)
        local label = (have < qty and RED or "") .. have .. "/" .. qty .. (have < qty and "|r" or "") .. " "
            .. (id == state.currentItem and (GOLD .. name .. "|r") or name)
        -- only when the bags alone fall short: then a bank trip comes before the craft
        if bank > 0 and have - bank < qty then label = label .. "\n" .. GREY .. bank .. " in your bank|r" end
        -- one alt by name; several as a total, which the slot's tooltip breaks down
        if #alts == 1 then
            label = label .. "\n" .. GREY .. "Alts: " .. alts[1][1] .. " " .. alts[1][2] .. "|r"
        elseif #alts > 1 then
            local total = 0
            for _, a in ipairs(alts) do total = total + a[2] end
            label = label .. "\n" .. GREY .. ("Alts: %d on %d characters|r"):format(total, #alts)
        end
        local slot = AddSlot(id, nil)
        -- lines and width before the text: an unchanged width set after it never reflows it, and the alts line stays cut
        slot.Text:SetMaxLines(3)
        slot.Text:SetWidth(REAGENT_COL - SLOT - 20)
        slot.Text:SetText(label)
        local col = (i - 1) % 2
        slot:SetPoint("TOPLEFT", col * REAGENT_COL, Px(cursor))
        if col == 1 or i == #rec.r then cursor = cursor - REAGENT_STEP end
    end
end

-- Where to get an item: the source switches, then vendors with prices, creatures with drop rates, gathering,
-- fishing and objects, then what this account has seen
-- Creatures drop or are skinned for the item: only then does the level switch have anything to hide
local function HasCreatures(qs, drops, gathers)
    if (qs and qs.drops and #qs.drops > 0) or drops then return true end
    for _, g in ipairs(gathers or {}) do
        if g.kind == "k" then return true end
    end
    return false
end

-- This account's own record split into the source tables' columns, so it lines up with them: "Defias Miner
-- (The Deadmines) (9x)" gives name, zone and count; a vendor's price takes the count's place
local function SplitSeen(text)
    local count = text:match("|c%x%x%x%x%x%x%x%x %((%d+x)%)|r$")
    if count then text = text:gsub("|c%x%x%x%x%x%x%x%x %(%d+x%)|r$", "") end
    local head, price = text:match("^(.-)  (.+)$")
    text = head or text
    local name, place = text:match("^(.-) %(([^()]*)%)$")
    return name or text, place or "", price or (count and (GREY .. "(" .. count .. ")|r") or "")
end

-- What the switches let through, nil with neither on, and the zone's name; creatures: the page lists some
function private.SwitchFilter(creatures)
    local settings = CS.data.settings
    local zone = settings.zoneOnly and CS.ZoneHere() or nil
    if zone == "" then zone = nil end
    local level = creatures and settings.nearLevel and UnitLevel("player") or nil
    return (zone or level) and { zone = zone and CS.ZoneKey(zone), level = level } or nil, zone
end

local function AddWhereToGet(itemID, makersShown)
    local qs = CS:GetItemSources(itemID)
    local settings = CS.data.settings
    -- the creature list asks for drop rates only when the counts changed; gathering's are read here, once
    local gathers = CS:GetGatherRates(itemID) or false
    local creatures = HasCreatures(qs, #DropList(itemID, qs, "reagentDrops") > 0, gathers)
    cursor = cursor - 4
    local top = cursor
    state.detail.ZoneOnly.Text:SetText(LIGHTGRAY_FONT_COLOR:WrapTextInColorCode("This zone only"))
    state.detail.NearLevel.Text:SetText(LIGHTGRAY_FONT_COLOR:WrapTextInColorCode("Creatures near your level"))
    state.detail.ZoneOnly:SetChecked(settings.zoneOnly)
    state.detail.NearLevel:SetChecked(settings.nearLevel)
    state.detail.ZoneOnly:SetPoint("TOPLEFT", 0, Px(cursor))
    state.detail.NearLevel:SetPoint("TOPLEFT", DETAIL_W / 2, Px(cursor))
    state.detail.ZoneOnly:Show()
    state.detail.NearLevel:SetShown(creatures)
    cursor = cursor - 28
    local zone
    sourceFilter, zone = private.SwitchFilter(creatures)
    local any = false
    local makers = not makersShown and CS:GetMakers(itemID)
    if makers then
        cursor = cursor - 6
        AddRow({ { "|A:cursor_repair_32:18:18|a " .. GOLD .. ("Made by %d recipe%s|r"):format(#makers, #makers == 1 and "" or "s"), DETAIL_W } },
            { "Click to see the recipes that make it" }, nil, function() Browser:Show("made:" .. itemID) end)
        any = true
    end
    if CS.BUILTIN_AH and CS.BUILTIN_AH[itemID] then
        AddHeading("Bought from the auction house", "buy")
        AddText("Seen for sale there. Either faction can buy it.")
        any = true
    end
    any = AddVendors(itemID, qs, "Sold by %d vendor%s") or any
    any = AddQuests(nil, qs, itemID, "Rewarded by %d quest%s") or any
    any = AddDrops(itemID, qs, "Drops from %d creature%s", "reagentDrops") or any
    any = AddGathering(itemID, gathers, qs) or any
    any = AddFishing(itemID) or any
    any = AddObjects(itemID, qs, "Looted from", "reagentObjects", gathers) or any
    any = AddAbility(itemID) or any
    any = AddDevice(itemID) or any
    any = AddDisenchantRule(itemID) or any
    any = AddDisenchants(itemID) or any
    local filtered = sourceFilter ~= nil
    sourceFilter = nil
    -- this account's own records name the zone in brackets, so the zone switch reads it there
    local seen = {}
    for _, l in ipairs(CS:SourceLines(itemID, 50)) do
        if not zone or l[2]:find("(" .. zone .. ")", 1, true) then
            local name, place, count = SplitSeen(l[2])
            seen[#seen + 1] = { cells = { name, "", place, GREY .. l[1] .. "|r", count }, tip = { l[2] } }
        end
    end
    if #seen > 0 then
        AddHeading("Where you found it", "inspect")
        AddTable(nil, seen, SOURCE_COLUMNS, "seen", "sources")
    elseif not any and filtered then
        AddText(GREY .. "No source matches the switches above.|r")
    elseif not any then
        -- nothing to filter: the switches go and the note takes their place
        state.detail.ZoneOnly:Hide()
        state.detail.NearLevel:Hide()
        cursor = top
        AddText(GREY .. "No source recorded yet.|r")
    end
end

-- What an item's page takes longest to read, a piece at a time ahead of drawing it; all of it is kept where it is read
-- Not before the loot counts are added up; asked of CS, as SumsPending writes its note on the page shown
function private.ReadPage(itemID, pause)
    if CS:SumsPending() or not (CS:IsCountedItem(itemID) or CS:IsSourceItem(itemID)) then return end
    local qs = CS:GetItemSources(itemID)
    pause()
    local rates = CS:GetGatherRates(itemID) or {}
    pause()
    CS:SeenQuests(itemID)
    pause()
    local creatures = HasCreatures(qs, #DropList(itemID, qs, "reagentDrops", pause) > 0, rates)
    pause()
    -- the tables ask the switches; a page drawn during a pause sets them for itself, and clears them
    local filter = private.SwitchFilter(creatures)
    local function Pause()
        sourceFilter = nil
        pause()
        sourceFilter = filter
    end
    sourceFilter = filter
    AddDrops(itemID, qs, nil, "reagentDrops", Pause)
    CS:ReadPricesAhead(itemID, Pause)
    AddVendors(itemID, qs, "", Pause)
    sourceFilter = nil
    for i = 1, math.min(#rates, TABLE_ROWS) do
        if rates[i].kind == "k" then CS:SeenNpc(rates[i].id) end
        pause()
    end
end

-- The same for a recipe's page: where its recipe item comes from, then the sources of itemID, the reagent looked up
function private.ReadRecipe(recipeID, itemID, pause)
    local rec, info = CS.recipes[recipeID], CS:GetLearnInfo(recipeID)
    if not rec or CS:SumsPending() then return end
    local teach = info and info.teach or 0
    if teach > 0 then
        local qs = CS:GetItemSources(teach)
        pause()
        DropList(teach, qs, "drops", pause)
        pause()
        AddDrops(teach, qs, nil, nil, pause)
        CS:ReadPricesAhead(teach, pause)
        AddVendors(teach, qs, nil, pause)
    end
    if itemID and CS.ReagentQty(rec, itemID) then private.ReadPage(itemID, pause) end
end

-- Runs read(pause), then done: at once when all of it was read ahead or it is little, else over the next frames, what
-- was shown before still up. Read and drawn in the click's own frame, Mageweave Cloth took 22 ms
local READ_MS = 4 -- after more than this the drawing gets a frame of its own
function private.ReadThen(read, done)
    private.StopReading()
    local ended = false
    local stop = CS:InFrames("Page read", function(pause)
        -- counts that change meanwhile start the lists over: read again, but once, as a click waits on it
        for _ = 1, 2 do
            local from, counts, seen = debugprofilestop(), CS.countsVersion, CS:SeenGeneration()
            read(pause)
            if debugprofilestop() - from > READ_MS then coroutine.yield() end
            if CS.countsVersion == counts and CS:SeenGeneration() == seen then break end
        end
        ended, Browser.reading = true, nil
        done()
    end, true, true)
    if not ended then Browser.reading, Browser.readingSince = stop, GetTime() end
end

-- A later click, search or step, or closing the window, ends the wait for an earlier page
function private.StopReading()
    if Browser.reading then Browser.reading() end
    Browser.reading = nil
end

-- ShowDetail for a click: the page or recipe just picked, or the same with another sort or switch
function private.OpenDetail(keep)
    private.ReadThen(function(pause)
        if state.itemPage and state.currentItem then
            private.ReadPage(state.currentItem, pause)
        elseif state.selectedRecipe then
            private.ReadRecipe(state.selectedRecipe, not state.madeView and state.currentItem or nil, pause)
        end
    end, function() private.ShowDetail(keep) end)
end

-- ShowDetail(true) for counts, names or a zone that changed under the reader. A page on its way comes with the change,
-- so it isn't started over; waited for a second at most, should its reading have failed
function private.Redraw()
    if Browser.reading and GetTime() - Browser.readingSince < 1 then return end
    private.OpenDetail(true)
end

-- How to make an item: each recipe, known first, with its reagents; a click opens it among the item's makers
local MAKERS_SHOWN = 3
function AddMakers(itemID, makers)
    AddSection(#makers == 1 and "How to make it" or ("%d ways to make it"):format(#makers))
    for i = 1, math.min(#makers, MAKERS_SHOWN) do
        local recipeID = makers[i]
        local rec = CS.recipes[recipeID]
        local prof, text, right, skillUp = CS:RecipeLine(recipeID)
        local name = (skillUp and ("|A:" .. skillUp .. ":15:13|a ") or "") .. text
            .. (rec.q and rec.q > 1 and (GREY .. " x" .. rec.q .. "|r") or "") .. (right and (" " .. right) or "")
        AddRow({ { name, DETAIL_W - 130 }, { GREY .. prof .. "|r", 130, "RIGHT" } }, { rec.n or "?", "Click to open this recipe" },
            nil, function()
                state.selectedRecipe = recipeID
                Browser:Show("made:" .. itemID)
            end)
        cursor = cursor - 4
        AddReagents(rec)
    end
    if #makers > MAKERS_SHOWN then
        AddRow({ { GOLD .. ("Show all %d recipes|r"):format(#makers), DETAIL_W } }, nil, nil,
            function() Browser:Show("made:" .. itemID) end)
    end
end

-- The item's own page: what you carry, how to make it, and where to get it
local function DrawItemPage(itemID)
    FillSlot(state.detail.Output, itemID)
    local color = QualityColor(itemID)
    state.detail.Name:SetText(CS:ItemName(itemID) or ("item " .. itemID))
    if color then state.detail.Name:SetTextColor(color.r, color.g, color.b) else state.detail.Name:SetTextColor(1, 1, 1) end
    local uses, taught = CS:GetUses(itemID), CS:GetTaught(itemID)
    -- gear is neither: its bag counts aren't kept and it has no source data, only what it disenchants into
    local counted = CS:IsCountedItem(itemID)
    local source = not counted and CS:IsSourceItem(itemID)
    state.detail.Sub:SetText(uses and ("Used in %d recipe%s"):format(#uses, #uses == 1 and "" or "s")
        or taught and ("Teaches " .. (CS.recipes[taught[1]].n or "a recipe") .. (#taught > 1 and (" and %d more"):format(#taught - 1) or ""))
        or source and (GREY .. "Reagents come from it|r")
        or not counted and "" or (GREY .. "Not used in any recipe you can learn|r"))
    cursor = -6 - SLOT
    -- the compendium keeps its list, so the recipes that use the reagent are one click away here
    if state.tab == COMPENDIUM and uses then
        cursor = cursor - 6
        AddRow({ { "|A:Cursor_trainer_32:18:18|a " .. GOLD .. ("Used in %d recipe%s|r"):format(#uses, #uses == 1 and "" or "s"), DETAIL_W } },
            { "Click to see the recipes that use it" }, nil, function() Browser:Show("item:" .. itemID) end)
    end
    if not (counted or source) then
        AddDisenchantsInto(itemID)
        content:SetHeight(-cursor + 12)
        return
    end
    -- bag counts are kept for counted items only
    if counted then
        local have, alts, bank = CS:ItemCounts(itemID)
        AddSection("You have")
        AddText(have == 0 and (GREY .. "None on this character|r")
            or bank > 0 and ("%d in your bags, %d in your bank"):format(have - bank, bank) or ("%d in your bags"):format(have))
        if #alts > 0 then
            local parts = {}
            for k = 1, #alts do parts[k] = alts[k][1] .. " " .. alts[k][2] end
            AddText(GREY .. "Alts: " .. table.concat(parts, ", ") .. "|r")
        end
    end
    AddDisenchantsInto(itemID)
    local makers = CS:GetMakers(itemID)
    if makers then AddMakers(itemID, makers) end
    AddSection("Where to get it")
    if SumsPending() then
        content:SetHeight(-cursor + 12)
        return
    end
    local trained = CS:TrainerInstead(itemID)
    if trained then
        AddText(GREY .. "No source recorded for this item, but trainers teach its recipe:|r")
        AddTaughtBy(trained, CS.recipes[trained], CS:GetLearnInfo(trained))
    else
        AddWhereToGet(itemID, makers ~= nil)
    end
    content:SetHeight(-cursor + 12)
end

-- One line of a "How to use" list, bulleted in gold as the Adventure Guide's overviews are bulleted
local function AddTip(text)
    AddText(NORMAL_FONT_COLOR:WrapTextInColorCode("•") .. "  " .. text)
end

-- Beside the start page: what it lists, what a click does, then what the list's colours and icons mean
local function DrawStartHelp()
    AddSection("Recipe workbench")
    AddText("Every profession's recipes, how to learn them, and what your reagents can make.")
    AddSection("How to use")
    AddTip("Alt+Click an item in your bags, or type in the search box.")
    AddTip("Alt+Click gear to see what it disenchants into.")
    AddTip("Click an item to see what it's used in.")
    AddTip("Right-click an item to see how it's made.")
    AddTip("Right-click a recipe to favorite or track it.")
    AddTip("Shift+Click an item to link it in chat.")
    AddTip("Click a column title to sort a table.")
    AddTip("Click a vendor, trainer, creature or node to pin it on your map.")
    AddSection("Legend")
    AddText("|A:Professions-Icon-Skill-High:15:13|a  Guaranteed skill-up")
    AddText("|A:Professions-Icon-Skill-Medium:15:13|a  Likely skill-up")
    AddText("|A:Professions-Icon-Skill-Low:15:13|a  Small chance of a skill-up")
    AddText("|A:common-icon-checkmark:14:14|a  You know this recipe")
    AddText(RED .. "Red name|r  Your skill is too low")
    AddText("|cff66bbffBlue name|r  One of your alts knows it, hover to see which")
    if CS.data.settings.unconfirmed then AddText(GREY .. "Grey name|r  Not seen in game yet, it may not exist") end
    if CS.data.settings.opposite then
        AddText((CS.PlayerFaction() == 2 and "|A:AllianceSymbol:16:16|a" or "|A:HordeSymbol:16:16|a") .. "  Only the opposite faction can learn it")
    end
end

-- Beside the compendium with no reagent picked
local function DrawCompendiumHelp()
    AddSection("Reagent compendium")
    AddText("Every reagent the professions use, and where to find it.")
    AddSection("How to use")
    AddTip("Click a reagent to see where to get it and how many you have.")
    AddTip("Right-click a crafted reagent to see how it's made.")
    AddTip("Pick a zone at the top to see what you can find there. \"This zone\" follows you as you travel.")
    AddTip("List reagents by kind, or by the profession that gets them.")
    AddTip("Type a name in the search box to narrow the list.")
    AddTip("Open Filter to list only what you can use, gather or already have.")
    AddTip("Click Home to come back here.")
end

-- Beside the bestiary
local function DrawBestiaryHelp()
    AddSection("Bestiary")
    AddText("Every creature that gives reagents or recipes, by the zones it lives in.")
    AddSection("How to use")
    AddTip("Click a creature to see what it gives and to pin it on your map.")
    AddTip("Right-click the frame of a mob you target and pick \"Open bestiary\" to see its page.")
    AddTip("The zone you are in comes first. Click another zone to see its creatures.")
    AddTip("Pick a zone at the top to list only that one. \"This zone\" follows you as you travel.")
    AddTip("Type a name in the search box to find a creature.")
    AddTip("Open Filter to list only some ranks, or creatures near your level.")
    AddTip("Click Home to come back here.")
end

function private.DrawDetail(keep)
    local key = ShownKey()
    keep = keep and key == shownRecipe
    shownRecipe = key
    if not keep then wipe(expanded) end
    ResetDetail()
    if state.itemPage and state.currentItem then
        state.detail.SetBackground("Professions-Recipe-Background")
        if not keep then state.detail.scroll:SetVerticalScroll(0) end
        return DrawItemPage(state.currentItem)
    end
    local rec = state.selectedRecipe and CS.recipes[state.selectedRecipe]
    local atlas = rec and rec.p and ("Professions-Recipe-Background-" .. rec.p:gsub("%s", ""))
    if not (atlas and C_Texture.GetAtlasInfo(atlas)) then atlas = "Professions-Recipe-Background" end
    state.detail.SetBackground(atlas)
    if not keep then state.detail.scroll:SetVerticalScroll(0) end
    cursor = 8 -- the first section's gap brings it to the top
    if state.tab == private.BESTIARY and state.creature then
        cursor = -6
        private.DrawCreature(state.creature)
        content:SetHeight(-cursor + 12)
        return
    end
    if not rec then
        local Help = state.tab == COMPENDIUM and DrawCompendiumHelp or state.tab == private.BESTIARY and DrawBestiaryHelp
            or DrawStartHelp
        Help()
        content:SetHeight(-cursor)
        return
    end

    FillSlot(state.detail.Output, rec.o, rec.o == nil and state.selectedRecipe or nil)
    state.detail.Favorite.Icon:SetAtlas(CS:IsFavorite(state.selectedRecipe) and "auctionhouse-icon-favorite" or "auctionhouse-icon-favorite-off")
    state.detail.Favorite:Show()
    state.detail.Track:SetShown(CS:CanTrack(state.selectedRecipe))
    state.detail.Track:SetChecked(CS:IsTracked(state.selectedRecipe))
    local color = QualityColor(rec.o)
    state.detail.Name:SetText((rec.n or "?") .. (rec.q and rec.q > 1 and (" x" .. rec.q) or ""))
    if color then state.detail.Name:SetTextColor(color.r, color.g, color.b) else state.detail.Name:SetTextColor(1, 1, 1) end
    local who, alt = CS:WhoKnows(state.selectedRecipe)
    state.detail.Sub:SetText((rec.p or "?") .. "   " .. (CS.BUILTIN_CLASS and CS.BUILTIN_CLASS[state.selectedRecipe] and "class spell"
        or who == "me" and "|cff40ff40You know this|r"
        or who == "alt" and (GOLD .. "Known by " .. alt .. "|r")
        or not CS:IsProven(state.selectedRecipe) and (GREY .. "Not seen in game yet|r")
        or (GREY .. "None of your characters know this|r")))
    local needs = CS.BUILTIN_REQUIRES and CS.BUILTIN_REQUIRES[state.selectedRecipe]
    local named, linked = {}, false
    for i, name in ipairs(needs or {}) do
        local item = CS.BUILTIN_TOOL_ITEMS and CS.BUILTIN_TOOL_ITEMS[name]
        -- in the item's quality colour, as the game's own item links
        local q = item and QualityColor(item)
        named[i] = item and ("|Hitem:%d|h%s%s|r|h"):format(item, q and q.hex or "|cffffffff", name) or name
        linked = linked or item ~= nil
    end
    state.detail.Needs:SetText(needs and (GOLD .. "Requires:|r " .. table.concat(named, ", ")) or "")
    state.detail.NeedsLinks:EnableMouse(linked)
    -- a third line reaches below the slot
    cursor = -6 - SLOT - (needs and 10 or 0)

    AddSection("Reagents")
    AddReagents(rec)

    AddLearn(state.selectedRecipe, rec)

    -- the looked-up reagent's sources under the recipe that uses it
    if state.currentItem and not state.madeView and CS.ReagentQty(rec, state.currentItem) then
        AddSection("Where to get " .. (CS:ItemName(state.currentItem) or "it"))
        AddWhereToGet(state.currentItem)
    end
    content:SetHeight(-cursor + 12)
end


-- for the later Browser files
private.Text, private.CanCultivate, private.BuildDetail = Text, CanCultivate, BuildDetail
private.ZoneTip, private.RowTooltip, private.ZoneCell = ZoneTip, RowTooltip, ZoneCell
private.AddText, private.AddSection, private.AddHeading, private.AddTable = AddText, AddSection, AddHeading, AddTable
private.ApplySort, private.SOURCE_COLUMNS, private.SumsPending = ApplySort, SOURCE_COLUMNS, SumsPending
