-- Craftseeker: browser window (/cs, or Alt+Click an item), laid out like the profession window
local _, CS = ...
local Browser = CS:NewModule("Browser", "AceEvent-3.0", "AceBucket-3.0")

local HEADER_H, ROW_H, SPACER_H = 25, 26, 12 -- row pitch and section gap as Forever's profession window shows them
local DIVIDER_H = 30
local LIST_W = 274
local SLOT = 44 -- one size for output, reagents and recipe item, like the profession window
local REAGENT_STEP, REAGENT_COL = 54, 300
local DEFAULT_ICON = "Interface\\Icons\\INV_Misc_Bag_Hearthstone"
local GREY, GOLD, RED = "|cff9d9d9d", "|cffffd100", "|cffff4040"
local FACTION_NAME = { "Alliance", "Horde" }

local f, searchBox, title, summary, scrollBox, listEmpty
local navBack, navForward
local detail -- right-hand panel widgets
local currentQuery, currentItem, selectedRecipe
local itemPage   -- the right pane shows currentItem's own page (where to get it) instead of a recipe
local renderKeep -- the list redraws in place rather than for a new lookup
local wasPage    -- the item page was up before this redraw
local restoring  -- Back or Forward redraws a page as it was left
local collapsed = {} -- [section title] = true, kept until the window opens again
-- The start page's sections, your professions and the compendium's kinds start folded each time the window opens
local START_SECTIONS = { Favorites = true, Tracked = true, ["Shopping list"] = true, ["Reagents in your bags"] = true,
    ["Reagents in your bank"] = true }
local function IsCollapsed(key)
    local c = collapsed[key]
    if c == nil then
        return key ~= nil and (START_SECTIONS[key] or key:find("^reagents:") or key:find("^mine:")) ~= nil
    end
    return c
end
local expanded = {}  -- [table] = true: shown in full, until another recipe is picked
local listedAll = {} -- [section or category key] = true: its list rows shown in full, until a new lookup
local LIST_ROWS = 25 -- list rows a section or category shows before its "Show all" row
local madeView       -- the list shows the recipes that make currentItem, not those that use it
local compendium     -- the list is the reagent compendium
local cmpItem        -- the reagent picked in the compendium, shown on the right while the list stays
local tabSpots = {}  -- [1] Workbench, [2] Compendium: each as it was left, to return to exactly
local cmpSearch = "" -- the compendium's own search: reagent names it narrows its list to, lower case
local ZoneMenuItems  -- the compendium's zone menu, defined with the compendium
local picking        -- search results with recipes in them: one the player picks stays on the right
local AddSkill
local TABLE_ROWS = 10
local Render, ShowDetail, DrawDetail
local AddReagents, AddMakers
local FILTERS = { { "mine", "My professions only" }, { "skillUp", "Has skill up" }, { "unknown", "Not known yet" },
    { "materials", "Have materials" } }
local FILTERED = "No recipe matches the filters."
local SKILL_ORDER = { orange = 1, yellow = 2, green = 3, grey = 4, none = 5, learn = 6 }
local FAVORITES = "Favorites" -- the first section, like the profession window's

-- Tooltips open inside the window: over the hovered widget, from its edge nearer the window's middle, or under it
-- when the window has no room left above
local function PlaceTip(self, tip)
    if not f then return end
    tip = tip or GameTooltip
    tip:ClearAllPoints()
    local side = (self:GetCenter() or 0) < (f:GetCenter() or 0) and "LEFT" or "RIGHT"
    local height = tip:GetHeight() * tip:GetEffectiveScale() / self:GetEffectiveScale()
    if (self:GetTop() or 0) + height + 2 <= (f:GetTop() or 0) then
        tip:SetPoint("BOTTOM" .. side, self, "TOP" .. side, 0, 2)
    else
        tip:SetPoint("TOP" .. side, self, "BOTTOM" .. side, 0, -2)
    end
end

local hoverAt, refreshing = 0, false -- a fresh hover, apart from the compare refresh below setting it again
local function ShowItemTooltip(self)
    if not refreshing then
        hoverAt = hoverAt + 1
        self.hoverAt, self.refreshes = hoverAt, 0
    end
    if self.itemID then
        GameTooltip:SetOwner(self, "ANCHOR_NONE")
        GameTooltip:SetItemByID(self.itemID)
        GameTooltip:Show()
    elseif self.spellID then
        GameTooltip:SetOwner(self, "ANCHOR_NONE")
        GameTooltip:SetSpellByID(self.spellID)
        GameTooltip:Show()
    else
        return
    end
    if self.recipeID then
        -- a blue recipe name: which alts know it; a faction emblem: only the opposite faction learns it
        local alts = CS:AltsKnowing(self.recipeID)
        if #alts > 0 then GameTooltip:AddLine("Known by " .. table.concat(alts, ", "), 0.4, 0.73, 1) end
        if CS:WhoKnows(self.recipeID) ~= "me" and not CS:IsObtainable(self.recipeID) then
            GameTooltip:AddLine("Only the opposite faction can learn this", 1, 0.25, 0.25)
        end
        if not CS:IsProven(self.recipeID) then
            GameTooltip:AddLine("Not seen in game yet; it may not exist", 0.6, 0.6, 0.6, true)
        end
    elseif self.itemID then
        local have, alts, bank = CS:ItemCounts(self.itemID)
        if bank > 0 then
            local bags = have - bank
            GameTooltip:AddLine(bags > 0 and ("%d in your bags, %d in your bank"):format(bags, bank)
                or ("%d in your bank"):format(bank), 0.8, 0.8, 0.8)
        end
        for _, a in ipairs(alts) do GameTooltip:AddDoubleLine(a[1], a[2], 0.4, 0.73, 1, 0.8, 0.8, 0.8) end
        if self.cheapest then GameTooltip:AddLine(self.cheapest, 1, 0.82, 0, true) end
        if CS:GetMakers(self.itemID) then GameTooltip_AddInstructionLine(GameTooltip, "Right-click to see how it's made") end
    end
    GameTooltip:Show()
    PlaceTip(self)
end

-- Right-click: the recipes that make the item
local function LinkOrLookup(self, button)
    if IsShiftKeyDown() and self.itemID then
        local _, link = C_Item.GetItemInfo(self.itemID)
        if link then ChatFrameUtil.InsertLink(link) end
    elseif button == "RightButton" then
        local id = self.lookup or self.itemID
        if id then Browser:Show("made:" .. id) end
    elseif self.lookup then
        Browser:Show("item:" .. self.lookup)
    end
end

local function QualityColor(itemID)
    local quality = itemID and CS:ItemQuality(itemID)
    return quality and ITEM_QUALITY_COLORS[quality]
end

-- List ---------------------------------------------------------------------

-- Right-click on a recipe: favourite, track, or the recipes that make its item, like the profession window's menu
local function RecipeMenu(row)
    local recipeID, made = row.recipeID, row.lookup or row.itemID
    MenuUtil.CreateContextMenu(row, function(_, root)
        root:CreateButton(CS:IsFavorite(recipeID) and "Remove from favorites" or "Add to favorites", function()
            CS:SetFavorite(recipeID, not CS:IsFavorite(recipeID))
            Render(true)
        end)
        if CS:CanTrack(recipeID) then
            root:CreateButton(CS:IsTracked(recipeID) and "Untrack recipe" or "Track recipe", function()
                CS:SetTracked(recipeID, not CS:IsTracked(recipeID))
                Render(true)
            end)
        end
        if made then
            root:CreateButton("Recipes that make it", function() Browser:Show("made:" .. made) end)
        end
    end)
end

local function IsSelected(row)
    if row.page then return itemPage == true end
    if compendium and row.lookup and not row.recipeID then return itemPage == true and row.lookup == currentItem end
    return row.recipeID ~= nil and not itemPage and row.recipeID == selectedRecipe
end

local function OnRowClick(self, button)
    if self.action then return self.action(self) end
    if self.more then
        listedAll[self.more] = true
        return Render(true)
    end
    if self.page and button ~= "RightButton" and not IsShiftKeyDown() then
        itemPage, selectedRecipe = true, nil
        scrollBox:ForEachFrame(function(frame)
            if frame.Selected then frame.Selected:SetShown(IsSelected(frame)) end
        end)
        ShowDetail()
    elseif self.recipeID and button == "RightButton" and not IsShiftKeyDown() then
        RecipeMenu(self)
    elseif self.recipeID and not IsShiftKeyDown() and button ~= "RightButton" then
        selectedRecipe, itemPage = self.recipeID, false
        scrollBox:ForEachFrame(function(frame)
            if frame.Selected then frame.Selected:SetShown(IsSelected(frame)) end
        end)
        ShowDetail()
    elseif compendium and self.lookup and button ~= "RightButton" and not IsShiftKeyDown() then
        -- the compendium stays on the left, like the profession window's list
        Browser:PickReagent(self.lookup)
        scrollBox:ForEachFrame(function(frame)
            if frame.Selected then frame.Selected:SetShown(IsSelected(frame)) end
        end)
        ShowDetail()
    else
        LinkOrLookup(self, button)
    end
end

-- The gold divider line of the profession window's recipe list
local function GoldLine(parent)
    local line = CreateFrame("Frame", nil, parent)
    line:SetHeight(2)
    local r, g, b = NORMAL_FONT_COLOR:GetRGB()
    local base = line:CreateTexture(nil, "ARTWORK")
    base:SetAtlas("Options_HorizontalDivider")
    base:SetAllPoints()
    base:SetVertexColor(r, g, b)
    local glow = line:CreateTexture(nil, "ARTWORK")
    glow:SetAtlas("Options_HorizontalDivider")
    glow:SetAllPoints()
    glow:SetBlendMode("ADD")
    glow:SetVertexColor(r, g, b, 0.5)
    return line
end

-- A category inside a profession, drawn like the profession window's divider; a click folds it like a header
local function InitDivider(frame, data)
    if not frame.Label then
        frame.Label = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal_NoShadow")
        frame.Label:SetPoint("BOTTOMLEFT", 10, 10)
        frame.Line = GoldLine(frame)
        frame.Line:SetPoint("BOTTOMLEFT", 5, 5)
        frame.Line:SetPoint("BOTTOMRIGHT", -5, 5)
        frame.Toggle = frame:CreateTexture(nil, "OVERLAY")
        frame.Toggle:SetPoint("RIGHT", frame.Line, "RIGHT", -3, 9)
        frame:SetScript("OnClick", function(self)
            collapsed[self.key] = not collapsed[self.key] or nil
            Render(true)
        end)
        frame:SetScript("OnEnter", function(self) self.Label:SetTextColor(HIGHLIGHT_FONT_COLOR:GetRGB()) end)
        frame:SetScript("OnLeave", function(self) self.Label:SetTextColor(NORMAL_FONT_COLOR:GetRGB()) end)
    end
    frame.key = data.key
    frame.Label:SetText(data.text)
    frame.Label:SetTextColor(NORMAL_FONT_COLOR:GetRGB())
    frame.Toggle:SetAtlas(collapsed[data.key] and "common-button-list-plus" or "common-button-list-minus", true)
end

-- A recipe row gets its text when a frame shows it, read afresh each time: most of a long list is never scrolled to
local function FillRecipeRow(data)
    local recipeID = data.recipeID
    local rec = CS.recipes[recipeID]
    -- a window scan can drop a built-in recipe the list still holds, until its next redraw
    if not rec then
        data.left, data.right, data.skillUp, data.icon = GREY .. "?|r", nil, nil, 134400
        return
    end
    local _, text, right, skillUp = CS:RecipeLine(recipeID, data.reagentID)
    data.itemID, data.spellID = rec.o, rec.o == nil and recipeID or nil
    data.icon = (rec.o and C_Item.GetItemIconByID(rec.o) or C_Spell.GetSpellTexture(recipeID)) or 134400
    data.left, data.right, data.skillUp = text, right, skillUp
end

-- Rows are pooled by the ScrollBox, so every field is reset on each init
local function InitRow(row, data)
    if data.unbuilt then FillRecipeRow(data) end
    if not row.Label then
        row.Selected = row:CreateTexture(nil, "BACKGROUND")
        row.Selected:SetAtlas("Professions_Recipe_Active")
        row.Selected:SetAllPoints()
        row.Highlight = row:CreateTexture(nil, "HIGHLIGHT")
        row.Highlight:SetAtlas("Professions_Recipe_Hover")
        row.Highlight:SetAllPoints()
        row.Highlight:SetAlpha(0.5)
        row.Icon = row:CreateTexture(nil, "ARTWORK")
        row.Icon:SetSize(16, 16)
        row.SkillUp = row:CreateTexture(nil, "OVERLAY")
        row.SkillUp:SetSize(13, 15)
        row.SkillUp:SetPoint("LEFT", 4, 0)
        row.Right = row:CreateFontString(nil, "OVERLAY", "GameFontDisable")
        row.Right:SetPoint("RIGHT", -8, 0)
        row.Right:SetJustifyH("RIGHT")
        row.Label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight_NoShadow")
        row.Label:SetPoint("RIGHT", row.Right, "LEFT", -6, 0)
        row.Label:SetJustifyH("LEFT")
        row.Label:SetWordWrap(false)
        row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        row:SetScript("OnEnter", ShowItemTooltip)
        row:SetScript("OnLeave", GameTooltip_Hide)
        row:SetScript("OnClick", OnRowClick)
    end
    row.itemID, row.lookup, row.recipeID, row.spellID, row.page = data.itemID, data.lookup, data.recipeID, data.spellID,
        data.page == true
    row.more, row.action = data.more, data.action
    -- the compendium's zone row is one dropdown showing the zone, the game's own selector look
    if data.zoneMenu and not row.ZoneButton then
        row.ZoneButton = CreateFrame("DropdownButton", nil, row, "WowStyle1DropdownTemplate")
        row.ZoneButton:SetPoint("LEFT", 12, 0)
        row.ZoneButton:SetPoint("RIGHT", -6, 0)
        row.ZoneButton:SetupMenu(ZoneMenuItems)
        -- a long zone ends in "...": the tooltip names it whole
        row.ZoneButton:HookScript("OnEnter", function(self)
            if not (self.Text and self.Text:IsTruncated()) then return end
            GameTooltip:SetOwner(self, "ANCHOR_NONE")
            GameTooltip_AddHighlightLine(GameTooltip, self.Text:GetText())
            GameTooltip:Show()
            PlaceTip(self)
        end)
        row.ZoneButton:HookScript("OnLeave", GameTooltip_Hide)
    end
    if row.ZoneButton then
        row.ZoneButton:SetShown(data.zoneMenu == true)
        if data.zoneMenu then row.ZoneButton:OverrideText(data.zoneText) end
    end
    row.cheapest = data.cheapest or false
    row.Label:SetText(data.left or "")
    row.Right:SetText(data.right or "")
    row.Label:ClearPoint("LEFT")
    -- every row keeps the skill-up arrow's column, so icons and names line up across sections
    row.Icon:ClearAllPoints()
    row.Icon:SetPoint("LEFT", 21, 0)
    if data.skillUp then row.SkillUp:SetAtlas(data.skillUp) end
    row.SkillUp:SetShown(data.skillUp ~= nil)
    if data.icon then
        row.Icon:SetTexture(data.icon)
        row.Icon:Show()
        row.Label:SetPoint("LEFT", row.Icon, "RIGHT", 6, 0)
    else
        row.Icon:Hide()
        row.Label:SetPoint("LEFT", 21, 0)
    end
    row.Selected:SetShown(IsSelected(row))
    row.Highlight:SetShown(data.recipeID ~= nil or data.lookup ~= nil or data.page ~= nil or data.more ~= nil
        or data.action ~= nil)
end

local function InitHeader(button, data)
    if not button.rsInit then
        button.rsInit = true
        button:SetTitleColor(false, NORMAL_FONT_COLOR)
        button:SetTitleColor(true, HIGHLIGHT_FONT_COLOR)
        button:SetScript("OnClick", function(self)
            collapsed[self.key] = not IsCollapsed(self.key)
            Render(true)
        end)
        button:SetScript("OnEnter", function(self) self:CheckHighlightTitle(true) end)
        button:SetScript("OnLeave", function(self) self:CheckHighlightTitle(false) end)
    end
    button.key = data.key
    button:SetHeaderText(data.text)
    button:GetCollapseButton():UpdateCollapsedState(IsCollapsed(data.key))
end

-- Detail panel ---------------------------------------------------------------
-- The right pane scrolls, so every source can be listed in full: drops, vendors and trainers are tables.

local PAD, DETAIL_W, ROW = 28, 614, 21
local pool = { text = {}, rows = {}, slots = {}, lines = {} } -- widgets reused across selections
local used = { text = 0, rows = 0, slots = 0, lines = 0 }
local content, cursor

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
    fs:SetWidth(DETAIL_W)
    fs:SetWordWrap(true)
    fs:Show()
    return fs
end

local function AddText(text, font, gap)
    local fs = NextText(font or "GameFontHighlight")
    fs:SetPoint("TOPLEFT", 0, cursor)
    fs:SetText(text)
    cursor = cursor - fs:GetStringHeight() - (gap or 7)
    return fs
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
    line:SetPoint("TOPLEFT", 0, cursor)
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

-- One table row: columns are { text, width, justify }; tip is shown on hover; onClick gets the clicked column.
-- arrow = { column, reversed } marks a header's sorted column like the auction house does; item gives the row its tooltip.
local function AddRow(columns, tip, font, onClick, arrow, item)
    used.rows = used.rows + 1
    local row = pool.rows[used.rows]
    if not row then
        row = CreateFrame("Button", nil, content)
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
        row:SetScript("OnClick", function(self) if self.onClick then self.onClick(ColumnAt(self)) end end)
        pool.rows[used.rows] = row
    end
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", 0, cursor)
    row.tip, row.onClick, row.item = tip, onClick, item
    wipe(row.edges)
    row.Arrow:Hide()
    local x = 0
    for i, col in ipairs(columns) do
        local fs = row.cols[i]
        if not fs then
            fs = Text(row, font or "GameFontHighlight")
            fs:SetWordWrap(false)
            row.cols[i] = fs
        end
        fs:SetFontObject(font or "GameFontHighlight")
        fs:ClearAllPoints()
        fs:SetPoint("LEFT", x, 0)
        fs:SetWidth(col[2] - 6)
        fs:SetJustifyH(col[3] or "LEFT")
        fs:SetText(col[1] or "")
        fs:Show()
        x = x + col[2]
        row.edges[i] = x
    end
    for i = #columns + 1, #row.cols do row.cols[i]:Hide() end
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
    end
    row:Show()
    cursor = cursor - ROW
end

-- Table columns are as wide as their longest cell, measured here; the first column takes the room left over
local measure
local function TextWidth(text, font)
    measure:SetFontObject(font)
    measure:SetText(text)
    return measure:GetUnboundedStringWidth()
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
local groupNeed, groupDrawn, needGrew = {}, {}, false

-- header: column titles or nil; rows: { cells = { text, ... }, tip = { line, ... }, pin }; justify: per column.
-- Long tables show their first rows and grow TABLE_MORE at a time, so a reagent dropped by hundreds of creatures
-- never builds hundreds of row frames at once; key names the table for its buttons. total, when given, counts rows
-- the caller left unbuilt past TableLimit(key).
local TABLE_MORE = 50
local function TableLimit(key)
    return expanded[key] or TABLE_ROWS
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
    ShowDetail(true)
end

local SORT_TIP = { "Sort", "Click a column title to sort by it, again to reverse, a third time for the usual order" }

-- The reagent sources' switches: only the player's zone, only creatures within NEAR_LEVELS of the player's level.
-- Set while those tables draw; a creature of unknown level stays listed.
local NEAR_LEVELS = 5
local sourceFilter

local function Passes(zones, level)
    if not sourceFilter then return true end
    if sourceFilter.zone then
        local here = false
        for _, z in ipairs(zones or {}) do
            if CS.ZoneKey(z) == sourceFilter.zone then here = true end
        end
        if not here then return false end
    end
    local lo, hi = CS.LevelRange(level)
    if sourceFilter.level and lo then
        return hi >= sourceFilter.level - NEAR_LEVELS and lo <= sourceFilter.level + NEAR_LEVELS
    end
    return true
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
    for i = 1, shown do Measure(rows[i].cells, "GameFontHighlight") end
    measure:SetText("") -- the alpha alone does not hide it
    if group then
        local g = groupNeed[group] or {}
        groupNeed[group] = g
        for i = 1, #need do
            if need[i] > (g[i] or 0) then
                g[i] = need[i]
                if groupDrawn[group] then needGrew = true end
            end
            need[i] = g[i]
        end
        groupDrawn[group] = true
    end
    local widths = ColumnWidths(need)
    local function Columns(cells)
        local cols = {}
        for i = 1, #widths do cols[i] = { cells[i] or "", widths[i], justify and justify[i] } end
        return cols
    end
    if header and columns then
        local column, descending = SortChoice(key, columns)
        AddRow(Columns(header), SORT_TIP, "GameFontDisable", function(c) ClickSort(key, c, columns) end,
            column and { column, descending })
    elseif header then
        AddRow(Columns(header), nil, "GameFontDisable")
    end
    for i = 1, shown do
        local r = rows[i]
        local click
        if r.pin then
            r.tip[#r.tip + 1] = GOLD .. "Click to set a map pin|r"
            click = function() SetPin(r.pin, r.tip[1]) end
        elseif r.lookup then
            click = function() Browser:Show("item:" .. r.lookup) end
        end
        AddRow(Columns(r.cells), r.tip, nil, click, nil, r.item)
    end
    local left = total - shown
    if left > 0 then
        local more = math.min(left, TABLE_MORE)
        AddRow({ { GOLD .. ("Show %d more|r%s"):format(more, GREY .. ", " .. total .. " total|r"), DETAIL_W } }, nil, nil,
            function()
                expanded[key] = shown + more
                ShowDetail(true)
            end)
    end
    if shown > TABLE_ROWS then
        AddRow({ { GOLD .. "Show fewer|r", DETAIL_W } }, nil, nil, function()
            expanded[key] = nil
            ShowDetail(true)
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

-- Adds what we and other Craftseeker users saw: zones and wider levels always, rank and map pin where the game data
-- left blanks
local function FillSeen(entry, npc)
    if not npc then return end
    local seen = CS:SeenNpc(npc)
    entry.zones = WithSeen(seen.zones, entry.zones)
    if entry.npc then entry.level = CS.SeenLevel(entry.level, seen) end
    if entry.npc and not entry.rank then entry.rank = seen.rank end
    entry.pin = entry.pin or seen.pin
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
            e.pin = e.pin or CS:SeenObjectPin(e.id)
        end
        local m = byName[e.kind .. e.name]
        if not m then
            m = { kind = e.kind, name = e.name, zones = {}, hasZone = {}, pin = e.pin, k = 0, drops = 0, own = 0 }
            byName[e.kind .. e.name] = m
            merged[#merged + 1] = m
        end
        for _, z in ipairs(e.zones or {}) do
            if not m.hasZone[z] then m.zones[#m.zones + 1], m.hasZone[z] = z, true end
        end
        m.pin = m.pin or e.pin
        if e.chance then
            m.k, m.drops, m.own = m.k + e.k, m.drops + e.chance / 100 * e.k, m.own + (e.own or 0)
        end
    end
    list = merged
    for _, e in ipairs(list) do
        if e.k > 0 then e.chance = math.min(e.drops / e.k, 1) * 100 end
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
    AddHeading(heading, "lootall")
    local rows = {}
    for i = 1, math.min(#list, TableLimit(key)) do
        local e, zones, tip = list[i], nil
        if e.kind == "c" then
            tip = { e.name, "Can contain " .. (CS:ItemName(itemID) or "this item") }
        else
            zones = e.zones
            tip = { e.name }
            ZoneTip(tip, zones)
        end
        tip[#tip + 1] = e.chance and ("%.2f%% over %d times opened"):format(e.chance, e.k) or "No measured rate yet"
        if e.own and e.own > 0 then
            tip[#tip + 1] = ("%d of those are your own"):format(e.own)
        elseif e.chance then
            tip[#tip + 1] = "All counted by other players"
        end
        rows[#rows + 1] = { cells = { e.name, "", zones and ZoneCell(zones) or "",
            e.chance and ("%s%.2f%%|r"):format(GOLD, e.chance) or (GREY .. "no data|r"),
            e.chance and ("%s(%d)|r"):format(GREY, e.k) or "" }, tip = tip, pin = e.pin }
    end
    AddTable({ "Source", "", "Zone", "Chance", "" }, rows, SOURCE_COLUMNS, key, "sources", #list, columns)
    return true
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
            list[#list + 1] = { kind = "g", id = o.id, label = o.name, zones = zones,
                pin = o.pin or CS:SeenObjectPin(o.id), k = 0, own = 0, p = p }
        end
    end
    if #list == 0 then return false end
    -- a row's name, places and level; skinning lists hundreds of creatures, so only shown rows get them unless the
    -- switches or a sort read every row
    local function Complete(g)
        -- for a corpse, a new table once anyone, or a look of ours, adds to what was seen
        local seen = g.kind == "k" and CS:SeenNpc(g.id)
        if g.label and (not seen or g.seen == seen) and g.label ~= "NPC " .. g.id then return end
        g.seen = seen
        if g.kind == "k" then
            g.label = CS:NpcName(g.id) or CS:SeenNpcName(g.id) or ("NPC " .. g.id)
            local entry = { zones = CS:GetPlaces(g.id), npc = g.id, level = CS:NpcLevel(g.id) }
            if #entry.zones == 0 then entry.zones = CS:NpcZones(g.id) or {} end
            FillSeen(entry, g.id)
            g.zones, g.pin, g.level = entry.zones, entry.pin or CS:GetPin(g.id), entry.level
        else
            local qname, qzones, qpin = CS:ObjectInfo(g.id)
            g.label = qname or g.n or ("Object " .. g.id)
            -- players' zones, then Forever's from the built-in data, then QuestieDB's, which are classic's
            g.zones = WithSeen(CS:SeenObjectZones(g.id), WithSeen(CS:NodeZones(g.id) or {}, qzones))
            g.pin = qpin or CS:SeenObjectPin(g.id)
        end
    end
    -- a node's skill levels, or a corpse's at its lowest level after its highest level when it has a range
    local function Levels(g)
        if g.p == "Cultivation" then return nil end
        if g.kind == "g" then return nil, CS:NodeSkill(g.id) end
        local lo, hi = CS.LevelRange(g.level)
        if g.kind ~= "k" or not lo then return nil end
        return hi ~= lo and hi or nil, CS.CorpseSkill(lo)
    end
    local columns = { { function(g) return Lower(g.label) end },
        { function(g) return ("%s%04d"):format(g.p or "", select(2, Levels(g)) or 0) end },
        { function(g) return Lower(g.zones[1]) end }, { function(g) return CS.RateFloor(g.chance and g.chance / 100, g.k) end, true },
        { function(g) return g.k end, true }, default = 4 }
    local sortBy = SortChoice("gathering", columns)
    if sourceFilter or sortBy then
        -- chance and count need nothing more; names, places and levels do
        if sourceFilter or sortBy <= 3 then
            for _, g in ipairs(list) do Complete(g) end
        end
        list = Keep(list, function(g) return Passes(g.zones, g.level) end)
        if #list == 0 then return false end
        ApplySort(list, "gathering", columns)
    end
    local c, ranks = CS.DIFFICULTY_COLOR, CS.data.skills[CS.CharKey()] or {}
    -- the skill needed, coloured by where this character stands; plain without the profession
    local function Need(rank, learn, ...)
        local color = rank and c[CS.SkillStep(rank, learn, ...) or ""]
        return color and (color .. learn .. "|r") or tostring(learn)
    end
    local function SkillLine(learn, yellow, green, grey)
        if not yellow then return ("Skill  %s%d|r"):format(c.orange, learn) end
        return ("Skill  %s%d|r  %s%d|r  %s%d|r  %s%d|r"):format(c.orange, learn, c.yellow, yellow, c.green, green, c.grey, grey)
    end
    local rows = {}
    for i = 1, math.min(#list, TableLimit("gathering")) do
        local g = list[i]
        Complete(g)
        local label, zones, pin = g.label, g.zones, g.pin
        local tip = { label .. (g.p and (" - " .. g.p) or "") }
        if g.p == "Cultivation" then tip[2] = "Grows where a tauren casts Cultivation on a herb" end
        local how = g.p and (GREY .. g.p .. "|r") or ""
        local hi, learn, yellow, green, grey = Levels(g)
        if learn then
            local rank = ranks[g.p]
            how = how .. " " .. Need(rank, learn, yellow, green, grey)
            local hiLearn = learn
            if hi then
                hiLearn = CS.CorpseSkill(hi)
                how = how .. "-" .. Need(rank, CS.CorpseSkill(hi))
                tip[#tip + 1] = ("Level %d:  %s"):format(CS.LevelRange(g.level), SkillLine(learn, yellow, green, grey))
                tip[#tip + 1] = ("Level %d:  %s"):format(hi, SkillLine(CS.CorpseSkill(hi)))
            else
                tip[#tip + 1] = SkillLine(learn, yellow, green, grey)
            end
            if rank and rank < learn then
                tip[#tip + 1] = ("You %sneed %d more skill|r (%s %d)"):format(RED, learn - rank, g.p, rank)
            elseif rank then
                tip[#tip + 1] = ("You %s%s|r (%s %d)"):format(c[CS.SkillStep(rank, learn, yellow, green, grey) or ""] or "",
                    rank >= hiLearn and "can gather it now" or "can gather the lower levels now", g.p, rank)
            end
        end
        ZoneTip(tip, zones)
        tip[#tip + 1] = g.chance and ("%.2f%% over %d times gathered"):format(g.chance, g.k) or "Nobody gathered it yet"
        if g.chance then
            tip[#tip + 1] = g.own > 0 and ("%d of those are your own"):format(g.own) or "All counted by other players"
        end
        -- the profession sits in the level column, so names keep their room
        rows[#rows + 1] = { cells = { label, how, ZoneCell(zones),
            g.chance and ("%s%.2f%%|r"):format(GOLD, g.chance) or (GREY .. "no data|r"),
            g.chance and ("%s(%d)|r"):format(GREY, g.k) or "" }, tip = tip, pin = pin }
    end
    AddHeading(("Gathered from %d source%s"):format(#list, #list == 1 and "" or "s"), "mine")
    AddTable({ "Source", "How", "Zone", "Chance", "" }, rows, SOURCE_COLUMNS, "gathering", "sources", #list, columns)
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
            if f and f:IsShown() then Render(true) end
        end)
    end

    -- Items players disenchanted into this one, with how often each gave it: by tier, or each item on its own. Items of
    -- one tier share a loot table, so their counts add up to one surer chance
    function AddDisenchants(itemID)
        local list, items = {}, 0
        local byItem = CS.data.settings.deByItem
        local function AddItem(id, t)
            if not t.items[itemID] then return end
            CS:LoadItem(id)
            list[#list + 1] = { id = id, name = CS:ItemName(id) or CS:QuestieItemName(id) or ("Item " .. id), k = t.k,
                drops = t.items[itemID], own = t.own }
        end
        for _, t in pairs(CS:Disenchants()) do
            if t.items[itemID] then items = items + 1 end
        end
        if items == 0 then return false end
        local pools, loose
        if byItem then
            for id, t in pairs(CS:Disenchants()) do AddItem(id, t) end
        else
            pools, loose = CS:DisenchantPools()
            for _, p in ipairs(pools or {}) do
                if p.items[itemID] then
                    local kind, levels = TierName(p.tier, p.class)
                    list[#list + 1] = { tier = true, quality = p.tier[1], kind = kind, levels = levels,
                        name = kind .. " for " .. levels, k = p.k, drops = p.items[itemID], own = p.own }
                end
            end
            for id, t in pairs(loose or {}) do AddItem(id, t) end
            -- every item that gives it still loads
            if #list == 0 then
                AddHeading(("Disenchanted from %d item%s"):format(items, items == 1 and "" or "s"), "enchant")
                AddLoading()
                return true
            end
        end
        for _, e in ipairs(list) do e.chance = math.min(e.drops / e.k, 1) * 100 end
        local columns = { { function(e) return Lower(e.name) end }, nil, nil,
            { function(e) return CS.RateFloor(e.chance and e.chance / 100, e.k) end, true }, { function(e) return e.k end, true },
            default = 4 }
        ApplySort(list, "disenchants", columns)
        local rows = {}
        for i = 1, math.min(#list, TableLimit("disenchants")) do
            local e = list[i]
            local tip = { e.name, ("%.2f%% over %d disenchanted"):format(e.chance or 0, e.k) }
            local name
            if e.tier then
                name = ITEM_QUALITY_COLORS[e.quality].hex .. e.kind .. "|r for " .. e.levels
            else
                local color = QualityColor(e.id)
                name = color and (color.hex .. e.name .. "|r") or e.name
            end
            tip[#tip + 1] = (e.own or 0) > 0 and ("%d of those are your own"):format(e.own) or "All counted by other players"
            rows[#rows + 1] = { cells = { name, "", "", ("%s%.2f%%|r"):format(GOLD, e.chance or 0), ("%s(%d)|r"):format(GREY, e.k) },
                tip = tip, item = not e.tier and e.id or nil }
        end
        local top = cursor - 14
        AddHeading(("Disenchanted from %d item%s"):format(items, items == 1 and "" or "s"), "enchant")
        -- the switch sits on the heading's line, clear of the table's own Show more rows
        local switch = detail.ByItem
        switch.Text:SetText(LIGHTGRAY_FONT_COLOR:WrapTextInColorCode("Each item"))
        switch:SetChecked(byItem)
        switch:SetPoint("TOPLEFT", DETAIL_W - 90, top + 3)
        switch:Show()
        AddTable({ byItem and "Item" or "Item type", "", "", "Chance", "" }, rows, SOURCE_COLUMNS, "disenchants", "sources",
            #list, columns)
        return true
    end

    -- What a weapon or armor piece disenchants into, from every counted disenchant of its type. Enchanters also see
    -- what the loot rules name but nobody has counted, as only they see those rules elsewhere
    function AddDisenchantsInto(itemID)
        if not CS:MayDisenchant(itemID) then return end
        AddSection("What it disenchants into")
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
            has[id] = { id = id, name = CS:ItemName(id) or ("Item " .. id), k = tierPool.k, rare = rare,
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
            local tip = { e.name, e.chance and ("%.2f%% over %d disenchanted"):format(e.chance, e.k) or "Nobody has counted it yet" }
            if e.chance then
                tip[#tip + 1] = tierPool.own > 0 and ("%d of those are your own"):format(tierPool.own)
                    or "All counted by other players"
            end
            if e.rare then tip[#tip + 1] = "Only now and then" end
            tip[#tip + 1] = GOLD .. "Click to see where else it comes from|r"
            rows[i] = { cells = { color and (color.hex .. e.name .. "|r") or e.name, "", "",
                e.chance and ("%s%.2f%%|r"):format(GOLD, e.chance) or (GREY .. "no data|r"),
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
    slot:SetPoint("TOPLEFT", 0, cursor)
    slot.Text:SetWidth(DETAIL_W - SLOT - 20)
    cursor = cursor - SLOT - 8
    return true
end

-- An item as a slot with its quality-coloured name and a grey note: hover for its tooltip, click for its page
local function ItemSlotLine(itemID, note, col)
    CS:LoadItem(itemID)
    local name, q = CS:ItemName(itemID) or ("item " .. itemID), QualityColor(itemID)
    local slot = AddSlot(itemID, nil, (q and (q.hex .. name .. "|r") or name) .. "\n" .. GREY .. note .. "|r")
    slot:SetPoint("TOPLEFT", col * REAGENT_COL, cursor)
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
-- kept, most recent last in order: 250 pages held 10 MB. One table, as this file has no locals to spare
local dropLists = { lists = {}, order = {} }

local function DropList(itemID, qs, key)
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
    if #order > 20 then kept.lists[table.remove(order, 1)] = nil end
    kept = kept.lists[slot]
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
        entry.chance, entry.kills, entry.own, entry.sample = r.chance, r.kills, r.own, r.sample
    end
    -- QuestieDB has no spawns for many Forever creatures; the built-in places, then its main zone, fill in
    for _, e in ipairs(list) do
        if e.zones and #e.zones == 0 then e.zones = CS:GetPlaces(e.npc) end
        if e.zones and #e.zones == 0 then e.zones = CS:NpcZones(e.npc) or {} end
    end
    dropLists.lists[slot] = { qs = qs, list = list }
    return list
end

-- Every creature that drops an item, best measured rate first, then this zone's, then by name; nothing is cut. heading
-- formats the count ("Recipe dropped by %d creature%s" when nil); key names the table
local function AddDrops(itemID, qs, heading, key)
    key = key or "drops"
    local list = DropList(itemID, qs, key)
    if #list == 0 then return false end
    local here = GetRealZoneText()
    -- a light entry's main zone stands in for its places until a row shows it
    local function ZoneOf(e) return e.zones and e.zones[1] or e.main end
    local all = list
    local function Complete(e)
        local zone, name = ZoneOf(e), e.name
        if e.source then
            CS:FillDropper(e.source)
            e.zones, e.pin, e.level, e.rank, e.source = e.source.zones, e.source.pin, e.source.level, e.source.rank, nil
        end
        if not e.level then
            local level, rank = CS:NpcLevel(e.npc)
            e.level, e.rank = level, e.rank or rank
        end
        -- a new table once anyone, or a look of ours, adds to what was seen
        local seen = CS:SeenNpc(e.npc)
        if e.seen ~= seen then
            e.seen = seen
            FillSeen(e, e.npc)
        end
        if e.name == "NPC " .. e.npc then e.name = CS:SeenNpcName(e.npc) or e.name end
        if ZoneOf(e) ~= zone or e.name ~= name then all.sortedIn = nil end
    end
    local columns = { { function(e) return Lower(e.name) end }, { function(e) return (CS.LevelRange(e.level)) end },
        { function(e) return Lower(e.zones[1]) end }, { function(e) return CS.RateFloor(e.chance and e.chance / 100, e.sample) end, true },
        { function(e) return e.chance and e.kills end, true }, default = 4 }
    -- rows past the table's fold aren't built: a reagent can drop from hundreds of creatures, redrawn on every loot;
    -- the switches and a level or zone sort need every row's level and places, so only then are all completed
    local sortBy, descending = SortChoice(key, columns)
    -- the order is kept until the zone, the sort or a shown row's name or zone changes: Aquamarine's 1,700 creatures
    -- took 3.7 ms a redraw. Not with the switches or a level or zone sort, which fill in every row first
    local order = not sourceFilter and sortBy ~= 2 and sortBy ~= 3
        and (here .. "|" .. tostring(sortBy) .. tostring(descending))
    if not order or all.sortedIn ~= order then
        table.sort(list, function(a, b)
            if (a.chance or -1) ~= (b.chance or -1) then return (a.chance or -1) > (b.chance or -1) end
            local ah, bh = ZoneOf(a) == here, ZoneOf(b) == here
            if ah ~= bh then return ah end
            if a.name ~= b.name then return a.name < b.name end
            return a.npc < b.npc
        end)
        if sourceFilter or sortBy then
            if sourceFilter or sortBy == 2 or sortBy == 3 then
                for _, e in ipairs(list) do Complete(e) end
            end
            list = Keep(list, function(e) return Passes(e.zones, e.level) end)
            if #list == 0 then return false end
            ApplySort(list, key, columns)
        end
        all.sortedIn = order or nil
    end
    AddHeading((heading or "Recipe dropped by %d creature%s"):format(#list, #list == 1 and "" or "s"), "attack")
    local rows = {}
    for i = 1, math.min(#list, TableLimit(key)) do
        local e = list[i]
        Complete(e)
        local name = e.rank and (e.name .. GOLD .. " " .. e.rank .. "|r") or e.name
        -- rate and corpse count in their own right-aligned columns, so digits and % signs line up
        local chance = e.chance and ("%s%.2f%%|r"):format(GOLD, e.chance) or (GREY .. "no data|r")
        local corpses = e.chance and ("%s(%d)|r"):format(GREY, e.kills) or ""
        local tip = { e.name }
        if e.rank then tip[#tip + 1] = e.rank end
        if e.level then tip[#tip + 1] = "Level " .. e.level end
        ZoneTip(tip, e.zones)
        tip[#tip + 1] = e.chance and (("%.2f%% over %d corpses looted"):format(e.chance, e.kills))
            or "No measured drop rate yet"
        if e.own and e.own > 0 then tip[#tip + 1] = ("%d of those corpses are your own"):format(e.own) end
        rows[#rows + 1] = { cells = { name, e.level and tostring(e.level) or "", ZoneCell(e.zones), chance, corpses }, tip = tip, pin = e.pin }
    end
    AddTable({ "Creature", "Level", "Zone", "Chance", "" }, rows, SOURCE_COLUMNS, key, "sources", #list, columns)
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

-- Vendors of an item, this faction only: what players saw (with price) joined with QuestieDB's list; heading takes the count
local function AddVendors(itemID, qs, heading)
    local byNpc, list = {}, {}
    for _, v in ipairs(CS:GetVendors(itemID) or {}) do
        local entry = { name = v.name, zones = v.zone and { v.zone } or {}, pin = v.pin }
        byNpc[v.npc] = entry
        list[#list + 1] = entry
    end
    for _, e in ipairs(qs and qs.vendors or {}) do
        local entry = byNpc[e.npc]
        if entry then
            if #entry.zones == 0 then entry.zones = e.zones end
            entry.pin = entry.pin or e.pin
        elseif not (e.givesIt and CS:StoreLacks(e.npc, itemID)) then
            entry = { name = e.name, zones = e.zones, pin = e.pin }
            byNpc[e.npc] = entry
            list[#list + 1] = entry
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
    for npc, p in pairs(seen) do Seen(npc, p[3], own[npc] ~= nil) end
    local costs, ownCosts = CS:VendorCosts(itemID)
    for npc, c in pairs(costs) do Seen(npc, c.name, ownCosts[npc] ~= nil) end
    if #list == 0 then return false end
    local prices, limited = CS:VendorPrices(itemID), CS:VendorsLimited(itemID)
    for npc, entry in pairs(byNpc) do
        local p, cost = CS:PickPrice(prices[npc], npc), costs[npc]
        entry.id, entry.prices, entry.cost, entry.limited = npc, prices[npc], cost, limited[npc] == true
        entry.price = p and cost and (CS.Money(p.copper) .. " " .. CS.CostText(cost)) or p and CS.PriceText(p)
            or cost and CS.CostText(cost) or ""
        -- one asking tokens sorts after those asking money alone
        entry.unit = p and not cost and p.copper / p.stack or nil
        entry.label = p and CS.PriceLabel(p.tier, p.bartering)
        if #entry.zones == 0 then entry.zones = CS:NpcZones(npc) or {} end
        FillSeen(entry, npc)
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    list = Keep(list, function(v) return Passes(v.zones) end)
    if #list == 0 then return false end
    local key = heading and "buy" or "vendors"
    local columns = { { function(v) return Lower(v.name) end }, nil, { function(v) return Lower(v.zones[1]) end },
        { function(v) return v.unit end } }
    ApplySort(list, key, columns)
    AddHeading((heading or "Recipe sold by %d vendor%s"):format(#list, #list == 1 and "" or "s"), "buy")
    local rows = {}
    for _, v in ipairs(list) do
        local tip = { v.name }
        ZoneTip(tip, v.zones)
        PriceTip(tip, v)
        rows[#rows + 1] = { cells = { v.name, "", ZoneCell(v.zones), v.price, v.label and (GREY .. v.label .. "|r") or "" },
            tip = tip, pin = v.pin }
    end
    AddTable({ "Vendor", "", "Zone", "Price", "" }, rows, SOURCE_COLUMNS, key, "sources", nil, columns)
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
    table.sort(list, function(a, b) return (a.zone or "~") < (b.zone or "~") end)
    if likely then
        AddHeading(("Likely taught by %d %s trainer%s"):format(#list, CS.recipes[recipeID].p, #list == 1 and "" or "s"),
            "trainer")
        AddText(GREY .. "Not seen taught yet; these teach recipes of this level or higher.|r")
    else
        AddHeading(("Taught by %d trainer%s"):format(#list, #list == 1 and "" or "s"), "trainer")
    end
    local rows = {}
    -- likely trainers show no price: none was seen for this recipe
    local prices = likely and {} or CS:TrainerPrices(recipeID)
    for _, t in ipairs(list) do
        -- a trainer listed without a map (players' records) still has its built-in or QuestieDB place
        local seen = { zones = t.zone and { t.zone } or CS:GetPlaces(t.npc), pin = t.pin }
        if #seen.zones == 0 then seen.zones = CS:NpcZones(t.npc) or {} end
        FillSeen(seen, t.npc)
        t.zone, t.pin = seen.zones[1], seen.pin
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
    return ("%scan learn it now|r (%s %d)"):format(CS.DIFFICULTY_COLOR[diff or ""] or "", rec.p, rank)
end

-- The skill colours, then where this character and each alt with the profession stand
function AddSkill(recipeID, rec)
    local learn, yellow, green, grey = CS:SkillRange(recipeID)
    local c = CS.DIFFICULTY_COLOR
    if yellow then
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
    local myClass = UnitClass("player")
    if myClass == rec.p then
        local mine = UnitLevel("player")
        AddText(mine >= level and "You can learn it" or ("You can learn it %sat level %d|r (you are %d)"):format(RED, level, mine))
    end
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
    if info.teach > 0 and not CS:TrainerInstead(info.teach) then
        local name = CS:ItemName(info.teach) or "Recipe item"
        local tq = QualityColor(info.teach)
        if tq then name = tq.hex .. name .. "|r" end
        local slot = AddSlot(info.teach, nil, name .. (info.bound and (GREY .. "  (binds when picked up)|r") or ""))
        slot:SetPoint("TOPLEFT", 0, cursor)
        slot.Text:SetWidth(DETAIL_W - SLOT - 20)
        cursor = cursor - SLOT - 8
    end
    if info.skill > 0 then AddText(("Requires %s (%d)"):format(rec.p or "?", info.skill)) end
    AddSkill(recipeID, rec)
    for i = 1, #info.rep, 2 do
        local fdata = C_Reputation.GetFactionDataByID(info.rep[i])
        local standing = _G["FACTION_STANDING_LABEL" .. info.rep[i + 1]] or info.rep[i + 1]
        AddText(("Requires %s with %s"):format(standing, fdata and fdata.name or ("faction " .. info.rep[i])))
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
        local zones = AreaList(info.vendors, 2)
        if zones ~= "" then
            AddText("Vendor: " .. zones)
        else
            AddText("Sold only to the opposite faction")
        end
        shown = true
    end
    if AddQuests(recipeID, qs, info.teach) then
        shown = true
    elseif how:find("q") then
        local zones = AreaList(info.quests, 3, true)
        AddText(zones ~= "" and ("Quest in " .. zones) or "Quest for the opposite faction only")
        shown = true
    end
    if info.teach > 0 and AddDrops(info.teach, qs) then
        shown = true
    elseif how:find("d") then
        AddText("Drops from creatures (none recorded yet)")
        shown = true
    end
    if AddObjects(info.teach, qs, "Found in", "objects") then
        shown = true
    elseif how:find("w") then
        AddText("Found in a world object")
        shown = true
    end
    if how:find("c") then
        AddText("Crafted by another profession")
        shown = true
    end
    if not shown and not how:find("[al]") then
        AddText(GREY .. (info.teach > 0 and "Where the recipe item comes from isn't recorded yet"
            or "No recipe item teaches it, so most likely a trainer; none recorded yet") .. "|r")
    end
end

local function BuildDetail(panel)
    detail = {}
    -- Textures load in the background and draw nothing until then (checked in game 2026-11-30): a new background goes
    -- on the second texture and takes over once its file is in, so the pane never shows empty
    detail.Background, detail.BackgroundNext = panel:CreateTexture(nil, "BACKGROUND"), panel:CreateTexture(nil, "BACKGROUND")
    detail.Background:SetAllPoints()
    detail.BackgroundNext:SetAllPoints()
    detail.BackgroundNext:SetAlpha(0)
    local watcher, waited = CreateFrame("Frame", nil, panel), 0
    local function Swap()
        watcher:SetScript("OnUpdate", nil)
        detail.Background, detail.BackgroundNext = detail.BackgroundNext, detail.Background
        detail.Background:SetAlpha(1)
        detail.BackgroundNext:SetAlpha(0)
    end
    function detail.SetBackground(atlas)
        if detail.atlas == atlas then return end
        detail.atlas = atlas
        detail.BackgroundNext:SetAtlas(atlas)
        if detail.BackgroundNext:IsObjectLoaded() then return Swap() end
        -- a second at most, then shown however far it got; a frame counts 0.1 s at most, or one hitch ends the wait
        waited = 0
        watcher:SetScript("OnUpdate", function(_, elapsed)
            waited = waited + math.min(elapsed, 0.1)
            if detail.BackgroundNext:IsObjectLoaded() or waited > 1 then Swap() end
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
    detail.scroll = scroll

    detail.Output = ItemSlot(content)
    detail.Output:SetPoint("TOPLEFT", 0, -6)
    detail.Name = Text(content, "GameFontHighlightMed2")
    detail.Name:SetPoint("TOPLEFT", detail.Output, "TOPRIGHT", 12, -2)
    detail.Name:SetWidth(DETAIL_W - SLOT - 12)
    detail.Name:SetWordWrap(false)
    detail.Sub = Text(content, "GameFontHighlight")
    detail.Sub:SetPoint("TOPLEFT", detail.Name, "BOTTOMLEFT", 0, -5)
    detail.Sub:SetWidth(DETAIL_W - SLOT - 12)
    detail.Name:SetWidth(DETAIL_W - SLOT - 12 - 120)
    -- the tools and station a recipe needs, under its name as the profession window shows them
    detail.Needs = Text(content, "GameFontHighlight")
    detail.Needs:SetPoint("TOPLEFT", detail.Sub, "BOTTOMLEFT", 0, -4)
    detail.Needs:SetWidth(DETAIL_W - SLOT - 12)

    -- the profession window's favourite star and "Track" checkbox
    local star = CreateFrame("Button", nil, content)
    star:SetSize(20, 18)
    star:SetPoint("TOPRIGHT", 0, -6)
    star.Icon = star:CreateTexture(nil, "ARTWORK")
    star.Icon:SetAllPoints()
    star:SetHighlightAtlas("auctionhouse-icon-favorite-off", "ADD")
    star:SetScript("OnClick", function()
        CS:SetFavorite(selectedRecipe, not CS:IsFavorite(selectedRecipe))
        Render(true)
    end)
    star:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_NONE")
        GameTooltip_AddHighlightLine(GameTooltip, CS:IsFavorite(selectedRecipe) and "Remove from favorites" or "Add to favorites")
        GameTooltip:Show()
        PlaceTip(self)
    end)
    star:SetScript("OnLeave", GameTooltip_Hide)
    detail.Favorite = star

    local track = CreateFrame("CheckButton", nil, content, "CheckboxWithLabelTemplate")
    track:SetSize(26, 26)
    track.Text:SetText(LIGHTGRAY_FONT_COLOR:WrapTextInColorCode("Track"))
    -- one line with the star: the box, its label, then the star at the right edge
    track:SetPoint("RIGHT", star, "LEFT", -(track.Text:GetStringWidth() + 14), 0)
    track:SetScript("OnClick", function(self)
        CS:SetTracked(selectedRecipe, self:GetChecked())
        Render(true)
    end)
    detail.Track = track

    -- the reagent sources' switches, placed in the flow above the source tables
    local function Switch(setting, tip)
        local box = CreateFrame("CheckButton", nil, content, "CheckboxWithLabelTemplate")
        box:SetSize(24, 24)
        box:SetScript("OnClick", function(self)
            CS.data.settings[setting] = self:GetChecked()
            ShowDetail(true)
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
    detail.ZoneOnly = Switch("zoneOnly", function()
        return "Only sources in " .. (GetRealZoneText() or "this zone") .. ", where you are now"
    end)
    detail.NearLevel = Switch("nearLevel", function()
        return ("Only creatures within %d levels of yours; those of unknown level stay listed"):format(NEAR_LEVELS)
    end)
    detail.ByItem = Switch("deByItem", function()
        return "Each item's own chance, instead of items of one type added up"
    end)
end

local function ResetDetail()
    for kind, list in pairs(pool) do
        for _, w in ipairs(list) do
            w:Hide()
            if w.Text then w.Text:Hide() end
        end
        used[kind] = 0
    end
    detail.Output:Hide()
    detail.Name:SetText("")
    detail.Sub:SetText("")
    detail.Needs:SetText("")
    detail.Favorite:Hide()
    detail.Track:Hide()
    detail.ZoneOnly:Hide()
    detail.NearLevel:Hide()
    detail.ByItem:Hide()
end

-- keep: a redraw of the same recipe (show-more, new bag counts, a list refresh) stays where the reader is
local shownRecipe
local function ShownKey()
    return itemPage and currentItem and ("item:" .. currentItem) or selectedRecipe
end

function ShowDetail(keep)
    if not keep or ShownKey() ~= shownRecipe then wipe(groupNeed) end
    wipe(groupDrawn)
    needGrew = false
    DrawDetail(keep)
    -- a later table of a group came out wider than an earlier one: draw once more with the group's widths
    if needGrew then
        wipe(groupDrawn)
        needGrew = false
        DrawDetail(true)
    end
end

-- A recipe's reagents as the profession window shows them, two to a line, with what this character and its alts have
function AddReagents(rec)
    for i, r in ipairs(rec.r) do
        local id, qty = r[1], r[2]
        local name = CS:ItemName(id) or ("item " .. id)
        local have, alts, bank = CS:ItemCounts(id)
        local label = (have < qty and RED or "") .. have .. "/" .. qty .. (have < qty and "|r" or "") .. " "
            .. (id == currentItem and (GOLD .. name .. "|r") or name)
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
        slot:SetPoint("TOPLEFT", col * REAGENT_COL, cursor)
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

local function AddWhereToGet(itemID, makersShown)
    local qs = CS:GetItemSources(itemID)
    local settings = CS.data.settings
    -- the creature list asks for drop rates only when the counts changed; gathering's are read here, once
    local gathers = CS:GetGatherRates(itemID) or false
    local creatures = HasCreatures(qs, #DropList(itemID, qs, "reagentDrops") > 0, gathers)
    cursor = cursor - 4
    local top = cursor
    detail.ZoneOnly.Text:SetText(LIGHTGRAY_FONT_COLOR:WrapTextInColorCode("This zone only"))
    detail.NearLevel.Text:SetText(LIGHTGRAY_FONT_COLOR:WrapTextInColorCode("Creatures near your level"))
    detail.ZoneOnly:SetChecked(settings.zoneOnly)
    detail.NearLevel:SetChecked(settings.nearLevel)
    detail.ZoneOnly:SetPoint("TOPLEFT", 0, cursor)
    detail.NearLevel:SetPoint("TOPLEFT", DETAIL_W / 2, cursor)
    detail.ZoneOnly:Show()
    detail.NearLevel:SetShown(creatures)
    cursor = cursor - 28
    local zone = settings.zoneOnly and GetRealZoneText() or nil
    if zone == "" then zone = nil end
    local level = creatures and settings.nearLevel and UnitLevel("player") or nil
    sourceFilter = (zone or level) and { zone = zone and CS.ZoneKey(zone), level = level } or nil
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
        detail.ZoneOnly:Hide()
        detail.NearLevel:Hide()
        cursor = top
        AddText(GREY .. "No source recorded yet.|r")
    end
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
                selectedRecipe = recipeID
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
    FillSlot(detail.Output, itemID)
    local color = QualityColor(itemID)
    detail.Name:SetText(CS:ItemName(itemID) or ("item " .. itemID))
    if color then detail.Name:SetTextColor(color.r, color.g, color.b) else detail.Name:SetTextColor(1, 1, 1) end
    local uses, taught = CS:GetUses(itemID), CS:GetTaught(itemID)
    -- gear is neither: its bag counts aren't kept and it has no source data, only what it disenchants into
    local counted = CS:IsCountedItem(itemID)
    detail.Sub:SetText(uses and ("Used in %d recipe%s"):format(#uses, #uses == 1 and "" or "s")
        or taught and ("Teaches " .. (CS.recipes[taught[1]].n or "a recipe") .. (#taught > 1 and (" and %d more"):format(#taught - 1) or ""))
        or not counted and "" or (GREY .. "Not used in any recipe you can learn|r"))
    cursor = -6 - SLOT
    -- the compendium keeps its list, so the recipes that use the reagent are one click away here
    if compendium and uses then
        cursor = cursor - 6
        AddRow({ { "|A:Cursor_trainer_32:18:18|a " .. GOLD .. ("Used in %d recipe%s|r"):format(#uses, #uses == 1 and "" or "s"), DETAIL_W } },
            { "Click to see the recipes that use it" }, nil, function() Browser:Show("item:" .. itemID) end)
    end
    if not counted then
        AddDisenchantsInto(itemID)
        content:SetHeight(-cursor + 12)
        return
    end
    local have, alts, bank = CS:ItemCounts(itemID)
    AddSection("You have")
    AddText(have == 0 and (GREY .. "None on this character|r")
        or bank > 0 and ("%d in your bags, %d in your bank"):format(have - bank, bank) or ("%d in your bags"):format(have))
    if #alts > 0 then
        local parts = {}
        for k = 1, #alts do parts[k] = alts[k][1] .. " " .. alts[k][2] end
        AddText(GREY .. "Alts: " .. table.concat(parts, ", ") .. "|r")
    end
    AddDisenchantsInto(itemID)
    local makers = CS:GetMakers(itemID)
    if makers then AddMakers(itemID, makers) end
    AddSection("Where to get it")
    local trained = CS:TrainerInstead(itemID)
    if trained then
        AddText(GREY .. "No source recorded for this item, but trainers teach its recipe:|r")
        AddTaughtBy(trained, CS.recipes[trained], CS:GetLearnInfo(trained))
    else
        AddWhereToGet(itemID, makers ~= nil)
    end
    content:SetHeight(-cursor + 12)
end

function DrawDetail(keep)
    local key = ShownKey()
    keep = keep and key == shownRecipe
    shownRecipe = key
    if not keep then wipe(expanded) end
    ResetDetail()
    if itemPage and currentItem then
        detail.SetBackground("Professions-Recipe-Background")
        if not keep then detail.scroll:SetVerticalScroll(0) end
        return DrawItemPage(currentItem)
    end
    local rec = selectedRecipe and CS.recipes[selectedRecipe]
    local atlas = rec and rec.p and ("Professions-Recipe-Background-" .. rec.p:gsub("%s", ""))
    if not (atlas and C_Texture.GetAtlasInfo(atlas)) then atlas = "Professions-Recipe-Background" end
    detail.SetBackground(atlas)
    if not keep then detail.scroll:SetVerticalScroll(0) end
    cursor = 8 -- the first section's gap brings it to the top
    if not rec and compendium then
        AddSection("Reagent compendium")
        AddText("Pick a zone at the top. Click a reagent to see where it comes from.")
        content:SetHeight(-cursor)
        return
    end
    if not rec then
        AddSection("How to use")
        AddText("Alt+Click an item in your bags, or type in the search box.")
        AddText("Click an item to see what it's used in.")
        AddText("Right-click an item to see how it's made.")
        AddText("Right-click a recipe to favorite or track it.")
        AddText("Click a column title to sort a table.")
        AddText("Click a vendor, trainer or creature to pin it on your map.")
        AddSection("Legend")
        AddText("|A:Professions-Icon-Skill-High:15:13|a  Guaranteed skill-up")
        AddText("|A:Professions-Icon-Skill-Medium:15:13|a  Likely skill-up")
        AddText("|A:Professions-Icon-Skill-Low:15:13|a  Small chance of a skill-up")
        AddText("|A:common-icon-checkmark:14:14|a  You know this recipe")
        AddText(RED .. "Red name|r  Your skill is too low")
        AddText("|cff66bbffBlue name|r  One of your alts knows it, hover to see which")
        if CS.data.settings.opposite then
            AddText((CS.PlayerFaction() == 2 and "|A:AllianceSymbol:16:16|a" or "|A:HordeSymbol:16:16|a") .. "  Only the opposite faction can learn it")
        end
        content:SetHeight(-cursor)
        return
    end

    FillSlot(detail.Output, rec.o, rec.o == nil and selectedRecipe or nil)
    detail.Favorite.Icon:SetAtlas(CS:IsFavorite(selectedRecipe) and "auctionhouse-icon-favorite" or "auctionhouse-icon-favorite-off")
    detail.Favorite:Show()
    detail.Track:SetShown(CS:CanTrack(selectedRecipe))
    detail.Track:SetChecked(CS:IsTracked(selectedRecipe))
    local color = QualityColor(rec.o)
    detail.Name:SetText((rec.n or "?") .. (rec.q and rec.q > 1 and (" x" .. rec.q) or ""))
    if color then detail.Name:SetTextColor(color.r, color.g, color.b) else detail.Name:SetTextColor(1, 1, 1) end
    local who, alt = CS:WhoKnows(selectedRecipe)
    detail.Sub:SetText((rec.p or "?") .. "   " .. (CS.BUILTIN_CLASS and CS.BUILTIN_CLASS[selectedRecipe] and "class spell"
        or who == "me" and "|cff40ff40You know this|r"
        or who == "alt" and (GOLD .. "Known by " .. alt .. "|r")
        or not CS:IsProven(selectedRecipe) and (GREY .. "Not seen in game yet|r")
        or (GREY .. "None of your characters know this|r")))
    local needs = CS.BUILTIN_REQUIRES and CS.BUILTIN_REQUIRES[selectedRecipe]
    detail.Needs:SetText(needs and (GOLD .. "Requires:|r " .. table.concat(needs, ", ")) or "")
    -- a third line reaches below the slot
    cursor = -6 - SLOT - (needs and 10 or 0)

    AddSection("Reagents")
    AddReagents(rec)

    AddLearn(selectedRecipe, rec)

    -- the looked-up reagent's sources under the recipe that uses it
    if currentItem and not madeView and CS.ReagentQty(rec, currentItem) then
        AddSection("Where to get " .. (CS:ItemName(currentItem) or "it"))
        AddWhereToGet(currentItem)
    end
    content:SetHeight(-cursor + 12)
end

-- Frame --------------------------------------------------------------------

local function Build()
    f = CreateFrame("Frame", "CraftseekerBrowser", UIParent, "PortraitFrameTemplate")
    f:SetSize(960, 620)
    f:SetPoint("CENTER")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        CS.data.settings.windowAt = { self:GetLeft(), self:GetTop() }
    end)
    -- where the player last left it
    local at = CS.data.settings.windowAt
    if at then
        f:ClearAllPoints()
        f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", at[1], at[2])
    end
    f:SetFrameStrata("HIGH")
    f:SetClampedToScreen(true)
    f:SetTitle("Craftseeker")
    f:SetPortraitToAsset(DEFAULT_ICON)
    f:Hide()
    tinsert(UISpecialFrames, "CraftseekerBrowser")
    -- the template's X calls HideUIPanel, which refuses addons in combat (UIParentPanelManager, forever branch)
    f.CloseButton:SetScript("OnClick", function() f:Hide() end)

    title = Text(f, "GameFontHighlightLarge2")
    title:SetPoint("TOPLEFT", 66, -30)
    title:SetPoint("RIGHT", -96, 0)
    title:SetWordWrap(false)
    summary = Text(f, "GameFontHighlight")
    summary:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -3)
    summary:SetPoint("RIGHT", -156, 0)
    summary:SetTextColor(0.7, 0.7, 0.7)

    -- Back and Forward, drawn like the game's own page buttons
    local function NavButton(kind, label, step)
        local b = CreateFrame("Button", nil, f)
        b:SetSize(32, 32)
        b:SetNormalTexture("Interface\\Buttons\\UI-SpellbookIcon-" .. kind .. "Page-Up")
        b:SetPushedTexture("Interface\\Buttons\\UI-SpellbookIcon-" .. kind .. "Page-Down")
        b:SetDisabledTexture("Interface\\Buttons\\UI-SpellbookIcon-" .. kind .. "Page-Disabled")
        b:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
        local function Tip(self)
            GameTooltip:SetOwner(self, "ANCHOR_NONE")
            GameTooltip_AddHighlightLine(GameTooltip, label)
            local page = Browser:PageName(step)
            if page then GameTooltip_AddNormalLine(GameTooltip, page) end
            GameTooltip:Show()
            PlaceTip(self)
        end
        -- the tooltip follows each click while the mouse stays on the button; the redraw can take the tooltip away, so
        -- it is drawn again a frame later as well
        b:SetScript("OnClick", function(self)
            Browser:Go(step)
            if self:IsMouseOver() then Tip(self) end
            C_Timer.After(0, function()
                if self:IsShown() and self:IsMouseOver() then Tip(self) end
            end)
        end)
        b:SetScript("OnEnter", Tip)
        b:SetScript("OnLeave", GameTooltip_Hide)
        return b
    end
    navForward = NavButton("Next", "Forward", 1)
    navForward:SetPoint("TOPRIGHT", -14, -32)
    navBack = NavButton("Prev", "Back", -1)
    navBack:SetPoint("RIGHT", navForward, "LEFT", -4, 0)
    Browser.navBack, Browser.navForward = navBack, navForward
    local home = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    home:SetSize(56, 22)
    home:SetText("Home")
    home:SetPoint("RIGHT", navBack, "LEFT", -4, 0)
    home:SetScript("OnClick", function() Browser:Show("") end)
    home:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_NONE")
        GameTooltip_AddHighlightLine(GameTooltip, "The start page")
        GameTooltip:Show()
        PlaceTip(self)
    end)
    home:SetScript("OnLeave", GameTooltip_Hide)
    Browser.home = home

    -- two tabs under the window, as the game's panels have: each returns to where it was left
    local tabs = {
        { "Workbench", "Your favorite and tracked recipes, your reagents, and any item or recipe you look up" },
        { "Compendium", "Every reagent your recipes use, by kind or by zone, and where each comes from" },
    }
    for i, t in ipairs(tabs) do
        local tab = CreateFrame("Button", nil, f, "PanelTabButtonTemplate")
        tab:SetID(i)
        tab:SetText(t[1])
        tab:SetScript("OnClick", function() Browser:SwitchTab(i) end)
        tab:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip_AddHighlightLine(GameTooltip, t[1])
            GameTooltip_AddNormalLine(GameTooltip, t[2])
            GameTooltip:Show()
        end)
        tab:SetScript("OnLeave", GameTooltip_Hide)
    end
    f.Tabs[1]:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 11, 2)
    PanelTemplates_SetNumTabs(f, #tabs)
    PanelTemplates_SetTab(f, 1)
    Browser.tabs = f.Tabs

    local list = CreateFrame("Frame", nil, f)
    list:SetWidth(LIST_W)
    list:SetPoint("TOPLEFT", 5, -72)
    list:SetPoint("BOTTOMLEFT", 5, 5)
    local listBg = list:CreateTexture(nil, "BACKGROUND")
    listBg:SetAtlas("Professions-background-summarylist")
    listBg:SetAllPoints()
    local listBorder = CreateFrame("Frame", nil, list, "NineSlicePanelTemplate")
    listBorder:SetAllPoints()
    NineSliceUtil.ApplyLayoutByName(listBorder, "InsetFrameTemplate")

    -- the profession window's Filter menu; its red reset button shows while any filter is on
    local filterButton = CreateFrame("DropdownButton", nil, list, "WowStyle1FilterDropdownTemplate")
    filterButton:SetPoint("TOPRIGHT", -8, -9)
    -- the reset button sits on the button's top-right corner, over the list border's top edge
    filterButton.ResetButton:SetFrameLevel(listBorder:GetFrameLevel() + 5)
    -- Sources and Slots work like the profession window's: everything ticked, untick to hide
    local function Submenu(root, title, key, entries)
        local sub = root:CreateButton(title)
        sub:CreateButton("Check all", function()
            CS.data.settings.filters[key] = nil
            Render(true)
            return MenuResponse.Refresh
        end)
        sub:CreateButton("Uncheck all", function()
            local hidden = {}
            for _, e in ipairs(entries) do hidden[e[1]] = true end
            CS.data.settings.filters[key] = hidden
            Render(true)
            return MenuResponse.Refresh
        end)
        for _, e in ipairs(entries) do
            sub:CreateCheckbox(e[2], function()
                local hidden = CS.data.settings.filters[key]
                return not (hidden and hidden[e[1]])
            end, function()
                local hidden = CS.data.settings.filters[key] or {}
                hidden[e[1]] = not hidden[e[1]] or nil
                CS.data.settings.filters[key] = next(hidden) and hidden or nil
                Render(true)
            end)
        end
    end
    local slots = {}
    for i, s in ipairs(CS.SLOT_FILTERS) do slots[i] = { s, s } end
    local function CompendiumFilter(key)
        local c = CS.data.settings.cmpFilters or {}
        CS.data.settings.cmpFilters = c
        return c
    end
    filterButton:SetupMenu(function(_, root)
        if compendium then
            root:CreateCheckbox("Used by my professions", function() return CompendiumFilter().mine == true end, function()
                CompendiumFilter().mine = not CompendiumFilter().mine or nil
                Browser:CompendiumChanged()
                Render(true)
            end)
            root:CreateCheckbox("My professions can get it", function() return CompendiumFilter().gather == true end, function()
                CompendiumFilter().gather = not CompendiumFilter().gather or nil
                Browser:CompendiumChanged()
                Render(true)
            end)
            root:CreateDivider()
            local sub = root:CreateButton("Ways to get it")
            for _, w in ipairs(CS.COMPENDIUM_WAYS) do
                if w ~= "Cultivation" or CanCultivate() then
                    sub:CreateCheckbox(w, function()
                        local how = CompendiumFilter().how
                        return not (how and how[w])
                    end, function()
                        local c = CompendiumFilter()
                        c.how = c.how or {}
                        c.how[w] = not c.how[w] or nil
                        if not next(c.how) then c.how = nil end
                        Browser:CompendiumChanged()
                        Render(true)
                    end)
                end
            end
            return
        end
        for _, entry in ipairs(FILTERS) do
            local key = entry[1]
            root:CreateCheckbox(entry[2], function() return CS.data.settings.filters[key] == true end, function()
                CS.data.settings.filters[key] = not CS.data.settings.filters[key] or nil
                Render(true)
            end)
        end
        root:CreateDivider()
        Submenu(root, "Sources", "sources", CS.SOURCE_FILTERS)
        Submenu(root, "Slots", "slots", slots)
    end)
    filterButton:SetDefaultCallback(function()
        if compendium then
            CS.data.settings.cmpFilters = nil
            Browser:CompendiumChanged()
        else
            wipe(CS.data.settings.filters)
        end
        Render(true)
    end)
    filterButton:SetIsDefaultCallback(function()
        if compendium then
            local c = CS.data.settings.cmpFilters
            return not (c and (c.mine or c.gather or c.how))
        end
        return not CS:AnyFilter()
    end)
    Browser.filterButton = filterButton

    searchBox = CreateFrame("EditBox", nil, list, "SearchBoxTemplate")
    searchBox:SetHeight(20)
    searchBox:SetPoint("TOPLEFT", 13, -8)
    searchBox:SetPoint("RIGHT", filterButton, "LEFT", -4, 0)
    searchBox.Instructions:SetText("Item or recipe")
    -- the compendium narrows its own list by reagent name; the Workbench looks items and recipes up
    local function NarrowCompendium(text)
        cmpSearch = strtrim(text):lower()
        Browser:CompendiumChanged()
        Render(true)
    end
    searchBox:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
        if compendium then return NarrowCompendium(self:GetText()) end
        Browser:Show(self:GetText())
    end)
    -- live search; a short delay keeps each keystroke from rebuilding the list. Text we set is never a search, and
    -- nothing promises its event comes before SetText returns, so only userInput tells them apart
    searchBox:HookScript("OnTextChanged", function(self, userInput)
        if not userInput then return end
        Browser:StopTyping()
        Browser.typing = C_Timer.NewTimer(0.3, function()
            Browser.typing = nil
            local text = strtrim(self:GetText())
            if compendium then return NarrowCompendium(text) end
            if text == "" or #text >= 2 then Browser:Show(text, true) end
        end)
    end)
    -- the clear button, once its own click emptied the box: back to the start page, or to the whole compendium
    searchBox.clearButton:HookScript("OnClick", function()
        Browser:StopTyping()
        if (currentQuery or ""):match("^reagents:") then
            if cmpSearch ~= "" then NarrowCompendium("") end
        elseif currentQuery ~= "" then
            Browser:Show("", true)
        end
    end)
    Browser.searchBox = searchBox

    scrollBox = CreateFrame("Frame", nil, list, "WowScrollBoxList")
    scrollBox:SetPoint("TOPLEFT", 8, -35)
    scrollBox:SetPoint("BOTTOMRIGHT", -20, 5)
    local scrollBar = CreateFrame("EventFrame", nil, list, "MinimalScrollBar")
    scrollBar:SetPoint("TOPLEFT", scrollBox, "TOPRIGHT", 2, 0)
    scrollBar:SetPoint("BOTTOMLEFT", scrollBox, "BOTTOMRIGHT", 2, 0)
    local view = CreateScrollBoxListLinearView()
    view:SetElementFactory(function(factory, data)
        if data.header then
            factory("ListHeaderVisualTemplate", InitHeader)
        elseif data.spacer then
            factory("Frame")
        elseif data.divider then
            -- its own frame type, so the pool never hands a divider to a spacer or a recipe row
            factory("CheckButton", InitDivider)
        else
            factory("Button", InitRow)
        end
    end)
    view:SetElementExtentCalculator(function(_, data)
        if data.header then return HEADER_H end
        return data.spacer and SPACER_H or data.divider and DIVIDER_H or ROW_H
    end)
    ScrollUtil.InitScrollBoxListWithScrollBar(scrollBox, scrollBar, view)

    listEmpty = list:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    listEmpty:SetPoint("TOP", 0, -60)
    listEmpty:SetWidth(LIST_W - 40)

    local panel = CreateFrame("Frame", nil, f)
    panel:SetPoint("TOPLEFT", list, "TOPRIGHT", 2, 0)
    panel:SetPoint("BOTTOMRIGHT", -5, 5)
    BuildDetail(panel)
end

local function SetHeading(icon, text, sub, itemID)
    f:SetPortraitToAsset(icon or DEFAULT_ICON)
    title:SetText(text)
    local color = QualityColor(itemID)
    if color then title:SetTextColor(color.r, color.g, color.b) else title:SetTextColor(NORMAL_FONT_COLOR:GetRGB()) end
    summary:SetText(sub or "")
end

-- Views return the list elements, or nil plus a message for the empty list
local homeKeep -- the start page lists the selected recipe, so it stays on the right

-- A start-page section of recipes, by name, that pass the filters
local function RecipeSection(list, title, ids)
    local kept = {}
    for _, id in ipairs(ids) do
        if CS:Shown(id) and CS:PassesFilters(id) then kept[#kept + 1] = id end
    end
    if #kept == 0 then return end
    table.sort(kept, function(a, b) return (CS.recipes[a].n or "") < (CS.recipes[b].n or "") end)
    list[#list + 1] = { header = true, key = title, text = title .. "  " .. GREY .. #kept .. "|r" }
    if IsCollapsed(title) then return end
    for _, id in ipairs(kept) do
        if id == selectedRecipe then homeKeep = true end
        list[#list + 1] = { unbuilt = true, recipeID = id }
    end
    list[#list + 1] = { spacer = true }
end

-- Each of this character's professions on the start page, folded: what it knows, then what it can still learn, by
-- the skill each needs, so the red ones are what it will be able to make. Read once a recipe, not once a comparison
local function SkillFirst(ids)
    local skill = {}
    for _, id in ipairs(ids) do skill[id] = CS:SkillRange(id) or 0 end
    table.sort(ids, function(a, b)
        if skill[a] ~= skill[b] then return skill[a] < skill[b] end
        return (CS.recipes[a].n or "") < (CS.recipes[b].n or "")
    end)
end

local MyProfessionSections
do
    -- The lists kept until what is listed, the shared proofs or the professions change (a skill scan replaces the ranks
    -- table): every bag change redraws the start page, and only the Filter menu is read again
    local mineCache
    local function MyRecipes()
        local ranks, vis, shared = CS.data.skills[CS.CharKey()], CS.visVersion or 0, CS:ProofVersion()
        local c = mineCache
        if c and c.ranks == ranks and c.vis == vis and c.shared == shared then return c.byProf, c.names end
        local skills, byProf, names = ranks or {}, {}, {}
        for id, rec in pairs(CS.recipes) do
            if rec.p and skills[rec.p] and CS:Shown(id) then
                if not byProf[rec.p] then byProf[rec.p], names[#names + 1] = { known = {}, learn = {} }, rec.p end
                local t = byProf[rec.p]
                table.insert(CS:WhoKnows(id) == "me" and t.known or t.learn, id)
            end
        end
        table.sort(names)
        for _, t in pairs(byProf) do
            SkillFirst(t.known)
            SkillFirst(t.learn)
        end
        mineCache = { ranks = ranks, vis = vis, shared = shared, byProf = byProf, names = names }
        return byProf, names
    end

    local function Passing(ids)
        local kept = {}
        for _, id in ipairs(ids) do
            if CS:PassesFilters(id) then kept[#kept + 1] = id end
        end
        return kept
    end

    function MyProfessionSections(list)
        local byProf, names = MyRecipes()
        local filtered = CS:AnyFilter()
        for _, p in ipairs(names) do
            local known, learn = byProf[p].known, byProf[p].learn
            if filtered then known, learn = Passing(known), Passing(learn) end
            local key = "mine:" .. p
            if #known + #learn > 0 then
                list[#list + 1] = { header = true, key = key, text = ("Your %s  %s%d|r"):format(p, GREY, #known + #learn) }
                if not IsCollapsed(key) then
                    for _, part in ipairs({ { "Known", known }, { "To learn", learn } }) do
                        if #part[2] > 0 then
                            local sub = key .. ":" .. part[1]
                            list[#list + 1] = { divider = true, key = sub, text = part[1] .. "  " .. GREY .. #part[2] .. "|r" }
                            for _, id in ipairs(collapsed[sub] and {} or part[2]) do
                                if id == selectedRecipe then homeKeep = true end
                                list[#list + 1] = { unbuilt = true, recipeID = id }
                            end
                        end
                    end
                    list[#list + 1] = { spacer = true }
                end
            end
        end
    end
end

-- A start-page section of reagents, by name; with filters on, each counts only the recipes that pass them
local function ReagentSection(list, title, ids)
    local rows, filtered = {}, CS:AnyFilter()
    for _, itemID in ipairs(ids) do
        local uses = CS:GetUses(itemID)
        if uses and filtered then
            local kept = {}
            for _, id in ipairs(uses) do
                if CS:PassesFilters(id) then kept[#kept + 1] = id end
            end
            uses = #kept > 0 and kept or nil
        end
        if uses then
            rows[#rows + 1] = {
                itemID = itemID, lookup = itemID,
                icon = C_Item.GetItemIconByID(itemID),
                left = CS:ItemName(itemID) or ("item " .. itemID),
                right = #uses .. " recipe" .. (#uses == 1 and "" or "s"),
            }
        end
    end
    if #rows == 0 then return end
    table.sort(rows, function(a, b) return a.left < b.left end)
    list[#list + 1] = { header = true, key = title, text = title .. "  " .. GREY .. #rows .. "|r" }
    if IsCollapsed(title) then return end
    for _, row in ipairs(rows) do list[#list + 1] = row end
    list[#list + 1] = { spacer = true }
end

-- What the tracked recipes still need for one craft each; the tooltip names the cheapest vendor
local function ShoppingSection(list)
    local rows = {}
    for _, e in ipairs(CS:ShoppingList()) do
        local itemID, missing = e[1], e[2]
        local vendor, unit, zone, needs = CS:CheapestVendor(itemID)
        rows[#rows + 1] = {
            itemID = itemID, lookup = itemID, icon = C_Item.GetItemIconByID(itemID),
            left = CS:ItemName(itemID) or ("item " .. itemID), right = missing .. " more",
            cheapest = vendor and ("Cheapest vendor: %s, %s each%s"):format(vendor, CS.Money(math.max(1, math.floor(unit + 0.5))),
                (zone and (", " .. zone) or "") .. (needs and (", requires " .. needs) or "")),
        }
    end
    if #rows == 0 then return end
    table.sort(rows, function(a, b) return a.left < b.left end)
    local key = "Shopping list"
    list[#list + 1] = { header = true, key = key, text = key .. "  " .. GREY .. #rows .. "|r" }
    if IsCollapsed(key) then return end
    for _, row in ipairs(rows) do list[#list + 1] = row end
    list[#list + 1] = { spacer = true }
end

-- Favorites, tracked recipes and what they still need, then the reagents this character carries; the bank's own
-- section says where they are

local function WelcomeView()
    SetHeading(nil, "Look up an item or recipe", ("%d recipes across every profession"):format(CS:CountRecipes()))
    local list, favorites = {}, {}
    for id in pairs(CS.data.favorites) do favorites[#favorites + 1] = id end
    RecipeSection(list, "Favorites", favorites)
    RecipeSection(list, "Tracked", CS:TrackedRecipes())
    ShoppingSection(list)
    local mine = CS.data.items[CS.CharKey()] or {}
    local bags, bank = {}, {}
    for itemID in pairs(mine.bags or {}) do bags[#bags + 1] = itemID end
    for itemID in pairs(mine.bank or {}) do
        if not (mine.bags and mine.bags[itemID]) then bank[#bank + 1] = itemID end
    end
    ReagentSection(list, "Reagents in your bags", bags)
    ReagentSection(list, "Reagents in your bank", bank)
    MyProfessionSections(list)
    if #list == 0 then
        return list, CS:AnyFilter() and FILTERED or "Your favorites, tracked recipes and the reagents you carry show up here."
    end
    return list
end

-- The zones the compendium can show: everywhere, where you are, then each zone a reagent comes from
function Browser.IndexReady()
    Browser:CompendiumChanged()
    if f and f:IsShown() and currentQuery:match("^reagents:") then Render(true) end
end

function ZoneMenuItems(_, root)
    local index, done = CS:ReagentIndex(Browser.IndexReady)
    root:SetScrollMode(400)
    root:CreateButton("All zones", function() Browser:Show("reagents:") end)
    local here = GetRealZoneText()
    if here and here ~= "" then
        root:CreateButton(("This zone: %s"):format(here), function() Browser:Show("reagents:here") end)
    end
    root:CreateDivider()
    if not index then root:CreateTitle(("Finding zones... %d%%"):format(done * 100)) end
    for _, zone in ipairs(index and index.zones or {}) do
        root:CreateButton(zone, function() Browser:Show("reagents:" .. zone) end)
    end
end

-- An open zone menu follows the index as it is built, then lists the zones once it is done
CS.OnIndexProgress = function()
    if not (f and f:IsShown()) then return end
    scrollBox:ForEachFrame(function(row)
        if row.ZoneButton and row.ZoneButton:IsShown() and row.ZoneButton:IsMenuOpen() then row.ZoneButton:GenerateMenu() end
    end)
end

-- How a reagent comes from a zone, the first two ways and a count of the rest
local function Ways(how)
    local ways = {}
    for way in pairs(how) do ways[#ways + 1] = way end
    table.sort(ways)
    if #ways <= 2 then return table.concat(ways, ", ") end
    return ways[1] .. ", " .. ways[2] .. GREY .. " +" .. (#ways - 2) .. "|r"
end

-- The compendium's own filters: reagents of your professions, ones they can get, and the ways to get them
CS.COMPENDIUM_WAYS = { "Herbalism", "Mining", "Skinning", "Cultivation", "Fishing", "Drops", "Vendors", "Chests",
    "Containers", "Crafting", "Disenchanting", "Class abilities" }

local function CompendiumFilters()
    return CS.data.settings.cmpFilters or {}
end

-- The ways unticked; Cultivation only for tauren, the only ones the menu offers it to
local function HiddenWays(cf)
    local how = cf.how or {}
    if not (how.Cultivation and not CanCultivate()) then return how end
    local out = {}
    for w in pairs(how) do if w ~= "Cultivation" then out[w] = true end end
    return out
end

local function AnyCompendiumFilter()
    local c = CompendiumFilters()
    return (c.mine or c.gather or next(HiddenWays(c)) or cmpSearch ~= "") and true or false
end

local function MyGathering()
    local me, out = CS.CharKey(), {}
    for _, p in ipairs({ "Herbalism", "Mining", "Skinning", "Fishing" }) do
        if CS:SkillOf(me, p) then out[p] = true end
    end
    if select(2, UnitRace("player")) == "Tauren" then out.Cultivation = true end
    if CS:SkillOf(me, "Enchanting") then out.Disenchanting = true end
    return out
end

-- Each kind's rows, kept until a filter, the counts, names or the index change: expanding a kind redraws the list
-- and must not look up 500 reagents' recipes again
local cmpVersion, cmpCache = 0, nil
function Browser:CompendiumChanged()
    cmpVersion = cmpVersion + 1
end

-- My professions make it, or my class's ability does (a warlock's Drain Soul)
local function MyCraft(itemID, skills)
    local d = CS.BUILTIN_DEVICES and CS.BUILTIN_DEVICES[itemID] or {}
    for i = 1, #d, 7 do
        if d[i + 3] > 0 and (skills[d[i + 2]] or 0) >= d[i + 3] then return true end
    end
    for _, id in ipairs(CS:GetMakers(itemID) or {}) do
        if skills[CS.recipes[id].p] then return true end
    end
    return false
end
local function MyAbility(itemID)
    local a = CS.ABILITY_SOURCES[itemID]
    return a and select(2, UnitClass("player")) == a[2]:upper() or false
end

local function CompendiumRows(zone, index)
    local key = (zone or "") .. "|" .. cmpVersion .. "|" .. (index and "i" or "")
    -- recipes shown, proofs shared and skill ranks change the rows too; a skill scan replaces the ranks table
    local vis, shared = CS.visVersion or 0, CS:ProofVersion()
    local ranks = CS.data.skills[CS.CharKey()]
    local c = cmpCache
    if c and c.key == key and c.index == index and c.vis == vis and c.shared == shared and c.ranks == ranks then
        return c.sections
    end
    local cf = CompendiumFilters()
    local hidden, gather = HiddenWays(cf), cf.gather and MyGathering()
    local skills, sections = ranks or {}, {}
    local source = zone and index.byZone[zone]
    if not zone then
        source = {}
        for itemID in pairs(CS.usedIn) do source[itemID] = true end
    end
    for itemID, how in pairs(source or {}) do
        local uses = CS:GetUses(itemID)
        if uses and cmpSearch ~= "" and not (CS:ItemName(itemID, true) or ""):lower():find(cmpSearch, 1, true) then
            uses = nil
        end
        if uses and cf.mine then
            local kept = {}
            for _, id in ipairs(uses) do
                if skills[CS.recipes[id].p] then kept[#kept + 1] = id end
            end
            uses = #kept > 0 and kept or nil
        end
        -- the ways to get it: in this zone, or anywhere once the index knows
        local ways = zone and how or (index and index.allWays[itemID])
        if uses and ways and (next(hidden) or gather) then
            local shown, mine = false, not gather or (gather.Disenchanting and CS.DISENCHANTED[itemID]) or MyCraft(itemID, skills)
                or MyAbility(itemID)
            for way in pairs(ways) do
                if not hidden[way] then shown = true end
                if gather and gather[way] then mine = true end
            end
            -- one with no way listed at all stays: unticking a way never says anything about it
            if (next(hidden) and not shown and next(ways)) or not mine then uses = nil end
        end
        if uses then
            local kind = CS:ReagentType(itemID)
            sections[kind] = sections[kind] or {}
            table.insert(sections[kind], { itemID = itemID, lookup = itemID, how = zone and how, n = #uses })
        end
    end
    cmpCache = { key = key, index = index, vis = vis, shared = shared, ranks = ranks, sections = sections }
    return sections
end

-- Names, icons and order only for a section that opens: the headers' counts need none of them, and filters change fast
local function FillRows(rows)
    if rows.filled then return rows end
    rows.filled = true
    for _, row in ipairs(rows) do
        row.icon, row.left = C_Item.GetItemIconByID(row.itemID), CS:ItemName(row.itemID) or ("item " .. row.itemID)
        row.right = row.how and Ways(row.how) or (row.n .. " recipe" .. (row.n == 1 and "" or "s"))
        row.how, row.n = nil, nil
    end
    table.sort(rows, function(a, b) return a.left < b.left end)
    return rows
end

-- Names that arrived go into the kept rows, which are sorted again: true when an open section holds one. Rebuilding
-- instead asked every reagent's name again, and the answers rebuilt it again, twice a second
local function RenameCompendium(arrived)
    if not cmpCache then return false end
    local open = false
    for kind, rows in pairs(cmpCache.sections) do
        local touched = false
        if not rows.filled then rows = {} end
        for _, row in ipairs(rows) do
            local name = arrived[row.itemID] and CS:ItemName(row.itemID, true)
            if name and name ~= row.left then row.left, touched = name, true end
        end
        if touched then
            table.sort(rows, function(a, b) return a.left < b.left end)
            if not IsCollapsed("reagents:" .. CS.REAGENT_TYPES[kind][2]) then open = true end
        end
    end
    return open
end

-- The reagent compendium: every reagent the shown recipes use, by kind, everywhere or from one zone ("here" follows
-- the player). Everywhere lists at once; a zone waits for the index, built a little each frame the first time.
local function CompendiumView(zone)
    compendium = true
    -- a redraw or Back keeps the picked reagent on the right; a new visit starts without one
    if not (renderKeep or restoring) then cmpItem = nil end
    if cmpItem then currentItem, itemPage = cmpItem, true end
    if zone == "here" then zone = GetRealZoneText() end
    if zone == "" then zone = nil end
    local index, done = CS:ReagentIndex(Browser.IndexReady)
    -- the player waits for the first index, which may take a bigger share of each frame; a later one isn't waited for
    CS.indexHurry = index == nil
    -- one zone under several spellings ("Atal'Hakkar", "Atal'hakkar") is shown under the one the index keeps
    if zone and index then zone = index.lookup[CS.ZoneKey(zone)] or zone end
    SetHeading("Interface\\Icons\\INV_Misc_Book_09", "Reagent compendium",
        zone and ("Reagents from %s"):format(zone) or "Every reagent your recipes use")
    local list = { { zoneMenu = true, zoneText = zone or "All zones" }, { spacer = true } }
    -- the filters on how to get a reagent need the index too: without it they'd let everything through
    local cf = CompendiumFilters()
    if not index and (zone or cf.gather or next(HiddenWays(cf))) then
        list[3] = { left = GREY .. ("Finding where each reagent comes from... %d%%|r"):format(done * 100) }
        return list
    end
    local sections = CompendiumRows(zone, index)
    for kind, t in ipairs(CS.REAGENT_TYPES) do
        local rows = sections[kind]
        if rows then
            local key = "reagents:" .. t[2]
            list[#list + 1] = { header = true, key = key, text = t[2] .. "  " .. GREY .. #rows .. "|r" }
            if not IsCollapsed(key) then
                for _, row in ipairs(FillRows(rows)) do list[#list + 1] = row end
                list[#list + 1] = { spacer = true }
            end
        end
    end
    if #list == 2 then
        list[3] = { left = GREY .. (AnyCompendiumFilter() and "No reagent matches the filters."
            or "No reagent your recipes use comes from this zone.") .. "|r" }
    end
    return list
end

local ProfessionSections
-- Search results: reagents, recipe items (patterns, plans...), then recipes; each kind under its own header when
-- more than one kind matched
local function PickerView(hits, uses, items, profs, recipes, query)
    local nItems = #hits + #items
    SetHeading(nil, "Search", ("%d item%s and %d recipe%s match \"%s\""):format(nItems, nItems == 1 and "" or "s",
        #recipes, #recipes == 1 and "" or "s", query))
    if nItems + #recipes == 0 then return nil, "Nothing matches that." end
    local kinds = (#hits > 0 and 1 or 0) + (#items > 0 and 1 or 0) + (#recipes > 0 and 1 or 0)
    local list = {}
    local function ItemSection(title, ids, Right)
        if #ids == 0 then return end
        if kinds > 1 then
            list[#list + 1] = { header = true, key = title, text = title .. "  " .. GREY .. #ids .. "|r" }
            if collapsed[title] then return end
        end
        for _, itemID in ipairs(ids) do
            list[#list + 1] = {
                itemID = itemID, lookup = itemID,
                icon = C_Item.GetItemIconByID(itemID),
                left = CS:ItemName(itemID) or ("item " .. itemID),
                right = Right(itemID),
            }
        end
        list[#list + 1] = { spacer = true }
    end
    ItemSection("Reagents", hits, function(id) return uses[id] .. " recipe" .. (uses[id] == 1 and "" or "s") end)
    -- recipe items under one divider per profession, like a profession's categories, so long names keep their room
    if #items > 0 then
        local title, byProf, names = "Recipe items", {}, {}
        for _, id in ipairs(items) do
            local p = profs[id] or "?"
            if not byProf[p] then byProf[p], names[#names + 1] = {}, p end
            table.insert(byProf[p], id)
        end
        table.sort(names)
        if kinds > 1 then list[#list + 1] = { header = true, key = title, text = title .. "  " .. GREY .. #items .. "|r" } end
        if kinds < 2 or not collapsed[title] then
            for _, p in ipairs(names) do
                local key = title .. ": " .. p
                list[#list + 1] = { divider = true, key = key, text = p .. "  " .. GREY .. #byProf[p] .. "|r" }
                for _, itemID in ipairs(collapsed[key] and {} or byProf[p]) do
                    list[#list + 1] = { itemID = itemID, lookup = itemID, icon = C_Item.GetItemIconByID(itemID),
                        left = CS:ItemName(itemID) or ("item " .. itemID) }
                end
            end
            list[#list + 1] = { spacer = true }
        end
    end
    for _, row in ipairs(ProfessionSections(recipes, nil, true)) do list[#list + 1] = row end
    if #list == 0 then return nil, FILTERED end
    return list
end

-- Recipes in one section per profession, in the order given; reagentID tags optional reagents
local viewRecipes = {} -- every recipe the view holds, filtered out or folded away too: bag changes redraw for these
-- pickNone: a search, whose pane shows How to use until a recipe is clicked
function ProfessionSections(ids, reagentID, pickNone)
    local list, first = {}, nil
    local byProf, profs = {}, {}
    for _, id in ipairs(ids or {}) do viewRecipes[id] = true end
    if ids and CS:AnyFilter() then
        local kept = {}
        for _, recipeID in ipairs(ids) do
            if CS:PassesFilters(recipeID) then kept[#kept + 1] = recipeID end
        end
        ids = kept
    end
    for _, recipeID in ipairs(ids or {}) do
        local p = CS:IsFavorite(recipeID) and FAVORITES or CS.recipes[recipeID].p or "?"
        if not byProf[p] then
            byProf[p] = {}
            profs[#profs + 1] = p
        end
        table.insert(byProf[p], recipeID)
    end
    -- the character's own professions first, then the rest, each alphabetical
    local me = CS.CharKey()
    table.sort(profs, function(a, b)
        if (a == FAVORITES) ~= (b == FAVORITES) then return a == FAVORITES end
        local ma, mb = CS:SkillOf(me, a) ~= nil, CS:SkillOf(me, b) ~= nil
        if ma ~= mb then return ma end
        return a < b
    end)
    for _, p in ipairs(profs) do
        local section = byProf[p]
        -- the profession window's categories in its order; a recipe without one goes under Miscellaneous
        local catOf, catOrder, cats = {}, {}, 0
        for _, id in ipairs(section) do
            local name, rank = CS:Category(id)
            if not name or name == p or p == FAVORITES then name, rank = "Miscellaneous", nil end
            catOf[id] = name
            if not catOrder[name] then cats = cats + 1 end
            catOrder[name] = math.min(catOrder[name] or math.huge, rank or math.huge)
        end
        -- craftable now first, then by skill-up chance like the profession window, red (skill too low) last, then name
        local makeable, order = {}, {}
        for _, id in ipairs(section) do
            makeable[id] = CS:HasMaterials(id)
            order[id] = SKILL_ORDER[CS:Difficulty(id) or ""] or SKILL_ORDER.none
        end
        table.sort(section, function(a, b)
            local ca, cb = catOf[a], catOf[b]
            if ca ~= cb then
                if catOrder[ca] ~= catOrder[cb] then return catOrder[ca] < catOrder[cb] end
                return ca < cb
            end
            if makeable[a] ~= makeable[b] then return makeable[a] end
            if order[a] ~= order[b] then return order[a] < order[b] end
            local na, nb = CS.recipes[a].n or "", CS.recipes[b].n or ""
            if na ~= nb then return na < nb end
            return a < b -- recipes of one name keep one order, whatever order they came in
        end)
        list[#list + 1] = { header = true, key = p, text = p .. "  " .. GREY .. #section .. "|r" }
        local perCat = {}
        for _, id in ipairs(section) do perCat[catOf[id]] = (perCat[catOf[id]] or 0) + 1 end
        local shownCat
        for _, recipeID in ipairs(section) do
            first = first or recipeID
            local cat = catOf[recipeID]
            local catKey = p .. ": " .. cat
            if not collapsed[p] then
                if cats > 1 and cat ~= shownCat then
                    shownCat = cat
                    list[#list + 1] = { divider = true, key = catKey, text = cat .. "  " .. GREY .. perCat[cat] .. "|r" }
                end
                -- its text waits for a frame to show it: most of a long section stays behind "Show all"
                if cats < 2 or not collapsed[catKey] then
                    list[#list + 1] = { unbuilt = true, recipeID = recipeID, reagentID = reagentID }
                end
            end
        end
        if not collapsed[p] then list[#list + 1] = { spacer = true } end
    end
    -- keep the selected recipe when it is still listed
    local keep = false
    for _, id in ipairs(ids or {}) do if id == selectedRecipe then keep = true end end
    if not keep then selectedRecipe = not pickNone and first or nil end
    return list, #profs
end

local function ItemView(itemID)
    if not C_Item.GetItemNameByID(itemID) then C_Item.RequestLoadItemDataByID(itemID) end
    currentItem = itemID
    local uses = CS:GetUses(itemID)
    -- a recipe item lists the recipes it teaches instead
    local taught = not uses and CS:GetTaught(itemID)
    -- reagents and recipe items get a page of their own, opened on a new lookup; a redraw stays on what the reader
    -- picked. Other items have no source data, so they get none.
    local hasSources = CS:IsCountedItem(itemID)
    local gear = CS:MayDisenchant(itemID)
    local hasPage = hasSources or gear
    local page = hasPage and (wasPage or not (renderKeep or restoring))
    local list = ProfessionSections(uses or taught or nil, uses and itemID or nil)
    itemPage = page
    if page then selectedRecipe = nil end
    if hasPage then
        table.insert(list, 1, { page = true, itemID = itemID, icon = C_Item.GetItemIconByID(itemID),
            left = hasSources and "Where to get it" or "What it disenchants into" })
        table.insert(list, 2, { spacer = true })
    end
    local n, nProfs, seen = uses and #uses or 0, 0, {}
    -- the heading counts every recipe, filtered out or not
    for _, id in ipairs(uses or {}) do
        local p = CS.recipes[id].p or "?"
        if not seen[p] then seen[p], nProfs = true, nProfs + 1 end
    end
    local sub = n > 0 and ("Used in %d recipe%s across %d profession%s"):format(n, n == 1 and "" or "s", nProfs, nProfs == 1 and "" or "s")
        or taught and ("Teaches %d %s recipe%s"):format(#taught, CS.recipes[taught[1]].p or "", #taught == 1 and "" or "s")
        or CS.recipeItems[itemID] and "Teaches no recipe you can learn"
        or CS.usedIn[itemID] and "Only used in recipes the opposite faction learns"
        or gear and "Can be disenchanted" or "Not used in any recipe"
    SetHeading(C_Item.GetItemIconByID(itemID), CS:ItemName(itemID) or ("item " .. itemID), sub, itemID)
    if #list == (hasPage and 2 or 0) then
        if n > 0 or taught then return list, FILTERED end
        if CS.recipeItems[itemID] then return list, "Only the opposite faction can learn what this teaches." end
        return list, CS.usedIn[itemID] and "Only used in recipes the opposite faction learns."
            or not gear and "No recipe uses this item." or nil
    end
    return list
end

-- Right-click on an item: the recipes that make it
local function MadeView(itemID)
    if not C_Item.GetItemNameByID(itemID) then C_Item.RequestLoadItemDataByID(itemID) end
    currentItem, madeView = itemID, true
    local makers = CS:GetMakers(itemID)
    local list = ProfessionSections(makers)
    local n = makers and #makers or 0
    -- crafted gear still opens on its recipes, except on Alt+Click: the player holds it and may disenchant it
    local listed, gear = #list > 0, CS:MayDisenchant(itemID)
    if gear then
        table.insert(list, 1, { page = true, itemID = itemID, icon = C_Item.GetItemIconByID(itemID), left = "What it disenchants into" })
        table.insert(list, 2, { spacer = true })
        if Browser.altClicked or wasPage and (renderKeep or restoring) then itemPage, selectedRecipe = true, nil end
    end
    SetHeading(C_Item.GetItemIconByID(itemID), CS:ItemName(itemID) or ("item " .. itemID),
        n > 0 and ("Made by %d recipe%s"):format(n, n == 1 and "" or "s")
            or (CS.madeBy[itemID] and "Only made by the opposite faction" or "No recipe makes this"), itemID)
    if not listed then
        if n > 0 then return list, FILTERED end
        return list, CS.madeBy[itemID] and "Only the opposite faction can make this." or "No recipe makes this item."
    end
    return list
end

local function BuildView(query)
    currentItem, madeView, picking, homeKeep, compendium = nil, false, false, false, false
    CS.indexHurry = false
    -- only the item view shows the item page, and it reads whether the page was up
    wasPage, itemPage = itemPage, false
    wipe(viewRecipes)
    if query == "" then return WelcomeView() end
    local zone = query:match("^reagents:(.*)$")
    if zone then return CompendiumView(zone) end
    local made = tonumber(query:match("^made:(%d+)$"))
    if made then return MadeView(made) end
    local itemID = CS.ItemIDFromText(query)
    -- a crafted item that no recipe uses opens on the recipes that make it
    if itemID and not CS:GetUses(itemID) and CS:GetMakers(itemID) then return MadeView(itemID) end
    if itemID then return ItemView(itemID) end
    local hits, uses = CS:SearchReagentsByName(query)
    local items, profs = CS:SearchRecipeItemsByName(query)
    local recipes = CS:SearchRecipesByName(query)
    if #hits + #items == 1 and #recipes == 0 then return ItemView(hits[1] or items[1]) end
    picking = #recipes > 0
    -- a new search starts on How to use; a redraw or Back keeps the recipe the player picked
    if not (renderKeep or restoring) then selectedRecipe = nil end
    return PickerView(hits, uses, items, profs, recipes, query)
end

-- Each section or category lists LIST_ROWS rows, then a "Show all" row; the selected recipe stays listed
local function Trim(list)
    local out, key, n, held = {}, "", 0, 0 -- "": rows before any header, as a search of one kind has
    local function Close()
        if held > 0 then out[#out + 1] = { more = key, left = GOLD .. ("Show all %d|r"):format(n) } end
        n, held = 0, 0
    end
    for _, e in ipairs(list) do
        if e.header or e.divider or e.spacer then
            Close()
            if e.header or e.divider then key = e.key end
            out[#out + 1] = e
        elseif e.page then
            out[#out + 1] = e
        else
            n = n + 1
            if n <= LIST_ROWS or listedAll[key] or (e.recipeID and e.recipeID == selectedRecipe) then
                out[#out + 1] = e
            else
                held = held + 1
            end
        end
    end
    Close()
    return out
end

-- The rows last handed to the ScrollBox: a new provider rebuilds every frame, so a redraw with equal rows only
-- refreshes the frames shown
local shownList

local function SameRows(a, b)
    if not a or #a ~= #b then return false end
    for i = 1, #a do
        local x, y = a[i], b[i]
        if x.unbuilt and y.unbuilt then
            -- a recipe row's text is read when it is shown, so the recipe is what it is compared by
            if x.recipeID ~= y.recipeID or x.reagentID ~= y.reagentID then return false end
        elseif x ~= y then
            for k, v in pairs(x) do if y[k] ~= v then return false end end
            for k in pairs(y) do if x[k] == nil then return false end end
        end
    end
    return true
end

local function Refresh(frame, data)
    data = data or frame:GetElementData()
    if data.header then
        InitHeader(frame, data)
    elseif data.divider then
        InitDivider(frame, data)
    elseif not data.spacer then
        InitRow(frame, data)
    end
end

-- apart from Render, so /cs profiler shows the ScrollBox's own work: the provider, extents and layout
function Browser:SetRows(list, keepScroll)
    scrollBox:SetDataProvider(CreateDataProvider(list),
        keepScroll and ScrollBoxConstants.RetainScrollPosition or ScrollBoxConstants.DiscardScrollPosition)
end

function Render(keepScroll)
    renderKeep = keepScroll
    if not keepScroll and not restoring then wipe(listedAll) end
    local list, message = BuildView(currentQuery)
    list = list and Trim(list) or {}
    PanelTemplates_SetTab(f, compendium and 2 or 1)
    searchBox.Instructions:SetText(compendium and "Reagent" or "Item or recipe")
    if not currentItem and not picking and not ((keepScroll or restoring) and homeKeep) then selectedRecipe = nil end
    if keepScroll and SameRows(shownList, list) then
        scrollBox:ForEachFrame(Refresh)
    else
        shownList = list
        Browser:SetRows(list, keepScroll)
    end
    -- under the item page row when there is one, clear of it
    listEmpty:SetPoint("TOP", 0, #list > 0 and -95 or -60)
    listEmpty:SetText(message or "")
    ShowDetail(keepScroll)
end

-- Pages visited, for Back and Forward: { query, recipe, page, typed, cmp }. A search typed letter by letter is one
-- entry. Each tab keeps its own, so Back and Forward stay inside the tab shown; cmp is a reagent picked in the compendium
local HISTORY_MAX = 50
local histories = { { at = 0 }, { at = 0 } }
local function TabOf(query) return query:match("^reagents:") and 2 or 1 end
local function History() return histories[compendium and 2 or 1] end

-- the page being left keeps the recipe or item page the reader had up, and its heading: an item's name may not be
-- cached when Back names it later
local function SaveSpot()
    local h = History()
    local e = h[h.at]
    if e then e.recipe, e.page, e.title, e.scroll = selectedRecipe, itemPage, title:GetText(), scrollBox:GetScrollPercentage() end
    -- the tab being left, whatever leaves it, keeps all of it: what is picked, shown in full and scrolled to
    if currentQuery then
        tabSpots[compendium and 2 or 1] = { query = currentQuery, recipe = selectedRecipe, page = itemPage, cmpItem = cmpItem,
            scroll = scrollBox:GetScrollPercentage(), detail = detail.scroll:GetVerticalScroll(),
            listedAll = CopyTable(listedAll), expanded = CopyTable(expanded) }
    end
end

local function UpdateNav()
    local h = History()
    navBack:SetEnabled(h.at > 1)
    navForward:SetEnabled(h.at < #h)
end

local function Remember(query, typed, cmp)
    SaveSpot()
    local h = histories[TabOf(query)]
    local e = h[h.at]
    -- the same lookup again is one step, unless a recipe was picked there: the item's page again is a new one
    local same = e and e.query == query and e.cmp == cmp and not (e.recipe and not e.page)
    if e and (same or (typed and e.typed)) then
        e.query, e.typed = query, typed
        return
    end
    for i = #h, h.at + 1, -1 do h[i] = nil end
    if #h >= HISTORY_MAX then table.remove(h, 1) end
    h[#h + 1] = { query = query, typed = typed, cmp = cmp }
    h.at = #h
end

-- A search still waiting on the last keystroke would read whatever the box holds by then
function Browser:StopTyping()
    if self.typing then self.typing:Cancel() end
    self.typing = nil
end

-- show the item's name rather than item:123 or a raw link
local function SearchText(query)
    Browser:StopTyping()
    if query:match("^reagents:") then return searchBox:SetText(cmpSearch) end
    local itemID = CS.ItemIDFromText(query) or tonumber(query:match("^made:(%d+)$"))
    -- gear no recipe uses or makes isn't found by its name, so the box stays empty
    local unlisted = itemID and not CS:IsCountedItem(itemID) and not CS.madeBy[itemID] and CS:MayDisenchant(itemID)
    searchBox:SetText(unlisted and "" or itemID and CS:ItemName(itemID) or query)
end

-- The first opening draws every texture for the first time, and textures load in the background: the window stays
-- clear until they are in, a second at most, so it never shows half drawn
function Browser:RevealWhenLoaded()
    f:SetAlpha(0)
    self.revealer = self.revealer or CreateFrame("Frame", nil, f)
    local waited = 0
    local function Loaded(frame)
        for _, r in ipairs({ frame:GetRegions() }) do
            if r:IsObjectType("Texture") and r:IsVisible() and not r:IsObjectLoaded() then return false end
        end
        for _, child in ipairs({ frame:GetChildren() }) do
            if child:IsVisible() and not Loaded(child) then return false end
        end
        return true
    end
    -- a frame counts 0.1 s at most, so the frame that hitched while building the window doesn't end the wait
    self.revealer:SetScript("OnUpdate", function(watcher, elapsed)
        waited = waited + math.min(elapsed, 0.1)
        if waited > 1 or Loaded(f) then
            watcher:SetScript("OnUpdate", nil)
            f:SetAlpha(1)
        end
    end)
end

-- fromTyping: the search box already holds the text, so don't overwrite it mid-edit; spot: a saved page's picks
function Browser:Show(query, fromTyping, spot)
    if not f then
        Build()
        self:RevealWhenLoaded()
        -- the compendium's zone index starts with the window, in small slices, so it is ready when wanted
        f:HookScript("OnHide", function()
            CS.indexHurry = false
            Browser:SaveLastPage()
        end)
        -- every opening starts with the sections folded again, unless it reopens the window as it was left
        f:HookScript("OnShow", function() if not Browser.reopening then wipe(collapsed) end end)
        CS:ReagentIndex(Browser.IndexReady)
    end
    f:Show()
    -- remembered first: the page being left is saved with its own query
    local q = strtrim(query or "")
    Remember(q, fromTyping == true)
    currentQuery = q
    if not fromTyping then SearchText(currentQuery) end
    -- set before the one draw, as Back and Forward set theirs
    if spot then
        selectedRecipe, itemPage = spot.recipe and CS.recipes[spot.recipe] and spot.recipe or nil, spot.page
        if TabOf(q) == 2 then cmpItem = spot.cmp end
        restoring = true
    end
    Render(false)
    restoring = false
    UpdateNav()
end

-- What Back (step -1) or Forward (1) leads to, in words: the item, recipe list or search, and the recipe left open
function Browser:PageName(step)
    local h = History()
    local e = h[h.at + step]
    if not e then return nil end
    local q = e.query
    local made = tonumber(q:match("^made:(%d+)$"))
    local itemID = made or CS.ItemIDFromText(q)
    local zone = q:match("^reagents:(.*)$")
    if zone then
        -- Back and Forward stay in the tab, so a picked reagent's name says enough
        if e.cmp then return CS:ItemName(e.cmp) or "A reagent" end
        return zone == "" and "The reagent compendium" or zone == "here" and "Reagents from this zone" or ("Reagents from " .. zone)
    end
    local name = q == "" and "The start page"
        or made and ("Recipes that make " .. (CS:ItemName(made) or e.title or "an item"))
        or itemID and (CS:ItemName(itemID) or e.title or "An item")
        or ('Search for "' .. q .. '"')
    -- the open recipe, unless it is named like the item: "Fire Oil" made by "Fire Oil"
    local rec = not e.page and e.recipe and CS.recipes[e.recipe]
    local itemName = itemID and CS:ItemName(itemID)
    return rec and rec.n and rec.n ~= itemName and (name .. ", " .. rec.n) or name
end

-- step -1 goes back a page, 1 forward again, each as the reader left it
function Browser:Go(step)
    local h = History()
    local e = h[h.at + step]
    if not e then return end
    SaveSpot()
    h.at = h.at + step
    currentQuery, selectedRecipe, itemPage = e.query, e.recipe, e.page
    if TabOf(e.query) == 2 then cmpItem = e.cmp end
    SearchText(currentQuery)
    restoring = true
    Render(false)
    restoring = false
    if e.scroll then scrollBox:SetScrollPercentage(e.scroll) end
    UpdateNav()
end

-- A reagent picked in the compendium: a step of its own, so Back returns to the one before
function Browser:PickReagent(itemID)
    Remember(currentQuery, false, itemID)
    cmpItem, currentItem, itemPage, selectedRecipe = itemID, itemID, true, nil
    UpdateNav()
end

-- A tab returns to where it was left, adding no step; only Home goes to the start page
function Browser:SwitchTab(tab)
    if (compendium and 2 or 1) == tab then return end
    SaveSpot()
    local spot = tabSpots[tab]
    if not spot then return self:Show(tab == 2 and "reagents:" or "") end
    currentQuery, selectedRecipe, itemPage, cmpItem = spot.query, spot.recipe, spot.page, spot.cmpItem
    wipe(listedAll)
    for k, v in pairs(spot.listedAll) do listedAll[k] = v end
    SearchText(currentQuery)
    restoring = true
    Render(false)
    restoring = false
    -- tables shown in full need a second draw; the first one cleared them
    if next(spot.expanded) then
        for k, v in pairs(spot.expanded) do expanded[k] = v end
        ShowDetail(true)
    end
    scrollBox:SetScrollPercentage(spot.scroll)
    detail.scroll:SetVerticalScroll(spot.detail)
    UpdateNav()
end

-- The page the window closed on, kept over a reload or logout; Back and Forward stay with the session
function Browser:SaveLastPage()
    if not currentQuery then return end
    CS.data.lastPage = { query = currentQuery, recipe = selectedRecipe, page = itemPage,
        cmp = TabOf(currentQuery) == 2 and cmpItem or nil }
end

-- After a reload: the saved page, its recipe only while that recipe still exists
function Browser:RestoreLastPage(spot)
    self:Show(spot.query, false, spot)
end

-- /cs and the minimap button; with "Reopen where you left off" the window comes back as it was closed, redrawn in
-- place for what changed while it was hidden
function Browser:Toggle()
    local reopen = CS.data.settings.reopen
    if f and f:IsShown() then
        f:Hide()
    elseif f and currentQuery and reopen then
        self.reopening = true
        f:Show()
        self.reopening = false
        Render(true)
        UpdateNav()
    elseif reopen and not currentQuery and type(CS.data.lastPage) == "table" and type(CS.data.lastPage.query) == "string" then
        self:RestoreLastPage(CS.data.lastPage)
    else
        self:Show("")
    end
end

-- A name that arrived goes only where the window showed its id: list rows and the heading get it in place, and the
-- right pane draws again, as it holds names inside sentences. The list is never searched again for it.
local function Relabel(arrived)
    local reordered = RenameCompendium(arrived)
    if compendium then
        -- the picked reagent's page on the right holds names too
        if reordered then Render(true) elseif cmpItem then ShowDetail(true) end
        return
    end
    -- gear's page depends on its quality and level, which just arrived
    if currentItem and arrived[currentItem] and CS.IsGear(currentItem) then return Render(true) end
    scrollBox:ForEachFrame(function(row)
        local id = row.itemID
        local data = id and arrived[id] and row.GetElementData and row:GetElementData()
        local name = data and CS:ItemName(id, true)
        if name and data.left == "item " .. id then
            data.left = name
            row.Label:SetText(name)
        end
    end)
    if currentItem and arrived[currentItem] and title:GetText() == "item " .. currentItem then
        title:SetText(CS:ItemName(currentItem, true) or title:GetText())
    end
    ShowDetail(true)
end

-- Names of uncached items arrive in bursts and are placed together. An item the server has no data for answers
-- every time it is asked, and some answer yet stay nameless: each item counts once a session.
local redrawSoon, arrivedNames, placed = nil, {}, {}
function Browser:ItemDataArrived(_, itemID, success)
    if CS.IsSecret(itemID, success) or success == false or not CS.missingNames[itemID] or placed[itemID] then return end
    CS.missingNames[itemID] = nil
    placed[itemID], arrivedNames[itemID] = true, true
    if redrawSoon then return end
    redrawSoon = C_Timer.NewTimer(0.3, function()
        redrawSoon = nil
        local arrived = arrivedNames
        arrivedNames = {}
        if f and f:IsShown() then Relabel(arrived) end
    end)
end

-- The compare tooltips never refresh on their own: when data one waits for arrives, the hovered item is set again.
-- Twice a hover at most: setting it again asks the compare data anew, and its answer would set it again for good.
local REFRESHES = 2
function Browser:TOOLTIP_DATA_UPDATE(_, dataInstanceID)
    if not dataInstanceID or CS.IsSecret(dataInstanceID) then return end
    local owner = GameTooltip:GetOwner()
    if not (owner and owner.itemID and owner:GetScript("OnEnter") == ShowItemTooltip) then return end
    if owner.hoverAt ~= hoverAt or (owner.refreshes or 0) >= REFRESHES then return end
    for _, tip in ipairs({ ShoppingTooltip1, ShoppingTooltip2 }) do
        if tip and tip:IsShown() and tip:HasDataInstanceID(dataInstanceID) then
            owner.refreshes = (owner.refreshes or 0) + 1
            refreshing = true
            ShowItemTooltip(owner)
            refreshing = false
            return
        end
    end
end

-- Tracked recipes: redraw where the reader is; the compendium shows none
function Browser:ItemsChanged()
    if f and f:IsShown() and not compendium then Render(true) end
end

-- A profession window scan adds, drops or marks recipes; a hidden window redraws when it opens
function Browser:RecipesChanged()
    if f and f:IsShown() then Render(true) end
end

-- Creature names the game supplied late: the detail pane shows them
function Browser:NamesArrived()
    if f and f:IsShown() then ShowDetail(true) end
end

-- Drop and gathering counts show only in the detail pane, so the list stays as it is
function Browser:CountsChanged()
    -- the compendium's rows change only with its index, which a later look rebuilds
    CS:CompendiumStale()
    if f and f:IsShown() then ShowDetail(true) end
end

-- A new zone: the compendium may show the one we are in, or an item's page only what is here
function Browser:ZoneChanged()
    if not (f and f:IsShown()) then return end
    if currentQuery == "reagents:here" then
        Render(true)
    elseif CS.data.settings.zoneOnly then
        ShowDetail(true)
    end
end

-- Reagent counts changed ({ [itemID] = true }, nil for everything): the list when a recipe it holds uses one, since it
-- sorts craftable recipes first and the materials filter reads the bags; else the pane when its recipe does
function Browser:BagsChanged(_, changed)
    if not (f and f:IsShown()) then return end
    -- the compendium's list reads no bags; its picked reagent's page does
    if compendium then
        if itemPage and currentItem and (not changed or changed[currentItem]) then ShowDetail(true) end
        return
    end
    if not changed or currentQuery == "" then return Render(true) end
    local list, pane = false, false
    for itemID in pairs(changed) do
        if itemID == currentItem then pane = true end
        for _, id in ipairs(CS.usedIn[itemID] or {}) do
            if viewRecipes[id] then list = true end
            if id == selectedRecipe then pane = true end
        end
    end
    if list then
        Render(true)
    elseif pane then
        ShowDetail(true)
    end
end

-- A profession was hidden or shown in the settings
-- Gear came or went: an open dust, essence or shard page lists the enchanter's gear that gives it
function Browser:GearChanged()
    if f and f:IsShown() and itemPage and currentItem and CS.DISENCHANT_RULES[currentItem] then ShowDetail(true) end
end

function Browser:FilterChanged()
    CS:VisibilityChanged()
    Browser:CompendiumChanged()
    if f and f:IsShown() then Render(true) end
end

-- One line under a crafting reagent's own tooltip; everything else stays in the window. Tooltips redraw while
-- hovered, so each count is kept for a few seconds.
local tipCounts = {}
local function ReagentLine(tooltip, data)
    if not CS.data.settings.tooltip or tooltip ~= GameTooltip or not data or CS.IsSecret(data.id) then return end
    local id = data.id
    if not id or not CS.usedIn[id] then return end
    -- only for items in the bags and the bank, where Alt+Click opens them
    local ok, inBags = pcall(function()
        local owner = tooltip:GetOwner()
        return owner and (owner.GetBankTabID ~= nil or (owner.GetBagID and owner:GetBagID() ~= nil)) or false
    end)
    if not (ok and inBags) then return end
    local hit = tipCounts[id]
    if not hit or GetTime() - hit.at > 10 then
        local uses = CS:GetUses(id)
        hit = { n = uses and #uses or 0, at = GetTime() }
        tipCounts[id] = hit
    end
    if hit.n == 0 then return end
    tooltip:AddLine(("%sUsed in %d recipe%s|r %s(Alt+Click)|r"):format("|cff66bbff", hit.n, hit.n == 1 and "" or "s",
        GREY), 1, 1, 1)
end

-- the window's own drawing, which the method profiling can't see
Render, ShowDetail, DrawDetail = CS.Profile("Browser Render", Render), CS.Profile("Browser ShowDetail", ShowDetail),
    CS.Profile("Browser DrawDetail", DrawDetail)
BuildView = CS.Profile("Browser BuildView", BuildView)
Trim, SameRows = CS.Profile("Browser Trim", Trim), CS.Profile("Browser SameRows", SameRows)
InitRow, InitHeader, InitDivider = CS.Profile("Browser InitRow", InitRow), CS.Profile("Browser InitHeader", InitHeader),
    CS.Profile("Browser InitDivider", InitDivider)

function Browser:OnEnable()
    if TooltipDataProcessor and Enum.TooltipDataType then
        TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, CS.Profile("Browser ReagentLine", ReagentLine))
    end
    self:RegisterMessage("CRAFTSEEKER_ITEMS", "BagsChanged")
    self:RegisterMessage("CRAFTSEEKER_GEAR", "GearChanged")
    self:RegisterBucketMessage("CRAFTSEEKER_FILTER", 0.2, "FilterChanged")
    self:RegisterEvent("TRACKED_RECIPE_UPDATE", "ItemsChanged")
    self:RegisterEvent("ZONE_CHANGED_NEW_AREA", "ZoneChanged")
    -- loot and shared counts come in bursts; one redraw every few seconds at most
    self:RegisterBucketMessage("CRAFTSEEKER_COUNTS", 3, "CountsChanged")
    self:RegisterMessage("CRAFTSEEKER_NAMES", "NamesArrived")
    self:RegisterMessage("CRAFTSEEKER_RECIPES", "RecipesChanged")
    -- our requests answer with ITEM_DATA_LOAD_RESULT (Blizzard's ItemEventListener waits on it); other lookups with this
    self:RegisterEvent("GET_ITEM_INFO_RECEIVED", "ItemDataArrived")
    self:RegisterEvent("ITEM_DATA_LOAD_RESULT", "ItemDataArrived")
    self:RegisterEvent("TOOLTIP_DATA_UPDATE")
    -- a reload leaves the window open without hiding it, so its page is saved here too
    self:RegisterEvent("PLAYER_LOGOUT", "SaveLastPage")
    -- Alt+Click any item (bags, bank, loot...) to look it up; Shift+Click drops it into a focused search box
    -- the profession window's reagent slots answer Shift alone (Blizzard_ProfessionsRecipeSchematicForm, forever
    -- branch): Alt+Click looks a reagent up here too. Its output icon goes through HandleModifiedItemClick below.
    -- PostClick: each Init sets a new OnClick, which drops hooks on it
    local hookedSlots = {}
    local function HookSlots(form)
        for _, slots in pairs(form.reagentSlots or {}) do
            for _, slot in ipairs(slots) do
                local button = slot.Button
                if button and not hookedSlots[button] then
                    hookedSlots[button] = true
                    button:HookScript("PostClick", function()
                        if not (IsAltKeyDown() and not IsShiftKeyDown() and not IsControlKeyDown()) then return end
                        local schematic = slot.GetReagentSlotSchematic and slot:GetReagentSlotSchematic()
                        local reagent = schematic and schematic.reagents and schematic.reagents[1]
                        if reagent and reagent.itemID then
                            GameTooltip:Hide()
                            self:Show("item:" .. reagent.itemID)
                        end
                    end)
                end
            end
        end
    end
    local function HookProfessionWindow()
        local form = ProfessionsFrame and ProfessionsFrame.CraftingPage and ProfessionsFrame.CraftingPage.SchematicForm
        if not form or hookedSlots[form] then return end
        hookedSlots[form] = true
        hooksecurefunc(form, "Init", HookSlots)
    end
    if C_AddOns.IsAddOnLoaded("Blizzard_Professions") then HookProfessionWindow() end
    self:RegisterEvent("ADDON_LOADED", function(_, name)
        if name == "Blizzard_Professions" then HookProfessionWindow() end
    end)
    hooksecurefunc("HandleModifiedItemClick", function(link)
        if not link or CS.IsSecret(link) or not link:find("item:") then return end
        if IsAltKeyDown() and not IsShiftKeyDown() and not IsControlKeyDown() then
            -- the profession window's output icon opens on the recipe; elsewhere crafted gear opens on what it
            -- disenchants into. Cleared even if the page errors, or it would keep opening there
            local form = ProfessionsFrame and ProfessionsFrame.CraftingPage and ProfessionsFrame.CraftingPage.SchematicForm
            local output = form and form.OutputIcon
            self.altClicked = not (output and output:IsVisible() and output:IsMouseOver())
            local ok, err = pcall(self.Show, self, link)
            self.altClicked = false
            if not ok then geterrorhandler()(err) end
        elseif IsShiftKeyDown() and searchBox and searchBox:HasFocus() then
            searchBox:ClearFocus()
            self:Show(link)
        end
    end)
end
