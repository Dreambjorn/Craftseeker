-- Craftseeker: /cs report, what a bug report needs as text to copy: version, settings, addons, sharing, debug lines
local _, CS = ...

local Report = {}
CS.Report = Report

local W, H, PAD_X = 560, 460, 16
local CONTENT_W = W - 2 * PAD_X - 26
local win

-- Chat formatting out, a link's text kept: chat lines can't be copied, this text can
local function Plain(text)
    return (text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t", ""):gsub("|H.-|h(.-)|h", "%1"):gsub("||", "|"))
end

function Report:Lines()
    local data, version, number = CS.data, GetBuildInfo()
    local settings, peers = {}, 0
    for key, value in pairs(data.settings) do
        if type(value) == "boolean" then settings[#settings + 1] = key .. (value and " on" or " off") end
    end
    table.sort(settings)
    for _ in pairs(data.peers) do peers = peers + 1 end
    -- GetNumAddOns counts only the AddOns folder, never the game's own
    local addons = {}
    for i = 1, C_AddOns.GetNumAddOns() do
        local name = C_AddOns.GetAddOnInfo(i)
        if name ~= "Craftseeker" and C_AddOns.IsAddOnLoaded(i) then
            local v = C_AddOns.GetAddOnMetadata(name, "Version")
            addons[#addons + 1] = v and v ~= "" and name .. " " .. v or name
        end
    end
    table.sort(addons)
    local lines = {
        ("Craftseeker report %s"):format(date("%Y-%m-%d %H:%M")),
        ("Version %s, client %s.%s"):format(C_AddOns.GetAddOnMetadata("Craftseeker", "Version") or "?", version, number),
        ("Data: %d recipes seen on Forever, %d players' data"):format(CS:CountRecipes(), peers),
        "Settings: " .. table.concat(settings, ", "),
        "Window: " .. Plain(CS.Profiler.Page() or "closed"),
        "Bestiary: " .. CS:BestiaryLine(),
        "Other addons: " .. (#addons > 0 and table.concat(addons, ", ") or "none"),
        "",
        "Sharing",
    }
    for _, line in ipairs(CS:GetModule("Share"):Status(true)) do lines[#lines + 1] = "- " .. Plain(line) end
    lines[#lines + 1] = ""
    local kept, n = CS.debugLines, #CS.debugLines
    if n == 0 then
        lines[#lines + 1] = "No debug messages yet since the last /reload"
    else
        -- players' names out, each still told apart, since the report gets posted
        local names, count = {}, 0
        local function Hide(name)
            if not names[name] then count = count + 1; names[name] = "player " .. count end
            return names[name]
        end
        lines[#lines + 1] = ("Last %d debug messages, players' names hidden"):format(n)
        -- oldest first: the ring's oldest slot follows the newest, or is the first while it fills
        for k = 0, n - 1 do
            local i = (CS.debugAt + k) % n + 1
            lines[#lines + 1] = date("%H:%M:%S ", CS.debugTimes[i]) .. Plain((kept[i]:gsub("\1(.-)\2", Hide)))
        end
    end
    return lines
end

local function Build()
    win = CreateFrame("Frame", "CraftseekerReport", UIParent, "PortraitFrameTemplate")
    win:SetSize(W, H)
    win:SetPoint("CENTER")
    win:SetMovable(true)
    win:EnableMouse(true)
    win:RegisterForDrag("LeftButton")
    win:SetScript("OnDragStart", win.StartMoving)
    win:SetScript("OnDragStop", win.StopMovingOrSizing)
    -- above the browser window, which sits in HIGH
    win:SetFrameStrata("DIALOG")
    win:SetToplevel(true)
    win:SetClampedToScreen(true)
    win:SetTitle("Craftseeker report")
    win:SetPortraitToAsset("Interface\\Icons\\INV_Misc_Note_01")
    tinsert(UISpecialFrames, "CraftseekerReport")
    -- as for the browser window: the template's X does nothing in combat
    win.CloseButton:SetScript("OnClick", function() win:Hide() end)

    local title = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge2")
    title:SetPoint("TOPLEFT", 66, -30)
    title:SetText("For a bug report")
    local hint = win:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    hint:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -3)
    hint:SetTextColor(0.7, 0.7, 0.7)
    hint:SetText("Ctrl+C copies it, all selected")

    local panel = CreateFrame("Frame", nil, win)
    panel:SetPoint("TOPLEFT", 5, -72)
    panel:SetPoint("BOTTOMRIGHT", -5, 5)
    local bg = panel:CreateTexture(nil, "BACKGROUND")
    bg:SetAtlas("Professions-Recipe-Background")
    bg:SetAllPoints()
    local border = CreateFrame("Frame", nil, panel, "NineSlicePanelTemplate")
    border:SetAllPoints()
    NineSliceUtil.ApplyLayoutByName(border, "InsetFrameTemplate")

    local scroll = CreateFrame("ScrollFrame", nil, panel)
    scroll:SetPoint("TOPLEFT", PAD_X, -12)
    scroll:SetPoint("BOTTOMRIGHT", -24, 8)
    local bar = CreateFrame("EventFrame", nil, panel, "MinimalScrollBar")
    bar:SetPoint("TOPLEFT", scroll, "TOPRIGHT", 6, 0)
    bar:SetPoint("BOTTOMLEFT", scroll, "BOTTOMRIGHT", 6, 0)
    local box = CreateFrame("EditBox", nil, scroll)
    box:SetMultiLine(true)
    box:SetAutoFocus(false)
    box:SetFontObject("GameFontHighlight")
    box:SetWidth(CONTENT_W)
    -- the text is selected from the start, so Escape closes at once rather than first leaving the box
    box:SetScript("OnEscapePressed", function() win:Hide() end)
    -- for copying only: any typing, cutting or pasting puts the report back
    box:SetScript("OnTextChanged", function(self, userInput)
        if userInput and self.report then
            self:SetText(self.report)
            self:HighlightText()
        end
    end)
    -- a click would leave one spot selected; copying wants all of it
    box:SetScript("OnMouseUp", function(self) self:HighlightText() end)
    scroll:SetScrollChild(box)
    ScrollUtil.InitScrollFrameWithScrollBar(scroll, bar)
    win.Box = box
    -- the box's height from the text as wrapped, so the scroll ends where it does; invisible, not hidden, to be laid out
    local measure = box:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    measure:SetWidth(CONTENT_W)
    measure:SetPoint("TOPLEFT")
    measure:SetAlpha(0)
    win.Measure = measure
    -- the text is only for copying: nothing of it stays once closed
    win:SetScript("OnHide", function()
        box.report = nil
        box:SetText("")
        measure:SetText("")
    end)
end

-- Built fresh on each open, so it holds the debug lines up to now
function Report:Open()
    if not win then Build() end
    local lines = self:Lines()
    win.Box.report = table.concat(lines, "\n")
    win.Box:SetText(win.Box.report)
    win.Measure:SetText(win.Box.report)
    win.Box:SetHeight(win.Measure:GetStringHeight() + 20)
    win:Show()
    win.Box:SetFocus()
    win.Box:HighlightText()
end
