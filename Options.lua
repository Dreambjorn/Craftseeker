-- Craftseeker: settings page under Options > AddOns, and the minimap button
local _, CS = ...
local Options = CS:NewModule("Options", "AceEvent-3.0")

local ICON = "Interface\\Icons\\INV_Misc_Bag_Hearthstone"

local function OpenBrowser()
    CS:GetModule("Browser"):Toggle()
end

-- The game refuses to open its settings panel in combat (OpenSettingsPanel is protected): it opens once combat ends
function CS:OpenSettings()
    if not Options.categoryID then return end
    if not InCombatLockdown() then
        Settings.OpenToCategory(Options.categoryID)
        return
    end
    self:Print("settings open when combat ends.")
    Options:RegisterEvent("PLAYER_REGEN_ENABLED", function()
        Options:UnregisterEvent("PLAYER_REGEN_ENABLED")
        Settings.OpenToCategory(Options.categoryID)
    end)
end

local function AddCheckbox(category, key, name, tooltip, get, set, default)
    local setting = Settings.RegisterProxySetting(category, "Craftseeker_" .. key, Settings.VarType.Boolean, name,
        default ~= false, get, set)
    Settings.CreateCheckbox(category, setting, tooltip)
end

function Options:BuildSettings()
    local category, layout = Settings.RegisterVerticalLayoutCategory("Craftseeker")
    local data = CS.data
    layout:AddInitializer(CreateSettingsButtonInitializer("", "Open Craftseeker", OpenBrowser,
        "Opens the Craftseeker window, as /cs and the minimap button do.", true))
    local function Title(text) layout:AddInitializer(CreateSettingsListSectionHeaderInitializer(text)) end
    Title("General")
    AddCheckbox(category, "minimap", "Minimap button", "Shows the Craftseeker button on the minimap.",
        function() return not data.minimap.hide end,
        function(value) CS:SetMinimapButton(value) end)
    AddCheckbox(category, "reopen", "Reopen where you left off",
        "/cs and the minimap button open the window as you closed it: the same page, recipe and scroll. After a reload each tab opens on its last page. Untick it to open the start page each time. Looking up an item always opens that item.",
        function() return data.settings.reopen end,
        function(value) data.settings.reopen = value end, false)
    AddCheckbox(category, "tooltip", "Reagent line in tooltips",
        "Adds how many recipes use a crafting reagent to its item tooltip.",
        function() return data.settings.tooltip end,
        function(value) data.settings.tooltip = value end)
    AddCheckbox(category, "unitMenu", "Bestiary in right-click menus",
        "Adds \"Open bestiary\" to the menu you get by right-clicking the frame of a mob: your target, your focus or a boss. In dungeons and raids the game hides which mob it is, so the menu stays as it was.",
        function() return data.settings.unitMenu end,
        function(value) data.settings.unitMenu = value end)
    AddCheckbox(category, "models", "3D models in the bestiary",
        "Shows each creature in 3D on its bestiary page. The models are the game's own. Your frame rate may drop a little while one is on screen.",
        function() return data.settings.models end,
        function(value)
            data.settings.models = value
            self:SendMessage("CRAFTSEEKER_FILTER")
        end, false)
    Title("Recipe lists")
    AddCheckbox(category, "others", "Show other professions",
        "Lists the professions this character hasn't learned on the start page, folded, below your own.",
        function() return data.settings.others end,
        function(value)
            data.settings.others = value
            self:SendMessage("CRAFTSEEKER_FILTER")
        end)
    AddCheckbox(category, "opposite", "Show opposite faction",
        "Also lists recipes only the opposite faction can learn. The factions can't trade, so they are hidden unless you tick this.",
        function() return data.settings.opposite end,
        function(value)
            data.settings.opposite = value
            CS:VisibilityChanged()
            self:SendMessage("CRAFTSEEKER_FILTER")
        end, false)
    AddCheckbox(category, "unconfirmed", "Show unconfirmed recipes",
        "Also lists, in grey, recipes no player has seen in game yet. They may not exist. One shows normally once you, or two other Craftseeker users, find it in play.",
        function() return data.settings.unconfirmed end,
        function(value)
            data.settings.unconfirmed = value
            CS:VisibilityChanged()
            self:SendMessage("CRAFTSEEKER_FILTER")
        end, false)
    Title("Sharing")
    AddCheckbox(category, "share", "Share data with other players",
        "Trades what you record with every Craftseeker user online: drops, gathering, fishing, vendor prices, creatures, places, quests and recipes seen. What others sent you is passed on too, through a hidden channel, your guild, your group and your friends lists, so everyone's data fills in.",
        function() return data.settings.share end,
        function(value)
            data.settings.share = value
            CS:GetModule("Share"):Apply()
        end)
    AddCheckbox(category, "exportReminder", "Remind me to share my data",
        "When 25 or more creatures and gathering spots gave you loot since your last /cs export, a chat line points to it while you rest at an inn or in a city, at most once an hour.",
        function() return data.settings.exportReminder end,
        function(value) data.settings.exportReminder = value end)
    AddCheckbox(category, "debug", "Show debug messages",
        "Prints what sharing does (channel test, data received and sent, failed whispers).",
        function() return data.settings.debug end,
        function(value) data.settings.debug = value end, false)
    -- pages to leave out professions and classes none of the characters will learn; poisons are the rogue's
    self.pages = {
        Professions = Settings.RegisterVerticalLayoutSubcategory(category, "Professions"),
        Classes = Settings.RegisterVerticalLayoutSubcategory(category, "Classes"),
    }
    self.listed = {}
    self:AddProfessions()
    Settings.RegisterAddOnCategory(category)
    self.categoryID = category:GetID()
end

-- A checkbox per profession or class with recipes, sorted at login; one a profession window brings later is added at
-- the end (the settings panel reads a page's initializers each time it shows the page)
function Options:AddProfessions()
    local data, isClass, new = CS.data, CS:ClassBooks(), {}
    for _, rec in pairs(CS.recipes) do
        if rec.p and not self.listed[rec.p] then
            self.listed[rec.p] = true
            new[#new + 1] = rec.p
        end
    end
    table.sort(new)
    for _, p in ipairs(new) do
        AddCheckbox(self.pages[isClass[p] and "Classes" or "Professions"], "show_" .. (p:gsub("%W", "")), p,
            ("Lists %s %s. Untick it to hide them everywhere."):format(p, isClass[p] and "spells that use reagents" or "recipes"),
            function() return not data.settings.hidden[p] end,
            function(value)
                data.settings.hidden[p] = not value or nil
                CS:VisibilityChanged()
                self:SendMessage("CRAFTSEEKER_FILTER")
            end)
    end
end

-- Minimap button -----------------------------------------------------------------

function CS:SetMinimapButton(show)
    self.data.minimap.hide = not show
    local icon = LibStub("LibDBIcon-1.0")
    if show then icon:Show("Craftseeker") else icon:Hide("Craftseeker") end
end

function Options:BuildMinimapButton()
    local broker = LibStub("LibDataBroker-1.1"):NewDataObject("Craftseeker", {
        type = "launcher",
        text = "Craftseeker",
        icon = ICON,
        OnClick = function(_, button)
            if IsShiftKeyDown() then CS.Profiler:Open()
            elseif button == "RightButton" then CS:OpenSettings() else OpenBrowser() end
        end,
        OnTooltipShow = function(tooltip)
            tooltip:AddLine("|cffff8c33Craftseeker|r")
            tooltip:AddLine("Click to open Craftseeker.", 1, 1, 1)
            tooltip:AddLine("Right-click for settings.", 0.7, 0.7, 0.7)
            tooltip:AddLine(CS.Profiler.active and "Shift-click for the profiler, measuring now." or "Shift-click for the profiler.",
                0.7, 0.7, 0.7)
        end,
    })
    LibStub("LibDBIcon-1.0"):Register("Craftseeker", broker, CS.data.minimap)
end

function Options:OnEnable()
    self:BuildMinimapButton()
    self:BuildSettings()
    self:RegisterMessage("CRAFTSEEKER_RECIPES", "AddProfessions")
end
