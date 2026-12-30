-- Craftseeker: browser window (/cs, or Alt+Click an item), laid out like the profession window
local _, CS = ...
local Browser = CS:NewModule("Browser", "AceEvent-3.0", "AceBucket-3.0")

local HEADER_H, ROW_H, SPACER_H = 25, 26, 12 -- row pitch and section gap as Forever's profession window shows them
local DIVIDER_H = 30
local LIST_W = 274
local HEADER_TEXT_W = LIST_W - 68 -- a header's room for text: off go the scroll bar, its margins and its fold button
-- a header's text takes the first of these it fits in, as Blizzard's ShrinkUntilTruncateFontStringMixin does
local HEADER_FONTS = { "Game15Font_Shadow", "Game13FontShadow", "Game11Font_Shadow" }
local ROW_X, FLUSH_X = 21, 10 -- where a row's text starts: under a header, and in a list without any
local SLOT = 44 -- one size for output, reagents and recipe item, like the profession window
local REAGENT_STEP, REAGENT_COL = 54, 300
local DEFAULT_ICON = "Interface\\Icons\\INV_Misc_Bag_Hearthstone"
local GREY, GOLD, RED = "|cff9d9d9d", "|cffffd100", "|cffff4040"
local FACTION_NAME = { "Alliance", "Horde" }
local WORKBENCH, COMPENDIUM, BESTIARY = 1, 2, 3 -- the window's tabs

-- The window's state, which every Browser file changes: always read through state, never kept in a local
local state = {
    f = nil, searchBox = nil, title = nil, summary = nil, scrollBox = nil, listEmpty = nil,
    navBack = nil, navForward = nil,
    tree = nil,       -- the list's rows, the window's one data provider: a new one never reuses the frames shown
    draws = 0,        -- the list's redraws: a frame drawn in the latest one has its row's drawing
    detail = nil, -- right-hand panel widgets
    currentQuery = nil, currentItem = nil, selectedRecipe = nil,
    itemPage = nil,   -- the right pane shows currentItem's own page (where to get it) instead of a recipe
    renderKeep = nil, -- the list redraws in place rather than for a new lookup
    wasPage = nil,    -- the item page was up before this redraw
    restoring = nil,  -- Back or Forward redraws a page as it was left
    madeView = nil,   -- the list shows the recipes that make currentItem, not those that use it
    tab = WORKBENCH,  -- the tab the list belongs to
    cmpItem = nil,    -- the reagent picked in the compendium, shown on the right while the list stays
    cmpSearch = "",   -- the compendium's own search: reagent names it narrows its list to, lower case
    bstSearch = "",   -- the bestiary's: creature names
    creature = nil,   -- the creature picked there, shown on the right while the list stays
    seek = nil,       -- it was opened from elsewhere: the list opens its zone and scrolls to it once it can
    picking = nil,    -- search results with recipes in them: one the player picks stays on the right
}
-- What the Browser files use of each other's; each binds a name at load, so only one an earlier file set
local private = { state = state }
Browser.private = private

local collapsed = {} -- [section title] = true, kept until the window opens again
-- The start page's sections, the professions, the compendium's kinds and the bestiary's zones, but the player's own,
-- start folded each time the window opens
local START_SECTIONS = { Favorites = true, Tracked = true, ["Shopping list"] = true, ["Reagents in your bags"] = true,
    ["Reagents in your bank"] = true }
local function IsCollapsed(key)
    local c = collapsed[key]
    if c == nil then
        return key ~= nil and (START_SECTIONS[key] or key:find("^reagents:") or key:find("^mine:")
            or key:find("^other:") or key:find("^creatures:zone:")) ~= nil
    end
    return c
end
local expanded = {}  -- [table] = true: shown in full, until another recipe is picked
local listedAll = {} -- [section or category key] = true: its list rows shown in full, until a new lookup
local LIST_ROWS = 25 -- list rows a section or category shows before its "Show all" row
local tabSpots = {}  -- [tab] = as it was left, to return to exactly
local TABLE_ROWS = 10
local FILTERS = { { "mine", "My professions only" }, { "skillUp", "Has skill up" }, { "known", "Already known" },
    { "unknown", "Not known yet" }, { "learnable", "I can learn now" }, { "materials", "Have materials" },
    { "reputation", "Needs reputation" } }
local FILTERED = "No recipe matches the filters."
local SKILL_ORDER = { orange = 1, yellow = 2, green = 3, grey = 4, none = 5, learn = 6 }
local FAVORITES = "Favorites" -- the first section, like the profession window's

-- Tooltips open inside the window: over the hovered widget, from its edge nearer the window's middle, or under it
-- when the window has no room left above
local function PlaceTip(self, tip)
    if not state.f then return end
    tip = tip or GameTooltip
    tip:ClearAllPoints()
    local side = (self:GetCenter() or 0) < (state.f:GetCenter() or 0) and "LEFT" or "RIGHT"
    local height = tip:GetHeight() * tip:GetEffectiveScale() / self:GetEffectiveScale()
    if (self:GetTop() or 0) + height + 2 <= (state.f:GetTop() or 0) then
        tip:SetPoint("BOTTOM" .. side, self, "TOP" .. side, 0, 2)
    else
        tip:SetPoint("TOP" .. side, self, "BOTTOM" .. side, 0, -2)
    end
end

-- A row's page is read in spare frames once the mouse rests on the row, so a click has only to draw it: a page's
-- creatures were half of a first click's time
local REST = 0.1 -- seconds; the mouse crosses a row on its way in less
local stopPage
local function ReadPageSoon(row)
    if stopPage then stopPage() end
    stopPage = nil
    -- a click on a recipe opens the recipe, on any other row the item's page
    local recipeID, itemID, hover = row.recipeID, row.lookup, state.hoverAt
    if recipeID then
        if not state.itemPage and state.selectedRecipe == recipeID then return end
    elseif not itemID or state.itemPage and state.currentItem == itemID then
        return
    end
    C_Timer.After(REST, function()
        if state.hoverAt ~= hover or row.recipeID ~= recipeID or row.lookup ~= itemID or not row:IsMouseOver() then return end
        stopPage = CS:InFrames("Page ahead", function(pause)
            if recipeID then
                private.ReadRecipe(recipeID, not state.madeView and state.currentItem or nil, pause)
            else
                private.ReadPage(itemID, pause)
            end
        end)
    end)
end

state.hoverAt, state.refreshing = 0, false -- a fresh hover, apart from the compare refresh below setting it again
local function ShowItemTooltip(self)
    if self.npc then return private.CreatureTooltip(self) end
    if not state.refreshing then
        state.hoverAt = state.hoverAt + 1
        self.hoverAt, self.refreshes = state.hoverAt, 0
        ReadPageSoon(self)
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
        Browser:ShowItem(self.lookup)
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
            private.Render(true)
        end)
        if CS:CanTrack(recipeID) then
            root:CreateButton(CS:IsTracked(recipeID) and "Untrack recipe" or "Track recipe", function()
                CS:SetTracked(recipeID, not CS:IsTracked(recipeID))
                private.Render(true)
            end)
        end
        if made then
            root:CreateButton("Recipes that make it", function() Browser:Show("made:" .. made) end)
        end
    end)
end

local function IsSelected(row)
    if row.page then return state.itemPage == true end
    if row.npc then return row.npc == state.creature end
    if state.tab == COMPENDIUM and row.lookup and not row.recipeID then return state.itemPage == true and row.lookup == state.currentItem end
    return row.recipeID ~= nil and not state.itemPage and row.recipeID == state.selectedRecipe
end

local function OnRowClick(self, button)
    if self.action then return self.action(self) end
    if self.more then
        listedAll[self.more] = true
        return private.Render(true)
    elseif self.fewer then
        local key = self.fewer
        listedAll[key] = nil
        private.Render(true)
        -- the rows around the click are gone: the section's header comes to the top; rows without one start the list
        if key == "" then return state.scrollBox:ScrollToBegin(ScrollBoxConstants.NoScrollInterpolation) end
        return state.scrollBox:ScrollToElementDataByPredicate(function(node) return node:GetData().key == key end,
            ScrollBoxConstants.AlignBegin, 0, ScrollBoxConstants.NoScrollInterpolation)
    end
    if self.npc then
        Browser:PickCreature(self.npc)
        state.scrollBox:ForEachFrame(function(frame)
            if frame.Selected then frame.Selected:SetShown(IsSelected(frame)) end
        end)
        private.OpenDetail()
    elseif self.page and button ~= "RightButton" and not IsShiftKeyDown() then
        Browser:PickRecipe(nil)
        state.itemPage, state.selectedRecipe = true, nil
        state.scrollBox:ForEachFrame(function(frame)
            if frame.Selected then frame.Selected:SetShown(IsSelected(frame)) end
        end)
        private.OpenDetail()
    elseif self.recipeID and button == "RightButton" and not IsShiftKeyDown() then
        RecipeMenu(self)
    elseif self.recipeID and not IsShiftKeyDown() and button ~= "RightButton" then
        Browser:PickRecipe(self.recipeID)
        state.selectedRecipe, state.itemPage = self.recipeID, false
        state.scrollBox:ForEachFrame(function(frame)
            if frame.Selected then frame.Selected:SetShown(IsSelected(frame)) end
        end)
        private.OpenDetail()
    elseif state.tab == COMPENDIUM and self.lookup and button ~= "RightButton" and not IsShiftKeyDown() then
        -- the compendium stays on the left, like the profession window's list
        Browser:PickReagent(self.lookup)
        state.scrollBox:ForEachFrame(function(frame)
            if frame.Selected then frame.Selected:SetShown(IsSelected(frame)) end
        end)
        private.OpenDetail()
    else
        LinkOrLookup(self, button)
    end
end
-- named apart in /cs profiler, so a page drawn by a click tells from one a timer draws
local RowClick = CS.Profile("List click", OnRowClick)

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

-- A category inside a profession, drawn like the profession window's divider; a click folds it like a header. A title
-- one heads a group of sections and doesn't fold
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
            private.Fold(self, collapsed[self.key] == true)
        end)
        frame:SetScript("OnEnter", function(self) self.Label:SetTextColor(HIGHLIGHT_FONT_COLOR:GetRGB()) end)
        frame:SetScript("OnLeave", function(self) self.Label:SetTextColor(NORMAL_FONT_COLOR:GetRGB()) end)
    end
    frame.key = data.key
    frame.Label:SetFontObject(data.title and "GameFontNormalLarge" or "GameFontNormal_NoShadow")
    frame.Label:SetText(data.text)
    frame.Label:SetTextColor(NORMAL_FONT_COLOR:GetRGB())
    frame.Toggle:SetAtlas(collapsed[data.key] and "common-button-list-plus" or "common-button-list-minus", true)
    frame.Toggle:SetShown(not data.title)
    frame:EnableMouse(not data.title)
end

-- A recipe or creature row gets its text when a frame shows it, read afresh each time: most of a long list is never
-- scrolled to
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
    if data.unbuilt then
        if data.npc then private.FillCreatureRow(data) else FillRecipeRow(data) end
    end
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
        row:SetScript("OnClick", RowClick)
    end
    row.itemID, row.lookup, row.recipeID, row.spellID, row.page = data.itemID, data.lookup, data.recipeID, data.spellID,
        data.page == true
    row.more, row.fewer, row.action, row.npc = data.more, data.fewer, data.action, data.npc
    -- the zone row of the compendium and the bestiary is a dropdown showing the zone, the game's own selector look
    if data.zoneMenu and not row.ZoneButton then
        -- the zones, then how the compendium's list is grouped or the bestiary's sorted, each the game's own selector
        row.GroupButton = CreateFrame("DropdownButton", nil, row, "WowStyle1DropdownTemplate")
        row.GroupButton:SetPoint("RIGHT", -6, 0)
        row.GroupButton:SetupMenu(private.GroupMenuItems)
        row.ZoneButton = CreateFrame("DropdownButton", nil, row, "WowStyle1DropdownTemplate")
        row.ZoneButton:SetPoint("LEFT", 2, 0)
        row.ZoneButton:SetupMenu(private.ZoneMenuItems)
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
        row.GroupButton:SetShown(data.groupText ~= nil)
        if data.zoneMenu then
            row.ZoneButton:SetPoint("RIGHT", data.groupText and row.GroupButton or row, data.groupText and "LEFT" or "RIGHT",
                data.groupText and -4 or -6, 0)
            row.ZoneButton:OverrideText(data.zoneText)
            if data.groupText then
                -- wide enough for its longest choice whole; the zone button gives way, its tooltip naming a long zone
                row.GroupButton:SetWidth(data.groupWidth)
                row.GroupButton:OverrideText(data.groupText)
            end
        end
    end
    row.cheapest = data.cheapest or false
    row.Label:SetText(data.left or "")
    row.Right:SetText(data.right or "")
    row.Label:ClearPoint("LEFT")
    -- every row under a header keeps the skill-up arrow's column, so icons and names line up across sections
    row.Icon:ClearAllPoints()
    row.Icon:SetPoint("LEFT", ROW_X, 0)
    if data.skillUp then row.SkillUp:SetAtlas(data.skillUp) end
    row.SkillUp:SetShown(data.skillUp ~= nil)
    if data.icon then
        row.Icon:SetTexture(data.icon)
        row.Icon:Show()
        row.Label:SetPoint("LEFT", row.Icon, "RIGHT", 6, 0)
    else
        row.Icon:Hide()
        row.Label:SetPoint("LEFT", data.flush and FLUSH_X or ROW_X, 0)
    end
    row.Selected:SetShown(IsSelected(row))
    row.Highlight:SetShown(data.recipeID ~= nil or data.lookup ~= nil or data.page ~= nil or data.more ~= nil
        or data.fewer ~= nil or data.action ~= nil or data.npc ~= nil)
end

-- One line: a name on two spilled out of its header. The font goes on the button, which sets its text's again on hover
local function FitHeader(button, text)
    local label = button:GetTitleRegion()
    for i, font in ipairs(HEADER_FONTS) do
        if button.fontAt ~= i then
            button:SetNormalFontObject(font)
            button:SetHighlightFontObject(font)
            button.fontAt = i
        end
        label:SetText(text)
        if label:GetUnboundedStringWidth() <= HEADER_TEXT_W then break end
    end
end

local function InitHeader(button, data)
    if not button.rsInit then
        button.rsInit = true
        button:GetTitleRegion():SetWordWrap(false)
        button:SetTitleColor(false, NORMAL_FONT_COLOR)
        button:SetTitleColor(true, HIGHLIGHT_FONT_COLOR)
        button:SetScript("OnClick", function(self)
            collapsed[self.key] = not IsCollapsed(self.key)
            private.Fold(self, collapsed[self.key])
        end)
        button:SetScript("OnEnter", function(self) self:CheckHighlightTitle(true) end)
        button:SetScript("OnLeave", function(self) self:CheckHighlightTitle(false) end)
    end
    button.key = data.key
    FitHeader(button, data.text)
    button:SetHeaderText(data.text)
    button:GetCollapseButton():UpdateCollapsedState(IsCollapsed(data.key))
end


-- the window's own drawing, which the method profiling can't see
InitRow, InitHeader, InitDivider = CS.Profile("Browser InitRow", InitRow), CS.Profile("Browser InitHeader", InitHeader),
    CS.Profile("Browser InitDivider", InitDivider)

-- for the later Browser files
private.HEADER_H, private.SPACER_H, private.ROW_H, private.DIVIDER_H = HEADER_H, SPACER_H, ROW_H, DIVIDER_H
private.LIST_W, private.SLOT, private.REAGENT_COL, private.REAGENT_STEP = LIST_W, SLOT, REAGENT_COL, REAGENT_STEP
private.DEFAULT_ICON, private.GOLD, private.GREY, private.RED = DEFAULT_ICON, GOLD, GREY, RED
private.FACTION_NAME, private.collapsed, private.IsCollapsed = FACTION_NAME, collapsed, IsCollapsed
private.expanded, private.listedAll, private.LIST_ROWS, private.tabSpots = expanded, listedAll, LIST_ROWS, tabSpots
private.WORKBENCH, private.COMPENDIUM, private.BESTIARY = WORKBENCH, COMPENDIUM, BESTIARY
private.TABLE_ROWS, private.FILTERS, private.FILTERED, private.SKILL_ORDER = TABLE_ROWS, FILTERS, FILTERED, SKILL_ORDER
private.FAVORITES, private.PlaceTip, private.ShowItemTooltip = FAVORITES, PlaceTip, ShowItemTooltip
private.LinkOrLookup, private.QualityColor, private.GoldLine = LinkOrLookup, QualityColor, GoldLine
private.InitDivider, private.InitRow, private.InitHeader = InitDivider, InitRow, InitHeader
