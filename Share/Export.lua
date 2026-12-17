-- Craftseeker: /cs export, all this install recorded and other players' data in the room left, as one code to paste on
-- the share page, which hands it to the bake
local _, CS = ...
local Share = CS:GetModule("Share")
local private = Share.private

local Export = {}
CS.Export = Export

-- the Worker named "share" on the account's craftseeker.workers.dev subdomain
local PAGE = "https://share.craftseeker.workers.dev"
local PREFIX, FORMAT = "CS1:", "1"
-- characters; the share page takes no longer code
Export.MAX_CODE = 130000
local SLACK = 2000 -- packed bytes left over that are worth another pass over the copies that didn't fit

-- A secret of this install, only ever in the code: the page keeps its hash, and the first hash an install sends is the
-- only one taken as that install's after. Never sent in game, so other players can't pose as us
local function Key()
    local data = CS.data
    if type(data.exportKey) ~= "string" or not data.exportKey:match("^%x+$") or #data.exportKey ~= 32 then
        local parts = {}
        for i = 1, 8 do
            parts[i] = ("%04x"):format((math.random(0, 0xffff) + math.floor(debugprofilestop() * 1000) + i * GetServerTime())
                % 0x10000)
        end
        data.exportKey = table.concat(parts)
    end
    return data.exportKey
end

local function Pack(text)
    local ok, packed = pcall(C_EncodingUtil.CompressString, text, Enum.CompressionMethod.Zlib,
        Enum.CompressionLevel.OptimizeForSize)
    return ok and type(packed) == "string" and packed or nil
end

-- One source, "@key|stamp|length" and its text: lengths, as the extras are binary
local function Section(key, stamp, text)
    return ("@%s|%d|%d\n%s\n"):format(key, stamp, #text, text)
end

-- Ours the sharing text leaves out: every recipe windows showed, the lists they showed, loot counts as kept (skins and
-- empty corpses too) and sources by name. Not gathering by name: those names may be players' from before 1.9.0. Never
-- characters, bags, favourites or settings
local function Extras()
    local sources = {}
    for item, s in pairs(CS.data.sources) do
        local copy = {}
        for kind, list in pairs(s) do
            if kind ~= "gather" then copy[kind] = list end
        end
        if next(copy) then sources[item] = copy end
    end
    local ok, cbor = pcall(C_EncodingUtil.SerializeCBOR, { recipes = CS.data.recipes, verified = CS.data.verified,
        counts = CS.data.counts, sources = sources })
    return ok and type(cbor) == "string" and cbor or nil
end

-- Other players' data the installed release's bake didn't read, most wanted first: Craftseeker players it never read,
-- newer copies of ones it did, other loot addon players, then Drop Tables installs, whose own database is public
local function Others()
    local list, read = {}, CS.BUILTIN_COPIES_READ or {}
    for _, key in ipairs(private.Sources()) do
        local kind, id = key:sub(1, 1), key:sub(3)
        local stamp, rank = private.HeldStamp(key), nil
        if kind == "c" or kind == "l" then
            if stamp > (read[id] or -1) then rank = read[id] and 2 or 1 end
        elseif kind == "f" then
            if CS.data.bridges.fdSaved[id] and stamp > CS:BakedRev(id) then rank = 3 end
        elseif kind == "t" then
            rank = 4
        end
        if rank then list[#list + 1] = { key = key, stamp = stamp, rank = rank } end
    end
    table.sort(list, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        if a.stamp ~= b.stamp then return a.stamp > b.stamp end
        return a.key < b.key
    end)
    return list
end

-- The code and what it holds, built in frames; done(result) or done(nil, why)
local function Build(pause, done)
    -- the zlib data the code may hold: Base64 makes 4 characters of 3 bytes, and the key follows a dot
    local MAX_PACKED = math.floor((Export.MAX_CODE - #PREFIX - 33) / 4) * 3
    local data, install = CS.data, CS.data.install
    local stamp = data.countsStamp or 0
    local head = table.concat({ "CSX", FORMAT, install, stamp, C_AddOns.GetAddOnMetadata("Craftseeker", "Version") or "?",
        GetLocale(), GetCurrentRegion() or 0, GetServerTime() }, "|") .. "\n"
    local result = { others = 0, left = 0 }
    -- ours whole; past the room, the cap cuts what sharing cuts first
    local cap, own, packed = private.RELAY_MAX_TEXT, nil, nil
    for _ = 1, 8 do
        local text = Share:Serialize(cap, pause)
        own = head .. Section("c:" .. install, stamp, text)
        packed = Pack(own)
        if not packed then return done(nil, "This game client can't pack the code.") end
        if #packed <= MAX_PACKED then break end
        cap = math.floor(math.min(cap, #text) * MAX_PACKED / #packed * 0.95)
        result.cut = true
    end
    if #packed > MAX_PACKED then return done(nil, "Your records don't fit in one code.") end
    local body = { own }
    local extras = Extras()
    if extras then
        local with = own .. Section("x:" .. install, stamp, extras)
        local p = Pack(with)
        if p and #p <= MAX_PACKED then body[1], packed, result.extras = with, p, true end
    end
    pause()
    -- the parts packed alone add up to more than packed together, so a guess on them never overfills; a pass with room
    -- left over tries again the ones that didn't fit
    local waiting, size = Others(), #packed
    for _ = 1, 3 do
        local skipped, added = {}, {}
        for i, o in ipairs(waiting) do
            -- a full code takes none: the rest wait without being built
            if MAX_PACKED - size < 256 then
                for j = i, #waiting do skipped[#skipped + 1] = waiting[j] end
                break
            end
            local text = private.RelayText(o.key, pause)
            local section = text and text ~= "" and Section(o.key, o.stamp, text)
            local p = section and Pack(section)
            if p and size + #p <= MAX_PACKED then
                body[#body + 1], size = section, size + #p
                added[#added + 1] = #body
            elseif p then
                skipped[#skipped + 1] = o
            end
            pause()
        end
        local whole = table.concat(body)
        packed = Pack(whole)
        -- only when packing together came out larger than the parts did: drop the last added until it fits
        while packed and #packed > MAX_PACKED and #added > 0 do
            table.remove(body, table.remove(added))
            packed = Pack(table.concat(body))
        end
        if not packed then return done(nil, "This game client can't pack the code.") end
        result.others = result.others + #added
        waiting, size = skipped, #packed
        if #waiting == 0 or MAX_PACKED - size < SLACK then break end
    end
    result.left = #waiting
    local ok, code = pcall(C_EncodingUtil.EncodeBase64, packed)
    if not ok or type(code) ~= "string" then return done(nil, "This game client can't write the code.") end
    result.code = PREFIX .. code .. "." .. Key()
    local counts, vendors = 0, {}
    for _ in pairs(data.counts) do counts = counts + 1 end
    for _, byNpc in pairs(data.prices) do
        for npc in pairs(byNpc) do vendors[npc] = true end
    end
    local nVendors, proven = 0, 0
    for _ in pairs(vendors) do nVendors = nVendors + 1 end
    for _ in pairs(data.proven) do proven = proven + 1 end
    result.creatures, result.vendors, result.proven = counts, nVendors, proven
    done(result)
end
Export.Build = Build

local W, H = 560, 290
local win, building -- building: when the build began; one that died on an error never ends

-- Paste fields hold only what they show: typing puts it back, a click selects all of it
local function Field(parent, width)
    local box = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    box:SetSize(width, 22)
    box:SetAutoFocus(false)
    -- one line on purpose: a long text in a multi-line box stalls the game, one line draws only what shows
    box:SetMaxLetters(0)
    box:SetFontObject("ChatFontNormal")
    box:SetScript("OnTextChanged", function(self, userInput)
        if userInput then
            self:SetText(self.value or "")
            self:HighlightText()
        end
    end)
    box:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)
    box:SetScript("OnMouseUp", function(self) self:HighlightText() end)
    box:SetScript("OnEscapePressed", function() win:Hide() end)
    return box
end

local function Label(parent, text, anchor, y)
    local label = parent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    label:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, y)
    label:SetText(text)
    return label
end

local function Status(text, gold)
    win.Status:SetText(text)
    if gold then win.Status:SetTextColor(1, 0.82, 0) else win.Status:SetTextColor(1, 1, 1) end
end

-- Ctrl+C in a field: addons can't read the clipboard, so the key press is the sign it was copied. Focus stays put, so
-- either box can be copied again
local function Copied(box, then_)
    box:SetScript("OnKeyDown", function(_, key)
        if key == "C" and (IsControlKeyDown() or (IsMetaKeyDown and IsMetaKeyDown())) and box.value then then_() end
    end)
end

local function Create()
    win = CreateFrame("Frame", "CraftseekerExport", UIParent, "PortraitFrameTemplate")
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
    win:SetTitle("Craftseeker")
    win:SetPortraitToAsset("Interface\\Icons\\INV_Letter_15")
    tinsert(UISpecialFrames, "CraftseekerExport")
    -- as for the browser window: the template's X does nothing in combat
    win.CloseButton:SetScript("OnClick", function() win:Hide() end)

    local title = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge2")
    title:SetPoint("TOPLEFT", 66, -30)
    title:SetText("Share your data")
    local intro = win:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    intro:SetPoint("TOPLEFT", 20, -72)
    intro:SetWidth(W - 40)
    intro:SetJustifyH("LEFT")
    intro:SetText("What you record goes into every player's Craftseeker with the next release. Open the page,"
        .. " paste the code there and press Send. No account is needed.")

    local pageLabel = Label(win, "1. Share page", intro, -14)
    win.Page = Field(win, W - 50)
    win.Page:SetPoint("TOPLEFT", pageLabel, "BOTTOMLEFT", 6, -4)
    local codeLabel = Label(win, "2. Your code", win.Page, -12)
    codeLabel:SetPoint("TOPLEFT", win.Page, "BOTTOMLEFT", -6, -12)
    win.Code = Field(win, W - 50)
    win.Code:SetPoint("TOPLEFT", codeLabel, "BOTTOMLEFT", 6, -4)

    win.Holds = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    win.Holds:SetPoint("TOPLEFT", win.Code, "BOTTOMLEFT", -6, -10)
    win.Holds:SetWidth(W - 40)
    win.Holds:SetJustifyH("LEFT")
    win.Holds:SetTextColor(0.7, 0.7, 0.7)
    win.Status = win:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    win.Status:SetPoint("TOPLEFT", win.Holds, "BOTTOMLEFT", 0, -12)
    win.Status:SetWidth(W - 40)
    win.Status:SetJustifyH("LEFT")

    Copied(win.Page, function()
        win.pageCopied = true
        if not win.Code.value then return end
        Status("Link copied. Open it in your browser, then click the code and press Ctrl+C.", true)
    end)
    Copied(win.Code, function()
        CS.data.exportedCounts = Export.Looted()
        Status("Copied. Paste it on the page and press Send. Thank you!", true)
    end)
    -- the code holds data as it was, and a fresh one is cheap: nothing of it stays once closed
    win:SetScript("OnHide", function()
        win.Code.value = nil
        win.Code:SetText("")
    end)
end

-- what the player needs to know, not the counts: whether all of theirs went in, and how many others ride along
local function Holds(r)
    local own = r.cut and "Most of your records" or "Your records"
    if r.others == 0 then return "Holds: " .. own .. "." end
    return ("Holds: %s, and data from %d other %s."):format(own, r.others, r.others == 1 and "player" or "players")
end

function Export:Open()
    if not win then Create() end
    win.Page.value = PAGE
    win.Page:SetText(PAGE)
    win.Code.value = nil
    win.Code:SetText("")
    win.Holds:SetText("")
    win.pageCopied = nil
    win:Show()
    win.Page:SetFocus()
    Status("Packing your data...")
    if building and GetTime() - building < 60 then return end
    building = GetTime()
    CS:InFrames("Export", function(pause)
        Build(pause, function(result, why)
            building = nil
            if not win:IsShown() then return end
            if not result then return Status(why) end
            win.Code.value = result.code
            win.Code:SetText(result.code)
            win.Code:SetCursorPosition(0)
            win.Holds:SetText(Holds(result))
            if win.pageCopied then
                return Status("Link copied. Open it in your browser, then click the code and press Ctrl+C.", true)
            end
            win.Page:SetFocus()
            win.Page:HighlightText()
            Status("The page link is selected: press Ctrl+C, open it in your browser, then come back for the code.")
        end)
    end, true)
end

-- A chat line points to /cs export once enough creatures and gathering sources gave loot since the last code copied:
-- only while resting at an inn or in a city, out of combat, and at most once an hour
local REMIND_AFTER, REMIND_DELAY, REMIND_GAP = 25, 30, 3600

-- corpses of a creature the code carries, as our counts go out: skinned ones out, and empty ones only where they count
local function Carried(npc, c)
    local opened = CS.LootedCorpses(c.opened or 0, c.items)
    return opened > 0 and (c.items or CS:CountsEmpty(npc)) and opened or 0
end

-- tries of a gathering source the code carries: those that gave something
local function Tried(e)
    return (e.k or 0) > 0 and e.i and next(e.i) and e.k or 0
end

-- what the code carried, kept when it is copied: corpses by creature, and tries by gathering kind and source
function Export.Looted()
    local looted = {}
    for npc, c in pairs(CS.data.counts) do looted[npc] = Carried(npc, c) end
    for kind, book in pairs(CS.data.gather) do
        local tries = {}
        for id, e in pairs(book) do tries[id] = Tried(e) end
        looted[kind] = tries
    end
    return looted
end

-- creatures and gathering sources with loot since then, new to us or again; a creature looted and skinned counts once
function Export.NewLoot()
    local was, new, n = CS.data.exportedCounts or {}, {}, 0
    for npc, c in pairs(CS.data.counts) do
        if Carried(npc, c) > (was[npc] or 0) then new[npc] = true end
    end
    for kind, book in pairs(CS.data.gather) do
        local before = type(was[kind]) == "table" and was[kind] or {}
        for id, e in pairs(book) do
            if Tried(e) > (before[id] or 0) then new[kind == "k" and id or kind .. id] = true end
        end
    end
    for _ in pairs(new) do n = n + 1 end
    return n
end

local reminder = CreateFrame("Frame")
function Export.Remind()
    reminder:UnregisterEvent("PLAYER_REGEN_ENABLED")
    local data = CS.data
    if Export.said or not data.settings.exportReminder then return end
    if not IsResting() or time() - (data.exportRemindedAt or 0) < REMIND_GAP then return end
    local new = Export.NewLoot()
    if new < REMIND_AFTER then return end
    if InCombatLockdown() then return reminder:RegisterEvent("PLAYER_REGEN_ENABLED") end
    Export.said, data.exportRemindedAt = true, time()
    -- Blizzard's link blue and the gold /cs help gives commands; orange is the name's alone. A no-break space keeps
    -- the link on one line
    CS:Print(("|cffffffffNew loot from %d creatures and gathering spots isn't shared yet. |r"
        .. "|cff66bbff|Hcraftseeker:export|h[Share\194\160it]|h|r|cffffffff or type |r|cffffd100/cs export|r"
        .. "|cffffffff, so every player gets it in the next release.|r"):format(new))
end
-- chat's links of a type no one registered go to the item tooltip, which can't show this one
LinkUtil.RegisterLinkHandler("craftseeker", function() Export:Open() end)
reminder:RegisterEvent("PLAYER_ENTERING_WORLD")
reminder:RegisterEvent("PLAYER_UPDATE_RESTING")
reminder:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_ENTERING_WORLD" then
        C_Timer.After(REMIND_DELAY, Export.Remind)
    elseif event == "PLAYER_UPDATE_RESTING" then
        if IsResting() then Export.Remind() end
    else
        Export.Remind()
    end
end)
