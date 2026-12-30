-- Craftseeker browser: the window, its views and history, and what redraws it
local _, CS = ...
local Browser = CS:GetModule("Browser")
local private = Browser.private
local state = private.state
local HEADER_H, SPACER_H, ROW_H, DIVIDER_H = private.HEADER_H, private.SPACER_H, private.ROW_H, private.DIVIDER_H
local LIST_W, DEFAULT_ICON, GREY, GOLD = private.LIST_W, private.DEFAULT_ICON, private.GREY, private.GOLD
local collapsed, IsCollapsed, expanded = private.collapsed, private.IsCollapsed, private.expanded
local listedAll, LIST_ROWS, tabSpots, FILTERS = private.listedAll, private.LIST_ROWS, private.tabSpots, private.FILTERS
local FILTERED, SKILL_ORDER, FAVORITES = private.FILTERED, private.SKILL_ORDER, private.FAVORITES
local PlaceTip, ShowItemTooltip, QualityColor = private.PlaceTip, private.ShowItemTooltip, private.QualityColor
local InitDivider, InitRow, InitHeader, Text = private.InitDivider, private.InitRow, private.InitHeader, private.Text
local CanCultivate, BuildDetail = private.CanCultivate, private.BuildDetail
local WORKBENCH, COMPENDIUM, BESTIARY = private.WORKBENCH, private.COMPENDIUM, private.BESTIARY

-- The compendium narrows its own list by reagent name
local function NarrowCompendium(text)
    state.cmpSearch = strtrim(text):lower()
    Browser:CompendiumChanged()
    -- the page beside the list reads no search, so the list alone
    private.Render(true, true)
end

-- Each tab's button and its tooltip, what its search box looks for, and its own first page with that page's name.
-- search: the state's field of a search that narrows the tab's own list, by Narrow; the Workbench looks items and
-- recipes up instead
local TABS = {
    [WORKBENCH] = { name = "Workbench", finds = "Item or recipe", first = "", firstName = "The start page",
        tip = "Your favorite and tracked recipes, your reagents, and any item or recipe you look up" },
    [COMPENDIUM] = { name = "Compendium", finds = "Reagent", first = "reagents:", firstName = "The reagent compendium",
        tip = "Every reagent the professions use, by kind, profession or zone, and where each comes from",
        search = "cmpSearch", Narrow = NarrowCompendium },
    [BESTIARY] = { name = "Bestiary", finds = "Creature", first = "creatures:", firstName = "The bestiary",
        tip = "Every creature that gives reagents or recipes, by zone", search = "bstSearch", Narrow = private.NarrowBestiary },
}
local function TabOf(query)
    return query:match("^reagents:") and COMPENDIUM or query:match("^creatures:") and BESTIARY or WORKBENCH
end

-- Frame --------------------------------------------------------------------

local function Build()
    state.f = CreateFrame("Frame", "CraftseekerBrowser", UIParent, "PortraitFrameTemplate")
    state.f:SetSize(960, 620)
    state.f:SetPoint("CENTER")
    state.f:SetMovable(true)
    state.f:EnableMouse(true)
    state.f:RegisterForDrag("LeftButton")
    state.f:SetScript("OnDragStart", state.f.StartMoving)
    state.f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        CS.data.settings.windowAt = { self:GetLeft(), self:GetTop() }
    end)
    -- where the player last left it
    local at = CS.data.settings.windowAt
    if at then
        state.f:ClearAllPoints()
        state.f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", at[1], at[2])
    end
    state.f:SetFrameStrata("HIGH")
    state.f:SetToplevel(true) -- a click brings the whole window over others of its strata, whose parts showed between ours
    state.f:SetClampedToScreen(true)
    state.f:SetTitle("Craftseeker")
    state.f:SetPortraitToAsset(DEFAULT_ICON)
    state.f:Hide()
    tinsert(UISpecialFrames, "CraftseekerBrowser")
    -- the template's X calls HideUIPanel, which refuses addons in combat (UIParentPanelManager, forever branch)
    state.f.CloseButton:SetScript("OnClick", function() state.f:Hide() end)

    state.title = Text(state.f, "GameFontHighlightLarge2")
    state.title:SetPoint("TOPLEFT", 66, -30)
    state.title:SetPoint("RIGHT", -96, 0)
    state.title:SetWordWrap(false)
    state.summary = Text(state.f, "GameFontHighlight")
    state.summary:SetPoint("TOPLEFT", state.title, "BOTTOMLEFT", 0, -3)
    state.summary:SetPoint("RIGHT", -156, 0)
    state.summary:SetTextColor(0.7, 0.7, 0.7)

    -- Back and Forward, drawn like the game's own page buttons
    local function NavButton(kind, label, step)
        local b = CreateFrame("Button", nil, state.f)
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
    state.navForward = NavButton("Next", "Forward", 1)
    state.navForward:SetPoint("TOPRIGHT", -14, -32)
    state.navBack = NavButton("Prev", "Back", -1)
    state.navBack:SetPoint("RIGHT", state.navForward, "LEFT", -4, 0)
    Browser.navBack, Browser.navForward = state.navBack, state.navForward
    local home = CreateFrame("Button", nil, state.f, "UIPanelButtonTemplate")
    home:SetSize(56, 22)
    home:SetText("Home")
    home:SetPoint("RIGHT", state.navBack, "LEFT", -4, 0)
    home:SetScript("OnClick", function() Browser:GoHome() end)
    home:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_NONE")
        GameTooltip_AddHighlightLine(GameTooltip, TABS[state.tab].firstName)
        GameTooltip:Show()
        PlaceTip(self)
    end)
    home:SetScript("OnLeave", GameTooltip_Hide)
    Browser.home = home

    -- tabs under the window, as the game's panels have: each returns to where it was left
    for i, t in ipairs(TABS) do
        local tab = CreateFrame("Button", nil, state.f, "PanelTabButtonTemplate")
        tab:SetID(i)
        tab:SetText(t.name)
        tab:SetScript("OnClick", function() Browser:SwitchTab(i) end)
        tab:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip_AddHighlightLine(GameTooltip, t.name)
            GameTooltip_AddNormalLine(GameTooltip, t.tip)
            GameTooltip:Show()
        end)
        tab:SetScript("OnLeave", GameTooltip_Hide)
    end
    state.f.Tabs[1]:SetPoint("TOPLEFT", state.f, "BOTTOMLEFT", 11, 2)
    PanelTemplates_SetNumTabs(state.f, #TABS)
    PanelTemplates_SetTab(state.f, WORKBENCH)
    Browser.tabs = state.f.Tabs

    local list = CreateFrame("Frame", nil, state.f)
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
    -- Sources and Slots work like the profession window's: everything ticked, untick to hide. A title entry heads a
    -- group; a long list scrolls. Filters gives the table the choice is kept in, the Workbench's when left out
    local function Submenu(root, title, key, entries, Filters)
        Filters = Filters or function() return CS.data.settings.filters end
        local sub = root:CreateButton(title)
        if #entries > 24 then sub:SetScrollMode(480) end
        sub:CreateButton("Check all", function()
            Filters()[key] = nil
            private.Render(true)
            return MenuResponse.Refresh
        end)
        sub:CreateButton("Uncheck all", function()
            local hidden = {}
            for _, e in ipairs(entries) do if e[1] then hidden[e[1]] = true end end
            Filters()[key] = hidden
            private.Render(true)
            return MenuResponse.Refresh
        end)
        for _, e in ipairs(entries) do
            if e.title then
                sub:CreateTitle(e.title)
            else
                sub:CreateCheckbox(e[2], function()
                    local hidden = Filters()[key]
                    return not (hidden and hidden[e[1]])
                end, function()
                    local hidden = Filters()[key] or {}
                    hidden[e[1]] = not hidden[e[1]] or nil
                    Filters()[key] = next(hidden) and hidden or nil
                    private.Render(true)
                end)
            end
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
        if state.tab == BESTIARY then return private.BestiaryFilterMenu(root, Submenu) end
        if state.tab == COMPENDIUM then
            -- one that can't hold yet is greyed, its tooltip saying why, as the game's own menus do
            local function Toggle(key, text, why)
                local box = root:CreateCheckbox(text, function() return CompendiumFilter()[key] == true end, function()
                    CompendiumFilter()[key] = not CompendiumFilter()[key] or nil
                    Browser:CompendiumChanged()
                    private.Render(true)
                end)
                if why and not CompendiumFilter()[key] then
                    box:SetEnabled(false)
                    box:SetTooltip(function(tip) GameTooltip_AddNormalLine(tip, why) end)
                end
            end
            Toggle("mine", "I can use it")
            Toggle("gather", "I can gather or make it")
            Toggle("have", "I have some")
            Toggle("tracked", "For tracked recipes", #CS:TrackedRecipes() == 0 and "Track a recipe first")
            root:CreateDivider()
            local sub = root:CreateButton("Ways to get it")
            sub:CreateButton("Check all", function()
                CompendiumFilter().how = nil
                Browser:CompendiumChanged()
                private.Render(true)
                return MenuResponse.Refresh
            end)
            sub:CreateButton("Uncheck all", function()
                local hidden = {}
                for _, w in ipairs(CS.COMPENDIUM_WAYS) do hidden[w] = true end
                CompendiumFilter().how = hidden
                Browser:CompendiumChanged()
                private.Render(true)
                return MenuResponse.Refresh
            end)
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
                        private.Render(true)
                    end)
                end
            end
            return
        end
        for _, entry in ipairs(FILTERS) do
            local key = entry[1]
            root:CreateCheckbox(entry[2], function() return CS.data.settings.filters[key] == true end, function()
                local filters = CS.data.settings.filters
                filters[key] = not filters[key] or nil
                -- no recipe is both: ticking one unticks the other
                if key == "known" then filters.unknown = nil elseif key == "unknown" then filters.known = nil end
                private.Render(true)
            end)
        end
        root:CreateDivider()
        Submenu(root, "Sources", "sources", CS.SOURCE_FILTERS)
        Submenu(root, "Slots", "slots", slots)
        Submenu(root, "Requires", "requires", CS:RequireFilters())
        Submenu(root, "Bought with", "bought", CS:BoughtWithFilters())
        Submenu(root, "Quality", "quality", CS.QUALITY_FILTERS)
    end)
    filterButton:SetDefaultCallback(function()
        if state.tab == COMPENDIUM then
            CS.data.settings.cmpFilters = nil
            Browser:CompendiumChanged()
        elseif state.tab == BESTIARY then
            CS.data.settings.bstFilters = nil
        else
            wipe(CS.data.settings.filters)
        end
        private.Render(true)
    end)
    filterButton:SetIsDefaultCallback(function()
        if state.tab == COMPENDIUM then
            local c = CS.data.settings.cmpFilters
            return not (c and (c.mine or c.gather or c.have or c.tracked or c.how))
        elseif state.tab == BESTIARY then
            return not private.AnyBestiaryFilter()
        end
        return not CS:AnyFilter()
    end)
    Browser.filterButton = filterButton

    -- folds every section of the list, or opens them all, drawn as the game's own expand bars are
    local foldAll = CreateFrame("Button", nil, list)
    foldAll:SetSize(22, 22)
    foldAll:SetPoint("RIGHT", filterButton, "LEFT", -3, 0)
    foldAll:SetHighlightAtlas("common-button-collapseExpand-hover")
    local function FoldAllTip(self)
        GameTooltip:SetOwner(self, "ANCHOR_NONE")
        GameTooltip_AddHighlightLine(GameTooltip, self.folds and "Collapse all" or "Expand all")
        GameTooltip:Show()
        PlaceTip(self)
    end
    foldAll:SetScript("OnClick", function(self)
        private.FoldAll(self.folds)
        if self:IsMouseOver() then FoldAllTip(self) end
    end)
    foldAll:SetScript("OnEnter", FoldAllTip)
    foldAll:SetScript("OnLeave", GameTooltip_Hide)
    Browser.foldAll = foldAll

    state.searchBox = CreateFrame("EditBox", nil, list, "SearchBoxTemplate")
    state.searchBox:SetHeight(20)
    state.searchBox:SetPoint("TOPLEFT", 13, -8)
    state.searchBox:SetPoint("RIGHT", foldAll, "LEFT", -3, 0)
    state.searchBox.Instructions:SetText("Item or recipe")
    state.searchBox:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
        local Narrow = TABS[state.tab].Narrow
        if Narrow then return Narrow(self:GetText()) end
        Browser:Show(self:GetText())
    end)
    -- live search; a short delay keeps each keystroke from rebuilding the list. Text we set is never a search, and
    -- nothing promises its event comes before SetText returns, so only userInput tells them apart
    state.searchBox:HookScript("OnTextChanged", function(self, userInput)
        if not userInput then return end
        Browser:StopTyping()
        Browser.typing = C_Timer.NewTimer(0.3, function()
            Browser.typing = nil
            local text, Narrow = strtrim(self:GetText()), TABS[state.tab].Narrow
            if Narrow then return Narrow(text) end
            if text == "" then Browser:Show(text, true) elseif #text >= 2 then Browser:SearchTyped(text) end
        end)
    end)
    -- the clear button, once its own click emptied the box: back to the start page, or to the tab's whole list
    state.searchBox.clearButton:HookScript("OnClick", function()
        Browser:StopTyping()
        local tab = TABS[TabOf(state.currentQuery or "")]
        if tab.search then
            if state[tab.search] ~= "" then tab.Narrow("") end
        elseif state.currentQuery ~= "" then
            Browser:Show("", true)
        end
    end)
    Browser.searchBox = state.searchBox

    state.scrollBox = CreateFrame("Frame", nil, list, "WowScrollBoxList")
    state.scrollBox:SetPoint("TOPLEFT", 8, -35)
    state.scrollBox:SetPoint("BOTTOMRIGHT", -20, 5)
    local scrollBar = CreateFrame("EventFrame", nil, list, "MinimalScrollBar")
    scrollBar:SetPoint("TOPLEFT", state.scrollBox, "TOPRIGHT", 2, 0)
    scrollBar:SetPoint("BOTTOMLEFT", state.scrollBox, "BOTTOMRIGHT", 2, 0)
    -- a tree, so a fold hides a section's rows in place (Blizzard's add-on list folds the same way); no indent
    local view = CreateScrollBoxListTreeListView(0)
    local function Init(fn)
        return function(frame, node)
            frame.drawnAt = state.draws
            fn(frame, node:GetData())
        end
    end
    local header, divider, row = Init(InitHeader), Init(InitDivider), Init(InitRow)
    view:SetElementFactory(function(factory, node)
        local data = node:GetData()
        if data.header then
            factory("ListHeaderVisualTemplate", header)
        elseif data.spacer then
            factory("Frame")
        elseif data.divider then
            -- its own frame type, so the pool never hands a divider to a spacer or a recipe row
            factory("CheckButton", divider)
        else
            factory("Button", row)
        end
    end)
    -- Blizzard asks every row for its template's info on each redraw (its own note plans an end to it), and a plain
    -- frame type's answer is nil, never kept: a secure attribute per row, 3 ms for a search of 1,000 rows. Heights
    -- come from the calculator below, so the info of each kind once is all it needs (ScrollBoxListView.lua)
    view.RebuildTemplateInfoCache = function(self)
        self.templateInfoCache:FlushTemplateInfos()
        for _, template in ipairs({ "ListHeaderVisualTemplate", "Frame", "CheckButton", "Button" }) do
            self:GetTemplateInfo(template)
        end
    end
    view:SetElementExtentCalculator(function(_, node)
        local data = node:GetData()
        if data.header then return HEADER_H end
        return data.spacer and (tonumber(data.spacer) or SPACER_H) or data.divider and DIVIDER_H or ROW_H
    end)
    ScrollUtil.InitScrollBoxListWithScrollBar(state.scrollBox, scrollBar, view)
    state.tree = CreateTreeDataProvider()
    state.scrollBox:SetDataProvider(state.tree)
    -- Blizzard's own steps of a redraw, named in /cs profiler: which one holds a fold's 13-17 ms decides its fix
    for method, label in pairs({ RebuildTemplateInfoCache = "List templates", RecalculateExtent = "List heights",
        ValidateDataRange = "List frames", Layout = "List layout" }) do
        view[method] = CS.Profile(label, view[method])
    end

    state.listEmpty = list:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    state.listEmpty:SetPoint("TOP", 0, -60)
    state.listEmpty:SetWidth(LIST_W - 40)

    local panel = CreateFrame("Frame", nil, state.f)
    panel:SetPoint("TOPLEFT", list, "TOPRIGHT", 2, 0)
    panel:SetPoint("BOTTOMRIGHT", -5, 5)
    BuildDetail(panel)
end

local function SetHeading(icon, text, sub, itemID)
    state.f:SetPortraitToAsset(icon or DEFAULT_ICON)
    state.title:SetText(text)
    local color = QualityColor(itemID)
    if color then state.title:SetTextColor(color.r, color.g, color.b) else state.title:SetTextColor(NORMAL_FONT_COLOR:GetRGB()) end
    state.summary:SetText(sub or "")
    state.headingItem = itemID
end
private.SetHeading = SetHeading

-- The name a link carries: a page opened by one, or saved with one, has it before the client does
local function LinkName(query)
    return query:match("|h%[(.+)%]|h")
end

-- An item page's heading. An unanswered request is sent again, as for any item the window shows
local function ItemHeading(itemID, sub)
    if not C_Item.GetItemNameByID(itemID) and not CS:LoadItem(itemID) then C_Item.RequestLoadItemDataByID(itemID) end
    SetHeading(C_Item.GetItemIconByID(itemID), CS:ItemName(itemID) or LinkName(state.currentQuery) or ("item " .. itemID), sub, itemID)
end

-- Its name and color once they arrive
local function RenameHeading()
    local id = state.headingItem
    local name = id and CS:ItemName(id, true)
    if not name then return end
    state.title:SetText(name)
    local color = QualityColor(id)
    if color then state.title:SetTextColor(color.r, color.g, color.b) end
end

-- Views return the list elements, or nil plus a message for the empty list
local homeKeep -- the start page lists the selected recipe, so it stays on the right

-- In a folded section too: every section starts folded after a reload, when the page left open comes back
local function KeepIfListed(ids)
    if homeKeep or not state.selectedRecipe then return end
    for _, id in ipairs(ids) do
        if id == state.selectedRecipe then homeKeep = true return end
    end
end

-- A start-page section of recipes, by name, that pass the filters
local function RecipeSection(list, title, ids)
    local kept, passes = {}, CS:FilterTest()
    for _, id in ipairs(ids) do
        if CS:Shown(id) and passes(id) then kept[#kept + 1] = id end
    end
    if #kept == 0 then return end
    table.sort(kept, function(a, b) return (CS.recipes[a].n or "") < (CS.recipes[b].n or "") end)
    list[#list + 1] = { header = true, key = title, text = title .. "  " .. GREY .. #kept .. "|r" }
    KeepIfListed(kept)
    if IsCollapsed(title) then return end
    for _, id in ipairs(kept) do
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

-- Each list's recipes that pass, kept while the filters and what they read stay (CS:FilterStamp): every bag change
-- redraws the start page, and filtering all professions again took 4 ms. Callers only read what they get
local passing = setmetatable({}, { __mode = "k" })
local function Passing(ids, stamp)
    local hit = stamp and passing[ids]
    if hit and hit.stamp == stamp then return hit.kept end
    CS.filterUnsure = nil
    local kept, passes = {}, CS:FilterTest()
    for _, id in ipairs(ids) do
        if passes(id) then kept[#kept + 1] = id end
    end
    passing[ids] = stamp and not CS.filterUnsure and { stamp = stamp, kept = kept } or nil
    return kept
end

-- A title over a group of sections from row at on, with a gap above. An open section's closing gap
-- serves, kept out of the section, so folding it in place doesn't take the title's gap along
function private.Title(list, at, text)
    table.insert(list, at, { divider = true, title = true, key = "title:" .. text, text = text })
    if at == 1 then return end
    if list[at - 1].spacer then
        list[at - 1].top = true
    else
        table.insert(list, at, { spacer = true, top = true })
    end
end

local MyProfessionSections
do
    -- The lists kept until what is listed, the shared proofs or the professions change (a skill scan replaces the ranks
    -- table): every bag change redraws the start page, and only the Filter menu is read again
    local mineCache
    local function MyRecipes()
        local ranks, vis, shared = CS.data.skills[CS.CharKey()], CS.visVersion or 0, CS:ShownVersion()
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

    -- The professions you don't have, class spells left out: kept apart, so a skill-up leaves them be, rebuilt only when the
    -- set of professions changes; nothing you know is in them, and each is sorted when first unfolded
    local othersCache
    local function OtherRecipes(names)
        local vis, shared, have = CS.visVersion or 0, CS:ShownVersion(), table.concat(names, ",")
        local c = othersCache
        if c and c.vis == vis and c.shared == shared and c.have == have then return c.byProf, c.names end
        local skills, books, byProf, others = CS.data.skills[CS.CharKey()] or {}, CS:ClassBooks(), {}, {}
        for id, rec in pairs(CS.recipes) do
            local p = rec.p
            if p and not skills[p] and not books[p] and CS:Shown(id) then
                if not byProf[p] then byProf[p], others[#others + 1] = {}, p end
                local t = byProf[p]
                t[#t + 1] = id
            end
        end
        table.sort(others)
        othersCache = { vis = vis, shared = shared, have = have, byProf = byProf, names = others }
        return byProf, others
    end

    -- yours with Known and To learn, then under a title of their own the professions this character doesn't have, by
    -- name, unless the settings leave them out or a filter only yours can pass is on
    function MyProfessionSections(list)
        local byProf, names = MyRecipes()
        local filtered, f = CS:AnyFilter(), CS.data.settings.filters
        local stamp = filtered and CS:FilterStamp()
        local mineAt = #list + 1
        for _, p in ipairs(names) do
            local known, learn = byProf[p].known, byProf[p].learn
            if filtered then known, learn = Passing(known, stamp), Passing(learn, stamp) end
            KeepIfListed(known)
            KeepIfListed(learn)
            local key = "mine:" .. p
            if #known + #learn > 0 then
                list[#list + 1] = { header = true, key = key, text = ("Your %s  %s%d|r"):format(p, GREY, #known + #learn) }
                if not IsCollapsed(key) then
                    for _, part in ipairs({ { "Known", known }, { "To learn", learn } }) do
                        if #part[2] > 0 then
                            local sub = key .. ":" .. part[1]
                            list[#list + 1] = { divider = true, key = sub, text = part[1] .. "  " .. GREY .. #part[2] .. "|r" }
                            for _, id in ipairs(collapsed[sub] and {} or part[2]) do
                                list[#list + 1] = { unbuilt = true, recipeID = id }
                            end
                        end
                    end
                    list[#list + 1] = { spacer = true }
                end
            end
        end
        if #names > 0 and #list < mineAt then list[#list + 1] = { left = GREY .. FILTERED .. "|r" } end
        local othersAt = #list + 1
        local lists, others = {}, {}
        if CS.data.settings.others then lists, others = OtherRecipes(names) end
        -- none of these can pass a filter only your own professions can
        local none = f.mine or f.skillUp or f.known or f.learnable
        for _, p in ipairs(none and {} or others) do
            local t = lists[p]
            local ids, key = filtered and Passing(t, stamp) or t, "other:" .. p
            KeepIfListed(ids)
            if #ids > 0 then
                list[#list + 1] = { header = true, key = key, text = ("%s  %s%d|r"):format(p, GREY, #ids) }
                if not IsCollapsed(key) then
                    if not t.sorted then
                        SkillFirst(t)
                        t.sorted = true
                        -- sorted in place: the kept order is stale
                        if filtered then ids = Passing(t) end
                    end
                    for _, id in ipairs(ids) do
                        list[#list + 1] = { unbuilt = true, recipeID = id }
                    end
                    list[#list + 1] = { spacer = true }
                end
            end
        end
        if #others > 0 then
            if #list < othersAt then list[#list + 1] = { left = GREY .. FILTERED .. "|r" } end
            private.Title(list, othersAt, "Other professions")
        end
        if othersAt > mineAt then private.Title(list, mineAt, "Your professions") end
    end
end

-- A start-page section of reagents, by name; with filters on, each counts only the recipes that pass them
local function ReagentSection(list, title, ids)
    local rows, filtered = {}, CS:AnyFilter()
    local stamp = filtered and CS:FilterStamp()
    for _, itemID in ipairs(ids) do
        local uses = CS:GetUses(itemID)
        if uses and filtered then
            local kept = Passing(uses, stamp)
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
    local reagentsAt = #list + 1
    ReagentSection(list, "Reagents in your bags", bags)
    ReagentSection(list, "Reagents in your bank", bank)
    -- the titles stay under filters, saying when nothing under them matches
    local carried = #list >= reagentsAt
    for _, ids in ipairs(carried and {} or { bags, bank }) do
        for _, itemID in ipairs(ids) do
            if CS:GetUses(itemID) then carried = true break end
        end
    end
    if carried then
        if #list < reagentsAt then list[#list + 1] = { left = GREY .. "No reagent matches the filters.|r" } end
        private.Title(list, reagentsAt, "Your reagents")
    end
    MyProfessionSections(list)
    if #list == 0 then
        return list, CS:AnyFilter() and FILTERED or "Your favorites, tracked recipes and the reagents you carry show up here."
    end
    return list
end

-- The zones the compendium or the bestiary can show: everywhere, where you are, then each it has something for
function Browser.IndexReady()
    Browser:CompendiumChanged()
    if state.f and state.f:IsShown() and state.currentQuery:match("^reagents:") then private.Render(true) end
    -- the bestiary's list next, so its tab opens at once
    CS:CreatureIndex(private.BestiaryReady)
end

local zonesAwaited = false -- the zone menu was last filled before the first index was ready
function private.ZoneMenuItems(button, root)
    -- a redraw of the list refreshes an open menu, whose scroll list would keep its old rows with the new ones piled on
    -- top: the game empties it only on closing (Menu.lua PerformLayout, forever branch)
    if button.menu then button.menu.ScrollBox:RemoveDataProvider() end
    local all, index, done = TABS[state.tab].first, nil, nil
    if state.tab == BESTIARY then
        index, done = CS:CreatureIndex(private.BestiaryReady)
    else
        index, done = CS:ReagentIndex(Browser.IndexReady)
    end
    zonesAwaited = index == nil
    root:SetScrollMode(400)
    root:CreateButton("All zones", function() Browser:Show(all) end)
    local here = CS.ZoneHereShown()
    if here and here ~= "" then
        root:CreateButton(("This zone: %s"):format(here), function() Browser:Show(all .. "here") end)
    end
    root:CreateDivider()
    if not index then root:CreateTitle(("Finding zones... %d%%"):format(done * 100)) end
    for _, zone in ipairs(index and index.zones or {}) do
        root:CreateButton(zone, function() Browser:Show(all .. zone) end)
    end
end

-- An open zone menu follows the first index as it is built, then lists the zones once it is done. A later index leaves
-- it be, as a refresh would scroll it back to the top
CS.OnIndexProgress = function()
    if not (zonesAwaited and state.f and state.f:IsShown()) then return end
    state.scrollBox:ForEachFrame(function(row)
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
CS.COMPENDIUM_WAYS = { "Herbalism", "Mining", "Skinning", "Cultivation", "Fishing", "Drops", "Vendors", "Quest rewards",
    "Chests", "Containers", "Crafting", "Disenchanting", "Class abilities" }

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

-- Every way the menu offers unticked: nothing is listed, not even reagents with no way known
local function AllWaysHidden(hidden)
    for _, w in ipairs(CS.COMPENDIUM_WAYS) do
        if not hidden[w] and (w ~= "Cultivation" or CanCultivate()) then return false end
    end
    return true
end

local function AnyCompendiumFilter()
    local c = CompendiumFilters()
    return (c.mine or c.gather or c.have or c.tracked or next(HiddenWays(c)) or state.cmpSearch ~= "") and true or false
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

local CMP_BATCH = 16 -- reagents between clock reads

local function BuildRows(zone, index, ranks, pause)
    local cf = CompendiumFilters()
    local hidden, gather = HiddenWays(cf), cf.gather and MyGathering()
    if AllWaysHidden(hidden) then return {} end
    local mine, wanted = CS.data.items[CS.CharKey()], nil
    if cf.tracked then
        wanted = {}
        for _, id in ipairs(CS:TrackedRecipes()) do
            for _, r in ipairs(CS.recipes[id] and CS.recipes[id].r or {}) do wanted[r[1]] = true end
        end
    end
    local skills, sections = ranks or {}, {}
    local source = zone and index.byZone[zone]
    if not zone then
        source = {}
        for itemID in pairs(CS.usedIn) do source[itemID] = true end
    end
    local search, n = state.cmpSearch, 0
    local class = select(2, UnitClass("player"))
    for itemID, how in pairs(source or {}) do
        local uses = CS:GetUses(itemID)
        if uses and search ~= "" and not (CS:ItemName(itemID, true) or ""):lower():find(search, 1, true) then
            uses = nil
        end
        if uses and (cf.have and (mine and (mine.bags[itemID] or 0) + (mine.bank[itemID] or 0) or 0) == 0
            or wanted and not wanted[itemID]) then
            uses = nil
        end
        if uses and cf.mine then
            local kept = {}
            -- the character's own class spells use reagents too (Rune of Portals)
            for _, id in ipairs(uses) do
                local p = CS.recipes[id].p
                if skills[p] or p and p:upper() == class then kept[#kept + 1] = id end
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
        n = n + 1
        if n % CMP_BATCH == 0 then pause() end
    end
    return sections
end

-- The rows are built a share of a frame at a time: all at once took 58 ms of one frame. The rows shown before stay
-- until the new ones are done, and a change meanwhile starts the build again
local cmpBuild, cmpTicking = nil, false
local pageLater = false -- the first opening's page beside the list is drawn next frame, before more rows

-- One share of the build, at most once a frame; true once the rows are kept
local function RunRows(b)
    if b.at == GetTime() then return false end
    local untilMs = CS:FrameShare("compendium rows", true)
    if not untilMs then return false end
    b.at, b.untilMs = GetTime(), untilMs
    local ok, sections = coroutine.resume(b.co)
    if not ok then
        cmpBuild = nil
        geterrorhandler()(sections)
        return false
    end
    if coroutine.status(b.co) ~= "dead" then return false end
    cmpBuild = nil
    cmpCache = { sig = b.sig, index = b.index, zone = b.zone, sections = sections }
    return true
end

local TickRows
TickRows = CS.Profile("Compendium rows", function()
    cmpTicking = false
    local b = cmpBuild
    if not b then return end
    -- timers run in the order they were set, so this one would come first: it and the page made a 35 ms frame
    if pageLater then
        cmpTicking = true
        return C_Timer.After(0, TickRows)
    end
    if RunRows(b) then
        -- the page beside the list never shows the rows
        if state.f and state.f:IsShown() and state.tab == COMPENDIUM then private.Render(true, true) end
    elseif cmpBuild then
        cmpTicking = true
        C_Timer.After(0, TickRows)
    end
end)

-- The sections by kind; while they're built, the ones shown before for this zone, or nil and the share done
local function CompendiumRows(zone, index)
    -- recipes shown, proofs shared, skill ranks and, for "I have some", the bags change the rows too; a skill scan
    -- replaces the ranks table
    local ranks = CS.data.skills[CS.CharKey()]
    local sig = table.concat({ zone or "", cmpVersion, CS.visVersion or 0, CS:ShownVersion(), tostring(ranks),
        CompendiumFilters().have and CS.bagsVersion or "" }, "|")
    local c = cmpCache
    if c and c.sig == sig and c.index == index then return c.sections end
    local b = cmpBuild
    if not (b and b.sig == sig and b.index == index) then
        local total = 0
        for _ in pairs(zone and index.byZone[zone] or CS.usedIn) do total = total + 1 end
        b = { sig = sig, index = index, zone = zone, done = 0 }
        b.co = coroutine.create(function()
            return BuildRows(zone, index, ranks, function()
                b.done = math.min(b.done + CMP_BATCH / math.max(total, 1), 1)
                if debugprofilestop() > b.untilMs then coroutine.yield() end
            end)
        end)
        cmpBuild = b
    end
    if RunRows(b) then return cmpCache.sections end
    if not cmpTicking and cmpBuild then
        cmpTicking = true
        C_Timer.After(0, TickRows)
    end
    if c and c.zone == zone and c.index == index then return c.sections end
    return nil, b.done
end

-- The compendium grouped by profession instead of by kind: a reagent under each profession that gets it, gathering
-- before crafting, this character's own first in each, then those no profession gets. Class books (Poisons, Warlock) and
-- the tauren's Cultivation aren't professions
local OTHER_WAYS = "Not from professions"
local GATHERING = { Herbalism = true, Mining = true, Skinning = true, Fishing = true }
-- The title each profession stands under
local function ProfessionTitle(p)
    return p == OTHER_WAYS and "Other sources" or GATHERING[p] and "Gathering" or "Crafting"
end
local function ByProfession()
    return CS.data.settings.cmpGroup == "profession"
end

-- Least skill first (ItemProfs), those of no known skill after; then by name
local function SkillOrder(a, b)
    local x, y = a.skill, b.skill
    if x ~= y then
        if x == nil or y == nil then return y == nil end
        return x < y
    end
    return a.left < b.left
end
local function NameOrder(a, b) return a.left < b.left end

-- The kept rows by kind, copied under each profession, with the profession order; kept with them
local function ProfessionRows(index)
    local c = cmpCache
    if c.byProf then return c.byProf, c.profOrder end
    local byProf, order, me, classes = {}, {}, CS.CharKey(), CS:ClassBooks()
    for _, rows in pairs(c.sections) do
        for _, row in ipairs(rows) do
            local profs = {}
            for prof, skill in pairs(index.profs[row.itemID] or {}) do
                if not classes[prof] and prof ~= "Cultivation" then profs[prof] = skill end
            end
            if not next(profs) then profs = { [OTHER_WAYS] = false } end
            for prof, skill in pairs(profs) do
                if not byProf[prof] then byProf[prof], order[#order + 1] = {}, prof end
                table.insert(byProf[prof], { itemID = row.itemID, lookup = row.itemID, n = row.n, prof = prof,
                    skill = skill or nil })
            end
        end
    end
    local function Rank(p)
        if p == OTHER_WAYS then return 4 end
        return (GATHERING[p] and 0 or 2) + (CS:SkillOf(me, p) ~= nil and 0 or 1)
    end
    table.sort(order, function(a, b)
        local ra, rb = Rank(a), Rank(b)
        if ra ~= rb then return ra < rb end
        return a < b
    end)
    c.byProf, c.profOrder = byProf, order
    return byProf, order
end

-- Names, icons and order only for a section that opens: the headers' counts need none of them, and filters change fast
local function FillRows(rows)
    if rows.filled then return rows end
    rows.filled = true
    for _, row in ipairs(rows) do
        row.icon, row.left = C_Item.GetItemIconByID(row.itemID), CS:ItemName(row.itemID) or ("item " .. row.itemID)
        if row.prof and row.prof ~= OTHER_WAYS then
            -- Enchanting with no skill is a disenchant result, which takes none
            row.right = row.skill and (row.prof .. " " .. row.skill)
                or (row.prof == "Enchanting" and "Disenchanting" or row.prof)
        else
            row.right = row.how and Ways(row.how) or (row.n .. " recipe" .. (row.n == 1 and "" or "s"))
        end
        row.how = nil
    end
    table.sort(rows, rows[1] and rows[1].prof and SkillOrder or NameOrder)
    return rows
end

-- Names that arrived go into the kept rows, which are sorted again: true when an open section holds one. Rebuilding
-- instead asked every reagent's name again, and the answers rebuilt it again, twice a second
local function RenameCompendium(arrived)
    if not cmpCache then return false end
    local open = false
    local function Rename(sections, Key)
        for k, rows in pairs(sections or {}) do
            local touched = false
            if not rows.filled then rows = {} end
            for _, row in ipairs(rows) do
                local name = arrived[row.itemID] and CS:ItemName(row.itemID, true)
                if name and name ~= row.left then row.left, touched = name, true end
            end
            if touched then
                table.sort(rows, rows[1].prof and SkillOrder or NameOrder)
                if not IsCollapsed(Key(k)) then open = true end
            end
        end
    end
    Rename(cmpCache.sections, function(kind) return "reagents:" .. CS.REAGENT_TYPES[kind][2] end)
    Rename(cmpCache.byProf, function(prof) return "reagents:by:" .. prof end)
    return open
end

-- The menu beside the zones: what groups the compendium's list, or sorts the bestiary's
function private.GroupMenuItems(_, root)
    if state.tab == BESTIARY then return private.BestiarySortMenu(root) end
    for _, choice in ipairs({ { nil, "By kind" }, { "profession", "By profession" } }) do
        root:CreateRadio(choice[2], function() return CS.data.settings.cmpGroup == choice[1] end, function()
            CS.data.settings.cmpGroup = choice[1]
            private.Render(true)
        end)
    end
end

-- The reagent compendium: every reagent the shown recipes use, by kind, everywhere or from one zone ("here" follows
-- the player). Everywhere lists at once; a zone waits for the index, built a little each frame the first time.
local function CompendiumView(zone)
    -- a redraw or Back keeps the picked reagent on the right; a new visit starts without one
    if not (state.renderKeep or state.restoring) then state.cmpItem = nil end
    if state.cmpItem then state.currentItem, state.itemPage = state.cmpItem, true end
    if zone == "here" then zone = CS.ZoneHereShown() end
    if zone == "" then zone = nil end
    local index, done = CS:ReagentIndex(Browser.IndexReady)
    -- the player waits for the first index, which may take a bigger share of each frame; a later one isn't waited for
    CS.indexHurry = index == nil
    -- one zone under several spellings ("Atal'Hakkar", "Atal'hakkar") is shown under the one the index keeps
    if zone and index then zone = index.lookup[CS.ZoneKey(zone)] or zone end
    SetHeading("Interface\\Icons\\INV_Misc_Book_09", "Reagent compendium",
        zone and ("Reagents from %s"):format(zone) or "Reagents across every profession")
    local list = { { zoneMenu = true, zoneText = zone or "All zones",
        groupText = ByProfession() and "By profession" or "By kind", groupWidth = 128 }, { spacer = true } }
    -- the filters on how to get a reagent need the index too: without it they'd let everything through; so does
    -- which professions get each
    local cf = CompendiumFilters()
    if not index and (zone or cf.gather or next(HiddenWays(cf)) or ByProfession()) then
        list[3] = { left = GREY .. ("Finding where each reagent comes from... %d%%|r"):format(done * 100) }
        return list
    end
    local sections, built = CompendiumRows(zone, index)
    if not sections then
        list[3] = { left = GREY .. ("Listing reagents... %d%%|r"):format((built or 0) * 100) }
        return list
    end
    local function Section(key, title, rows)
        list[#list + 1] = { header = true, key = key, text = title .. "  " .. GREY .. #rows .. "|r" }
        if not IsCollapsed(key) then
            for _, row in ipairs(FillRows(rows)) do list[#list + 1] = row end
            list[#list + 1] = { spacer = true }
        end
    end
    if ByProfession() then
        local byProf, order = ProfessionRows(index)
        local titled
        for _, prof in ipairs(order) do
            local at, title = #list + 1, ProfessionTitle(prof)
            Section("reagents:by:" .. prof, prof, byProf[prof])
            if title ~= titled then private.Title(list, at, title) end
            titled = title
        end
    else
        for kind, t in ipairs(CS.REAGENT_TYPES) do
            if sections[kind] then Section("reagents:" .. t[2], t[2], sections[kind]) end
        end
    end
    if #list == 2 then
        list[3] = { left = GREY .. (AnyCompendiumFilter() and "No reagent matches the filters."
            or "No reagent the professions use comes from this zone.") .. "|r" }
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
        local kept, passes = {}, CS:FilterTest()
        for _, recipeID in ipairs(ids) do
            if passes(recipeID) then kept[#kept + 1] = recipeID end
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
    for _, id in ipairs(ids or {}) do if id == state.selectedRecipe then keep = true end end
    if not keep then state.selectedRecipe = not pickNone and first or nil end
    return list, #profs
end

local function ItemView(itemID)
    state.currentItem = itemID
    local uses = CS:GetUses(itemID)
    -- a recipe item lists the recipes it teaches instead
    local taught = not uses and CS:GetTaught(itemID)
    -- reagents and recipe items get a page of their own, opened on a new lookup; a redraw stays on what the reader
    -- picked. Other items have no source data, so they get none.
    local hasSources = CS:IsCountedItem(itemID) or CS:IsSourceItem(itemID)
    local gear = CS:MayDisenchant(itemID)
    local hasPage = hasSources or gear
    local page = hasPage and (state.wasPage or not (state.renderKeep or state.restoring))
    local list = ProfessionSections(uses or taught or nil, uses and itemID or nil)
    state.itemPage = page
    if page then state.selectedRecipe = nil end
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
    ItemHeading(itemID, sub)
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
    state.currentItem, state.madeView = itemID, true
    local makers = CS:GetMakers(itemID)
    local list = ProfessionSections(makers)
    local n = makers and #makers or 0
    -- crafted gear still opens on its recipes, except on Alt+Click: the player holds it and may disenchant it
    local listed, gear = #list > 0, CS:MayDisenchant(itemID)
    if gear then
        table.insert(list, 1, { page = true, itemID = itemID, icon = C_Item.GetItemIconByID(itemID), left = "What it disenchants into" })
        table.insert(list, 2, { spacer = true })
        if Browser.altClicked or state.wasPage and (state.renderKeep or state.restoring) then state.itemPage, state.selectedRecipe = true, nil end
    end
    ItemHeading(itemID, n > 0 and ("Made by %d recipe%s"):format(n, n == 1 and "" or "s")
        or (CS.madeBy[itemID] and "Only made by the opposite faction" or "No recipe makes this"))
    if not listed then
        if n > 0 then return list, FILTERED end
        return list, CS.madeBy[itemID] and "Only the opposite faction can make this." or "No recipe makes this item."
    end
    return list
end

-- A search's three lookups. pause: a typed search's, which finds a frame before the list is drawn
local function Find(query, pause)
    local found = { query = query }
    found.hits, found.uses = CS:SearchReagentsByName(query)
    if pause then pause() end
    found.items, found.profs = CS:SearchRecipeItemsByName(query)
    if pause then pause() end
    found.recipes = CS:SearchRecipesByName(query)
    return found
end

-- The one item a search came down to, which opens as if clicked
local function OnlyItem(found)
    if #found.hits + #found.items == 1 and #found.recipes == 0 then return found.hits[1] or found.items[1] end
end

local function BuildView(query)
    state.currentItem, state.madeView, state.picking, homeKeep, state.tab = nil, false, false, false, TabOf(query)
    CS.indexHurry = false
    -- only the item view shows the item page, and it reads whether the page was up
    state.wasPage, state.itemPage = state.itemPage, false
    wipe(viewRecipes)
    if query == "" then return WelcomeView() end
    local zone = query:match("^reagents:(.*)$")
    if zone then return CompendiumView(zone) end
    local home = query:match("^creatures:(.*)$")
    if home then return private.BestiaryView(home) end
    local made = tonumber(query:match("^made:(%d+)$"))
    if made then return MadeView(made) end
    local itemID = CS.ItemIDFromText(query)
    -- a crafted item that no recipe uses opens on the recipes that make it
    if itemID and not CS:GetUses(itemID) and CS:GetMakers(itemID) then return MadeView(itemID) end
    if itemID then return ItemView(itemID) end
    local found = state.found
    state.found = nil
    if not (found and found.query == query) then found = Find(query) end
    local hits, uses, items, profs, recipes = found.hits, found.uses, found.items, found.profs, found.recipes
    -- it keeps recipe items without a known source only once the loot counts are added up
    CS:SumsPending(private.SumsReady)
    local only = OnlyItem(found)
    if only then return ItemView(only) end
    state.picking = #recipes > 0
    -- a new search starts on How to use; a redraw or Back keeps the recipe the player picked
    if not (state.renderKeep or state.restoring) then state.selectedRecipe = nil end
    return PickerView(hits, uses, items, profs, recipes, query)
end

-- Each section or category lists LIST_ROWS rows, then a "Show all" row, and in full a "Show fewer" row at its end; the
-- selected recipe or creature stays listed
local function Trim(list)
    local out, key, n, held, flush = {}, "", 0, 0, nil -- "": rows before any header, as a search of one kind has
    local function Close()
        if held > 0 then
            out[#out + 1] = { more = key, left = GOLD .. ("Show all %d|r"):format(n), flush = flush }
        elseif n > LIST_ROWS and listedAll[key] then
            out[#out + 1] = { fewer = key, left = GOLD .. "Show fewer|r", flush = flush }
        end
        n, held = 0, 0
    end
    for _, e in ipairs(list) do
        if e.header or e.divider or e.spacer then
            Close()
            if e.header or e.divider then key = e.key end
            out[#out + 1] = e
        elseif e.page then
            out[#out + 1] = e
        elseif e.held then -- this many more, which the view left out
            n, held = n + e.held, held + e.held
        else
            n, flush = n + 1, e.flush
            if n <= LIST_ROWS or listedAll[key] or (e.recipeID and e.recipeID == state.selectedRecipe)
                or (e.npc and e.npc == state.creature) then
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
            -- such a row's text is read when it is shown, so the recipe or creature is what it is compared by
            if x.recipeID ~= y.recipeID or x.reagentID ~= y.reagentID or x.npc ~= y.npc then return false end
        elseif x ~= y then
            for k, v in pairs(x) do if y[k] ~= v then return false end end
            for k in pairs(y) do if x[k] == nil then return false end end
        end
    end
    return true
end

local function Refresh(frame)
    local data = frame:GetData()
    if data.header then
        InitHeader(frame, data)
    elseif data.divider then
        InitDivider(frame, data)
    elseif not data.spacer then
        InitRow(frame, data)
    end
end

-- What folds in the list shown: its headers, or its categories when it has no header
local function FoldKeys()
    local headers, categories = {}, {}
    for _, e in ipairs(shownList or {}) do
        if e.header then
            headers[#headers + 1] = e.key
        elseif e.divider then
            categories[#categories + 1] = e.key
        end
    end
    return headers[1] and headers or categories
end

-- The button over the list collapses while any section is open, else expands; grey with nothing to fold
local function UpdateFoldAll()
    local b, keys, folds = Browser.foldAll, FoldKeys(), false
    for _, key in ipairs(keys) do
        if not IsCollapsed(key) then
            folds = true
            break
        end
    end
    b:SetEnabled(keys[1] ~= nil)
    if b.folds == folds then return end
    b.folds = folds
    local atlas = "common-button-collapseExpand-" .. (folds and "up" or "down")
    b:SetNormalAtlas(atlas)
    b:SetPushedAtlas(atlas .. "-pressed")
    b:SetDisabledAtlas(atlas .. "-disabled")
end

function private.FoldAll(folds)
    local keys = FoldKeys()
    if not folds then
        -- a header opened shows its categories open too; their keys start with its own
        for _, key in ipairs(keys) do
            for k in pairs(collapsed) do
                if k:sub(1, #key + 1) == key .. ":" then collapsed[k] = nil end
            end
        end
    end
    for _, key in ipairs(keys) do collapsed[key] = folds end
    private.Render(true, true)
end

local renders, detailNextFrame = 0, false -- Render's calls; whether the next one leaves the page beside the list a frame

-- The list's rows go into the one tree, under their header or divider. Blizzard reuses a frame whose node stays
-- (ValidateDataRange, forever branch): a new provider swapped every frame, 13 ms and 680 KB a fold
do
    -- the frame a row is drawn on, as the element factory picks it: a node keeps its frame for any row of its kind
    local function Kind(e)
        return e.header and "h" or e.spacer and "s" .. tostring(e.spacer) or e.divider and "d" or "b"
    end

    -- { e = row, kids = rows under it }: a spacer closes a section's last category, as it belongs to the section; a
    -- group's title and the gap above it stand alone, so folding the section before them keeps them
    local function Group(list)
        local top, header, divider = {}, nil, nil
        for _, e in ipairs(list) do
            local item = { e = e }
            if e.title or e.top then
                header, divider = nil, nil
                top[#top + 1] = item
            elseif e.header then
                item.kids, header, divider = {}, item, nil
                top[#top + 1] = item
            elseif e.divider then
                item.kids, divider = {}, item
                local into = header and header.kids or top
                into[#into + 1] = item
            else
                if e.spacer then divider = nil end
                local into = divider and divider.kids or header and header.kids or top
                into[#into + 1] = item
            end
        end
        return top
    end

    local function Fill(parent, items)
        for _, item in ipairs(items) do
            local node = parent:Insert(item.e)
            if item.kids then Fill(node, item.kids) end
        end
    end

    -- A node keeps its place and frame while the row there is of the same kind, the new row as its data: a zone
    -- switched made every node anew, and Blizzard made each shown frame again, 13 ms and 1.9 MB. From the first row
    -- of another kind on, the rows are made anew
    local function Patch(parent, items)
        local nodes, i = parent:GetNodes(), 1
        while nodes[i] and items[i] and Kind(nodes[i]:GetData()) == Kind(items[i].e) do
            local node, item = nodes[i], items[i]
            node.data = item.e -- what GetData returns (TreeListDataProvider.lua, forever branch)
            if item.kids then
                -- listed folded: rows it kept go, as they may be out of date, and opening it lists them again
                node:SetCollapsed(false, false, true)
                if item.kids[1] then Patch(node, item.kids) elseif node:GetSize() > 0 then node:Flush() end
            end
            i = i + 1
        end
        -- the node list edited in place, as Remove would one by one
        for at = #nodes, i, -1 do nodes[at] = nil end
        for at = i, #items do
            local item = items[at]
            local node = parent:Insert(item.e)
            if item.kids then Fill(node, item.kids) end
        end
    end

    local function Quiet() end

    -- apart from Render, so /cs profiler shows the ScrollBox's own work: the tree, extents and layout
    function Browser:SetRows(list, keepScroll)
        local tree = state.tree
        -- each insert redraws the whole list at once (OnViewDataChanged), so the redraw waits for the last
        local invalidate = tree.Invalidate
        tree.Invalidate = Quiet
        local ok, err = pcall(Patch, tree:GetRootNode(), Group(list))
        tree.Invalidate = invalidate
        state.draws = state.draws + 1
        tree:Invalidate()
        if not ok then geterrorhandler()(err) end
        if not keepScroll then state.scrollBox:ScrollToBegin(ScrollBoxConstants.NoScrollInterpolation) end
        -- a reused frame keeps its old row's drawing; a new one was just drawn, and a recipe row's text costs most
        state.scrollBox:ForEachFrame(function(frame)
            if frame.drawnAt ~= state.draws then Refresh(frame) end
        end)
    end

    -- A header or divider clicked, folded its new state: rows listed under it fold in place, frames kept. One listed
    -- folded has none yet, so the list is drawn again with them
    function private.Fold(frame, folded)
        local node = frame:GetElementData()
        if node:GetSize() == 0 then return private.Render(true) end
        node:SetCollapsed(folded)
        Refresh(frame)
        UpdateFoldAll()
    end
end

local NextFrameDetail = CS.Profile("Page a frame later", function(keep) private.OpenDetail(keep) end)

-- listOnly: the page beside the list stays as drawn
function private.Render(keepScroll, listOnly)
    renders = renders + 1
    state.renderKeep = keepScroll
    if not keepScroll and not state.restoring then wipe(listedAll) end
    local list, message = BuildView(state.currentQuery)
    list = list and Trim(list) or {}
    PanelTemplates_SetTab(state.f, state.tab)
    -- the reset X follows each tab's filters: the game rechecks it only on menu clicks, as the profession window does
    Browser.filterButton:ValidateResetState()
    state.searchBox.Instructions:SetText(TABS[state.tab].finds)
    if not state.currentItem and not state.picking and not ((keepScroll or state.restoring) and homeKeep) then state.selectedRecipe = nil end
    if keepScroll and SameRows(shownList, list) then
        state.scrollBox:ForEachFrame(Refresh)
    else
        shownList = list
        Browser:SetRows(list, keepScroll)
    end
    UpdateFoldAll()
    if state.seek then private.SeekCreature() end
    -- under the item page row when there is one, clear of it
    state.listEmpty:SetPoint("TOP", 0, #list > 0 and -95 or -60)
    state.listEmpty:SetText(message or "")
    if listOnly then return end
    if not detailNextFrame then return private.ShowDetail(keepScroll) end
    -- the first opening draws the page beside the list a frame later, still unseen: with the list it took 7 ms more of
    -- a 40 ms frame
    detailNextFrame = false
    local at = renders
    pageLater = true
    C_Timer.After(0, function()
        pageLater = false
        if renders == at then NextFrameDetail(keepScroll) end
    end)
end

-- Pages visited, for Back and Forward: { query, recipe, page, typed, cmp, npc }. A search typed letter by letter is one
-- entry. Each tab keeps its own, so Back and Forward stay inside the tab shown; cmp is a reagent picked in the
-- compendium, npc a creature in the bestiary
local HISTORY_MAX = 50
local histories = {}
for tab in ipairs(TABS) do histories[tab] = { at = 0 } end
local function History() return histories[state.tab] end

-- the page being left keeps the recipe or item page the reader had up, and its heading: an item's name may not be
-- cached when Back names it later
local function SaveSpot()
    local h = History()
    local e = h[h.at]
    if e then e.recipe, e.page, e.title, e.scroll = state.selectedRecipe, state.itemPage, state.title:GetText(), state.scrollBox:GetScrollPercentage() end
    -- the tab being left, whatever leaves it, keeps all of it: what is picked, shown in full and scrolled to
    if state.currentQuery then
        tabSpots[state.tab] = { query = state.currentQuery, recipe = state.selectedRecipe, page = state.itemPage, cmpItem = state.cmpItem,
            scroll = state.scrollBox:GetScrollPercentage(), detail = state.detail.scroll:GetVerticalScroll(),
            listedAll = CopyTable(listedAll), expanded = CopyTable(expanded) }
    end
end

local function UpdateNav()
    local h = History()
    state.navBack:SetEnabled(h.at > 1)
    state.navForward:SetEnabled(h.at < #h)
end

-- a new step drops the pages gone back from
local function Push(h, entry)
    for i = #h, h.at + 1, -1 do h[i] = nil end
    if #h >= HISTORY_MAX then table.remove(h, 1) end
    h[#h + 1] = entry
    h.at = #h
end

local function Remember(query, typed, cmp, npc)
    SaveSpot()
    local h = histories[TabOf(query)]
    local e = h[h.at]
    -- the same lookup again is one step, unless a recipe was picked there: the item's page again is a new one
    local same = e and e.query == query and e.cmp == cmp and e.npc == npc and not (e.recipe and not e.page)
    if e and (same or (typed and e.typed)) then
        e.query, e.typed = query, typed
        return
    end
    Push(h, { query = query, typed = typed, cmp = cmp, npc = npc })
end

-- A recipe or the item's own page picked on the left: a step of its own, as the compendium's reagents are, so
-- Back returns to the page it was picked from
function Browser:PickRecipe(recipeID)
    local h = History()
    local e = h[h.at]
    if not e or (recipeID and recipeID == state.selectedRecipe and not state.itemPage)
        or (not recipeID and state.itemPage) then return end
    SaveSpot()
    Push(h, { query = e.query, cmp = e.cmp, recipe = recipeID, page = not recipeID or nil })
    UpdateNav()
end

-- A search still waiting on the last keystroke would read whatever the box holds by then
function Browser:StopTyping()
    if self.typing then self.typing:Cancel() end
    if self.finding then self.finding() end
    self.typing, self.finding = nil, nil
end

-- A typed search finds in the frame share the player waits on, then draws the list the frame after: in one frame
-- "le" took 33.6 ms
function Browser:SearchTyped(text)
    self.finding = CS:InFrames("Typed search", function(pause)
        local found = Find(text, pause)
        local itemID = OnlyItem(found)
        if itemID then private.ReadPage(itemID, pause) end
        coroutine.yield()
        self.finding = nil
        state.found = found
        self:Show(text, true)
        state.found = nil
    end, true)
end

-- show the item's name rather than item:123 or a raw link; every way to another page but a typed search comes here
local function SearchText(query)
    Browser:StopTyping()
    private.StopReading()
    local own = TABS[TabOf(query)].search
    if own then return state.searchBox:SetText(state[own]) end
    local itemID = CS.ItemIDFromText(query) or tonumber(query:match("^made:(%d+)$"))
    -- gear no recipe uses or makes isn't found by its name, so the box stays empty
    local unlisted = itemID and not CS:IsCountedItem(itemID) and not CS.madeBy[itemID] and CS:MayDisenchant(itemID)
    state.searchBox:SetText(unlisted and "" or itemID and (CS:ItemName(itemID) or LinkName(query)) or query)
    -- a name longer than the box would show its end; while typing, the cursor stays where it is
    if not state.searchBox:HasFocus() then state.searchBox:SetCursorPosition(0) end
end

-- The first opening draws every texture for the first time, and textures load in the background: the window stays
-- clear until they are in, a second at most, so it never shows half drawn
function Browser:RevealWhenLoaded()
    state.f:SetAlpha(0)
    self.revealer = self.revealer or CreateFrame("Frame", nil, state.f)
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
        -- and until the page beside the list is drawn, which can take a few frames to read
        if waited > 1 or not (pageLater or Browser.reading) and Loaded(state.f) then
            watcher:SetScript("OnUpdate", nil)
            state.f:SetAlpha(1)
        end
    end)
end

-- The window's frames, made hidden
local function Make()
    CS.readyAt.window = CS.readyAt.window or GetTimePreciseSec()
    Build()
    state.f:HookScript("OnHide", function()
        CS.indexHurry = false
        private.StopReading()
        Browser:SaveLastPage()
    end)
    -- every opening asks again, in the background, for names the client lacked, and starts with the sections folded
    -- again unless it reopens the window as it was left
    state.f:HookScript("OnShow", function()
        CS:RecheckNoNames()
        state.f:Raise() -- opened over what is up already
        if not Browser.reopening then wipe(collapsed) end
    end)
    -- the compendium's index, started at login, tells the window when it is ready. Ready already, as after a login, it
    -- tells no one: the bestiary's list starts here then
    local ready, building = CS:ReagentIndex(Browser.IndexReady)
    if ready and not building then CS:CreatureIndex(private.BestiaryReady) end
end

-- What the window opens on when no page was shown since the reload: the saved page, with "Reopen where you left off"
local function FirstPage()
    local last = CS.data.lastPage
    if CS.data.settings.reopen and type(last) == "table" and type(last.query) == "string" then return last.query, last end
    return ""
end

-- The page a tab was left on before the reload, the same way; up to 1.13.7 only the window's own was saved
local function SavedPage(tab)
    local pages = CS.data.tabPages
    local page = type(pages) == "table" and pages[tab] or CS.data.lastPage
    if CS.data.settings.reopen and type(page) == "table" and type(page.query) == "string" and TabOf(page.query) == tab then return page end
end

local function ReadSaved(query, spot, pause)
    local itemID = spot and spot.cmp or CS.ItemIDFromText(query)
    if spot and spot.recipe then
        private.ReadRecipe(spot.recipe, itemID, pause)
    elseif itemID then
        private.ReadPage(itemID, pause)
    end
end

-- A page drawn hidden that no one saw leaves no step for Back
local function ForgetPredrawn()
    local q = state.predrawn
    if not q then return end
    state.predrawn = nil
    local h = histories[TabOf(q)]
    if h.at == #h and h[h.at] and h[h.at].query == q then h[h.at], h.at = nil, h.at - 1 end
end

-- After login's background work, so the first opening only draws: made then, it took 3 ms of a 40 ms frame. Then the
-- page it opens on, read in spare frames and drawn hidden, so that opening redraws it in place as a reopening does. The
-- other tabs' saved pages are read too, for the click on their tab
function Browser:Prebuild()
    if not state.f then Make() end
    CS:InFrames("Page ahead", function(pause)
        local query, spot = FirstPage()
        ReadSaved(query, spot, pause)
        coroutine.yield()
        if not (state.currentQuery or UnitAffectingCombat("player")) then
            query, spot = FirstPage()
            self.predrawing = true
            local ok, err = pcall(function()
                if spot then self:RestoreLastPage(spot) else self:Show(query) end
            end)
            self.predrawing = false
            if not ok then geterrorhandler()(err) end
            coroutine.yield()
        end
        for tab in ipairs(TABS) do
            local saved = not tabSpots[tab] and tab ~= state.tab and SavedPage(tab)
            if saved then ReadSaved(saved.query, saved, pause) end
        end
    end)
end

function Browser:IsOpen()
    return state.f ~= nil and state.f:IsShown()
end

-- The profiler's slow frames and /cs report name the page the window was on; a plain field, so the profiler never wraps
-- it. A creature's name alone could be an item's
CS.Profiler.Page = function()
    if not (state.f and state.f:IsShown()) then return nil end
    local name = Browser:PageName(0)
    return name and state.tab == BESTIARY and state.creature and ("The bestiary, " .. name) or name
end

-- fromTyping: the search box already holds the text, so don't overwrite it mid-edit; spot: a saved page's picks
function Browser:Show(query, fromTyping, spot)
    if self.predrawing then
        state.predrawn = strtrim(query or "")
    else
        ForgetPredrawn()
    end
    local first = not state.f or not self.revealer
    if not state.f then Make() end
    -- hidden frames don't run the wait for the art, so the first opening starts it
    if not self.predrawing then
        if first then self:RevealWhenLoaded() end
        state.f:Show()
    end
    -- remembered first: the page being left is saved with its own query
    local q = strtrim(query or "")
    local tab = TabOf(q)
    -- a saved page's reagent or creature belongs to its step, or Back returns to the list without it
    local cmp, npc = spot and tab == COMPENDIUM and spot.cmp or nil, spot and tab == BESTIARY and spot.npc or nil
    Remember(q, fromTyping == true, cmp, npc)
    state.currentQuery = q
    if fromTyping then private.StopReading() else SearchText(state.currentQuery) end
    -- set before the one draw, as Back and Forward set theirs
    if spot then
        state.selectedRecipe, state.itemPage = spot.recipe and CS.recipes[spot.recipe] and spot.recipe or nil, spot.page
        if tab == COMPENDIUM then state.cmpItem = cmp elseif tab == BESTIARY then state.creature = npc end
        state.restoring = true
    end
    detailNextFrame = first
    private.Render(false)
    state.restoring = false
    UpdateNav()
end

-- An item clicked in the window: shown once its page is read, so the list and the page change together
function Browser:ShowItem(itemID)
    private.ReadThen(function(pause) private.ReadPage(itemID, pause) end, function() self:Show("item:" .. itemID) end)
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
    local home = q:match("^creatures:(.*)$")
    if home then
        if e.npc then return CS:CreatureName(e.npc) or "A creature" end
        return home == "" and "The bestiary" or home == "here" and "Creatures in this zone" or ("Creatures in " .. home)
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
    state.currentQuery, state.selectedRecipe, state.itemPage = e.query, e.recipe, e.page
    if TabOf(e.query) == COMPENDIUM then state.cmpItem = e.cmp elseif TabOf(e.query) == BESTIARY then state.creature = e.npc end
    SearchText(state.currentQuery)
    state.restoring = true
    private.Render(false)
    state.restoring = false
    if e.scroll then state.scrollBox:SetScrollPercentage(e.scroll) end
    UpdateNav()
end

-- A reagent picked in the compendium: a step of its own, so Back returns to the one before
function Browser:PickReagent(itemID)
    Remember(state.currentQuery, false, itemID)
    state.cmpItem, state.currentItem, state.itemPage, state.selectedRecipe = itemID, itemID, true, nil
    UpdateNav()
end

-- A creature picked in the bestiary, a step the same way
function Browser:PickCreature(npc)
    Remember(state.currentQuery, false, nil, npc)
    state.creature = npc
    UpdateNav()
end

-- A creature's page opened from elsewhere, beside the whole list with no search: its zone opens there, its row in view
function Browser:OpenCreature(npc)
    state.bstSearch, state.seek = "", npc
    self:Show("creatures:", false, { query = "creatures:", npc = npc })
end

-- Home opens the shown tab's own first page, as the Adventure Guide's does: the start page, or the whole compendium or
-- bestiary with nothing picked and no search
function Browser:GoHome()
    local own = TABS[state.tab].search
    if own and state[own] ~= "" then
        state[own] = ""
        if state.tab == COMPENDIUM then self:CompendiumChanged() end
    end
    self:Show(TABS[state.tab].first)
end

-- A tab returns to where it was left, before a reload too, adding no step; only Home goes to its first page
function Browser:SwitchTab(tab)
    if state.tab == tab then return end
    SaveSpot()
    local spot = tabSpots[tab]
    if not spot then
        local saved = SavedPage(tab)
        if saved then
            return private.ReadThen(function(pause) ReadSaved(saved.query, saved, pause) end, function() self:RestoreLastPage(saved) end)
        end
        return self:Show(TABS[tab].first)
    end
    state.currentQuery, state.selectedRecipe, state.itemPage, state.cmpItem = spot.query, spot.recipe, spot.page, spot.cmpItem
    wipe(listedAll)
    for k, v in pairs(spot.listedAll) do listedAll[k] = v end
    SearchText(state.currentQuery)
    state.restoring = true
    private.Render(false)
    state.restoring = false
    -- tables shown in full need a second draw; the first one cleared them
    if next(spot.expanded) then
        for k, v in pairs(spot.expanded) do expanded[k] = v end
        private.ShowDetail(true)
    end
    state.scrollBox:SetScrollPercentage(spot.scroll)
    state.detail.scroll:SetVerticalScroll(spot.detail)
    -- drawn hidden after login and left for another tab's page, it had no step (ForgetPredrawn): now it is seen
    local h = History()
    if h.at == 0 then
        Push(h, { query = spot.query, cmp = tab == COMPENDIUM and spot.cmpItem or nil, npc = tab == BESTIARY and state.creature or nil })
    end
    UpdateNav()
end

-- The page the window closed on and each tab's last one, kept over a reload or logout; Back and Forward stay with the
-- session. A tab not opened since the login keeps the page it had
function Browser:SaveLastPage()
    if not state.currentQuery then return end
    local function Page(tab, query, recipe, page, cmp)
        return { query = query, recipe = recipe, page = page, cmp = tab == COMPENDIUM and cmp or nil, npc = tab == BESTIARY and state.creature or nil }
    end
    local pages = type(CS.data.tabPages) == "table" and CS.data.tabPages or {}
    for tab, spot in pairs(tabSpots) do pages[tab] = Page(tab, spot.query, spot.recipe, spot.page, spot.cmpItem) end
    local tab = TabOf(state.currentQuery)
    pages[tab] = Page(tab, state.currentQuery, state.selectedRecipe, state.itemPage, state.cmpItem)
    CS.data.lastPage, CS.data.tabPages = pages[tab], pages
end

-- After a reload: the saved page, its recipe only while that recipe still exists
function Browser:RestoreLastPage(spot)
    self:Show(spot.query, false, spot)
end

-- /cs and the minimap button; with "Reopen where you left off" the window comes back as it was closed, redrawn in
-- place for what changed while it was hidden
function Browser:Toggle()
    local reopen = CS.data.settings.reopen
    -- drawn hidden for a setting or saved page changed since: opened as if never drawn
    if state.predrawn and state.predrawn ~= strtrim((FirstPage())) and not (state.f and state.f:IsShown()) then
        ForgetPredrawn()
        state.currentQuery = nil
    end
    if state.f and state.f:IsShown() then
        state.f:Hide()
    elseif state.f and state.currentQuery and (reopen or state.predrawn) then
        -- drawn hidden after login: the first opening still waits for the art and draws the page beside a frame later
        if state.predrawn then
            state.predrawn = nil
            self:RevealWhenLoaded()
            detailNextFrame = true
        end
        self.reopening = true
        state.f:Show()
        self.reopening = false
        private.Render(true)
        UpdateNav()
    elseif reopen and not state.currentQuery and type(CS.data.lastPage) == "table" and type(CS.data.lastPage.query) == "string" then
        self:RestoreLastPage(CS.data.lastPage)
    else
        self:Show("")
    end
end

-- A name that arrived goes only where the window showed its id: list rows and the heading get it in place, and the
-- right pane draws again, as it holds names inside sentences. The list is never searched again for it.
local function Relabel(arrived)
    local reordered = RenameCompendium(arrived)
    if state.tab == COMPENDIUM then
        -- the picked reagent's page on the right holds names too
        if reordered then private.Render(true) elseif state.cmpItem then private.ShowDetail(true) end
        return
    end
    -- gear's page depends on its quality and level, which just arrived
    if state.currentItem and arrived[state.currentItem] and CS.IsGear(state.currentItem) then return private.Render(true) end
    state.scrollBox:ForEachFrame(function(row)
        local id = row.itemID
        local data = id and arrived[id] and row.GetData and row:GetData()
        local name = data and CS:ItemName(id, true)
        if name and data.left == "item " .. id then
            data.left = name
            row.Label:SetText(name)
        end
    end)
    if arrived[state.headingItem or 0] then RenameHeading() end
    private.Redraw()
end

Relabel = CS.Profile("Item names arrived", Relabel)

-- Names of uncached items arrive in bursts and are placed together. An item the server has no data for answers
-- every time it is asked, and some answer yet stay nameless: each item counts once a session.
local redrawSoon, arrivedNames, placed = nil, {}, {}
function Browser:ItemDataArrived(_, itemID, success)
    if CS.IsSecret(itemID, success) or success == false then return end
    CS:NameArrived(itemID)
    if not CS.missingNames[itemID] or placed[itemID] then return end
    CS.missingNames[itemID] = nil
    placed[itemID], arrivedNames[itemID] = true, true
    if redrawSoon then return end
    redrawSoon = C_Timer.NewTimer(0.3, function()
        redrawSoon = nil
        local arrived = arrivedNames
        arrivedNames = {}
        if state.f and state.f:IsShown() then Relabel(arrived) end
    end)
end

-- The compare tooltips never refresh on their own: when data one waits for arrives, the hovered item is set again.
-- Twice a hover at most: setting it again asks the compare data anew, and its answer would set it again for good.
local REFRESHES = 2
function Browser:TOOLTIP_DATA_UPDATE(_, dataInstanceID)
    if not dataInstanceID or CS.IsSecret(dataInstanceID) then return end
    local owner = GameTooltip:GetOwner()
    if not (owner and owner.itemID and owner:GetScript("OnEnter") == ShowItemTooltip) then return end
    if owner.hoverAt ~= state.hoverAt or (owner.refreshes or 0) >= REFRESHES then return end
    for _, tip in ipairs({ ShoppingTooltip1, ShoppingTooltip2 }) do
        if tip and tip:IsShown() and tip:HasDataInstanceID(dataInstanceID) then
            owner.refreshes = (owner.refreshes or 0) + 1
            state.refreshing = true
            ShowItemTooltip(owner)
            state.refreshing = false
            return
        end
    end
end

-- Tracked recipes: redraw where the reader is; the compendium only filters by them, and its kept rows are marked old
-- while the window is closed or on another tab too
function Browser:ItemsChanged()
    local cf = CS.data.settings.cmpFilters
    local filtered = cf and cf.tracked
    if filtered then Browser:CompendiumChanged() end
    if not (state.f and state.f:IsShown()) then return end
    if state.tab == WORKBENCH then
        private.Render(true)
    elseif filtered and state.tab == COMPENDIUM then
        private.Render(true, true)
    end
end

-- A profession window scan adds, drops or marks recipes; a hidden window redraws when it opens
function Browser:RecipesChanged()
    if state.f and state.f:IsShown() then private.Render(true) end
end

-- Creature names the game supplied late: the detail pane shows them
function Browser:NamesArrived()
    if not (state.f and state.f:IsShown()) then return end
    RenameHeading()
    if state.tab == BESTIARY then private.Render(true, true) end
    private.Redraw()
end

-- Drop and gathering counts show only in the detail pane, so the list stays as it is
function Browser:CountsChanged()
    -- the compendium's rows change only with its index, which a later look rebuilds
    CS:CompendiumStale()
    CS:BestiaryStale()
    if state.f and state.f:IsShown() then private.Redraw() end
end

-- A new zone: the compendium may show the one we are in, the bestiary lists it first, an item's page may show only
-- what is here
function Browser:ZoneChanged()
    if not (state.f and state.f:IsShown()) then return end
    if state.currentQuery == "reagents:here" then
        private.Render(true)
    elseif state.currentQuery == "creatures:" or state.currentQuery == "creatures:here" then
        private.Render(true, true)
    elseif CS.data.settings.zoneOnly then
        private.Redraw()
    end
end

-- Reagent counts changed ({ [itemID] = true }, nil for everything): the list when a recipe it holds uses one, since it
-- sorts craftable recipes first and the materials filter reads the bags; else the pane when its recipe does
function Browser:BagsChanged(_, changed)
    if not (state.f and state.f:IsShown()) then return end
    if state.tab == BESTIARY then return end
    -- the compendium's list reads the bags for "I have some" only; its picked reagent's page always does
    if state.tab == COMPENDIUM then
        if CompendiumFilters().have then private.Render(true, true) end
        if state.itemPage and state.currentItem and (not changed or changed[state.currentItem]) then private.ShowDetail(true) end
        return
    end
    if not changed or state.currentQuery == "" then return private.Render(true) end
    local list, pane = false, false
    for itemID in pairs(changed) do
        if itemID == state.currentItem then pane = true end
        for _, id in ipairs(CS.usedIn[itemID] or {}) do
            if viewRecipes[id] then list = true end
            if id == state.selectedRecipe then pane = true end
        end
    end
    if list then
        private.Render(true)
    elseif pane then
        private.ShowDetail(true)
    end
end

-- A profession was hidden or shown in the settings
-- Gear came or went: an open dust, essence or shard page lists the enchanter's gear that gives it
function Browser:GearChanged()
    if state.f and state.f:IsShown() and state.itemPage and state.currentItem and CS.DISENCHANT_RULES[state.currentItem] then private.ShowDetail(true) end
end

function Browser:FilterChanged()
    CS:VisibilityChanged()
    Browser:CompendiumChanged()
    if state.f and state.f:IsShown() then private.Render(true) end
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

-- What the player waits on uses up this frame's share of background work first: the page and the
-- compendium's rows met in a 35 ms frame
local drawingAt
local function Waited(fn)
    return function(...)
        if drawingAt == GetTime() then return fn(...) end
        drawingAt = GetTime()
        local start = debugprofilestop()
        fn(...)
        drawingAt = nil
        CS:Foreground(debugprofilestop() - start)
    end
end
private.Render, private.ShowDetail = Waited(private.Render), Waited(private.ShowDetail)

-- the window's own drawing, which the method profiling can't see
private.Render, private.ShowDetail, private.DrawDetail = CS.Profile("Browser Render", private.Render), CS.Profile("Browser ShowDetail", private.ShowDetail),
    CS.Profile("Browser DrawDetail", private.DrawDetail)
BuildView = CS.Profile("Browser BuildView", BuildView)
Trim, SameRows = CS.Profile("Browser Trim", Trim), CS.Profile("Browser SameRows", SameRows)
Build = CS.Profile("Browser Build", Build) -- the window's frames, made on its first opening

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
    local function AltAlone() return IsAltKeyDown() and not IsShiftKeyDown() and not IsControlKeyDown() end
    -- crafted gear opens on what it disenchants into. Cleared even if the page errors, or it would keep opening there
    local function ShowAltClicked(link, onRecipe)
        local itemID = CS.ItemIDFromText(link)
        private.ReadThen(function(pause) if itemID then private.ReadPage(itemID, pause) end end, function()
            self.altClicked = not onRecipe
            local ok, err = pcall(self.Show, self, link)
            self.altClicked = false
            if not ok then geterrorhandler()(err) end
        end)
    end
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
                        if not AltAlone() then return end
                        local schematic = slot.GetReagentSlotSchematic and slot:GetReagentSlotSchematic()
                        local reagent = schematic and schematic.reagents and schematic.reagents[1]
                        if reagent and reagent.itemID then
                            GameTooltip:Hide()
                            self:ShowItem(reagent.itemID)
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
        -- an enchant makes no item, so its output icon passes HandleModifiedItemClick no item link: Alt opens the
        -- recipe here. PostClick, as Init sets the icon a new OnClick
        if form.OutputIcon then
            form.OutputIcon:HookScript("PostClick", function()
                local schematic = form.recipeSchematic
                if not (AltAlone() and schematic and schematic.recipeID) or schematic.outputItemID then return end
                local rec = CS.recipes[schematic.recipeID]
                GameTooltip:Hide()
                self:Show(rec and rec.n or schematic.name or "", nil, { recipe = schematic.recipeID })
            end)
        end
    end
    -- the big icon of an item opened in the auction house answers Ctrl and Shift alone (AuctionHouseItemDisplayMixin,
    -- forever branch), so Alt is free there; the rows act on any click and are left alone
    local function HookAuctionHouse()
        local ah = AuctionHouseFrame
        if not ah or hookedSlots[ah] then return end
        hookedSlots[ah] = true
        local commodity = ah.CommoditiesBuyFrame and ah.CommoditiesBuyFrame.BuyDisplay
        for _, page in pairs({ item = ah.ItemBuyFrame, commodity = commodity, own = ah.AuctionsFrame }) do
            local display = page.ItemDisplay
            if display and display.ItemButton then
                display.ItemButton:HookScript("OnClick", function(_, button)
                    local link = button == "LeftButton" and AltAlone() and display:GetItemLink()
                    if not link then return end
                    GameTooltip:Hide()
                    ShowAltClicked(link)
                end)
            end
        end
    end
    local hookOnLoad = { Blizzard_Professions = HookProfessionWindow, Blizzard_AuctionHouseUI = HookAuctionHouse }
    for name, hook in pairs(hookOnLoad) do
        if C_AddOns.IsAddOnLoaded(name) then hook() end
    end
    self:RegisterEvent("ADDON_LOADED", function(_, name)
        if hookOnLoad[name] then hookOnLoad[name]() end
    end)
    hooksecurefunc("HandleModifiedItemClick", function(link)
        if not link or CS.IsSecret(link) or not link:find("item:") then return end
        if AltAlone() then
            -- the profession window's output icon opens on the recipe
            local form = ProfessionsFrame and ProfessionsFrame.CraftingPage and ProfessionsFrame.CraftingPage.SchematicForm
            local output = form and form.OutputIcon
            ShowAltClicked(link, output and output:IsVisible() and output:IsMouseOver())
        elseif IsShiftKeyDown() and state.searchBox and state.searchBox:HasFocus() then
            state.searchBox:ClearFocus()
            self:Show(link)
        end
    end)
end
