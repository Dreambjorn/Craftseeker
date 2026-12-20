-- Craftseeker: /cs profiler wraps the addon's methods while running and shows time and memory per function in a window
local _, CS = ...

local Profiler = { active = false, stats = {}, depth = 0, childMs = {}, childKB = {}, originals = {}, hitches = {},
    labels = {}, tallies = {}, notes = {} }
CS.Profiler = Profiler

local HITCH_MS = 25  -- a frame this long is logged with what Craftseeker did in it
local BUSY_MS = 16   -- Craftseeker alone taking a 60 fps frame's whole budget
local HITCH_MAX = 15
local TOP = 12
-- Library methods embedded in the addon and its modules; wrapping them would only add noise
local SKIP = { NewModule = true, GetModule = true, GetName = true, Enable = true, Disable = true, EnableModule = true,
    DisableModule = true, SetDefaultModuleLibraries = true, SetDefaultModuleState = true, SetDefaultModulePrototype = true,
    SetEnabledState = true, IterateModules = true, IterateEmbeds = true, IsEnabled = true, Print = true, Printf = true,
    RegisterEvent = true, UnregisterEvent = true, RegisterMessage = true, UnregisterMessage = true, SendMessage = true,
    UnregisterAllEvents = true, UnregisterAllMessages = true, RegisterBucketEvent = true, RegisterBucketMessage = true,
    UnregisterBucket = true, UnregisterAllBuckets = true, ScheduleTimer = true, ScheduleRepeatingTimer = true,
    CancelTimer = true, CancelAllTimers = true, TimeLeft = true, RegisterChatCommand = true, UnregisterChatCommand = true,
    GetArgs = true, Profile = true, IsSecret = true }
-- Methods that pause the warm-up mid-call: wrapped, the frames between would count as their work
SKIP.WarmFinds, SKIP.ReadFinds, SKIP.WarmTrainers, SKIP.WarmNames = true, true, true, true
-- and the relay build's: they show under "Relay build", or under the sender that called them whole
SKIP.Serialize, SKIP.OwnMisses = true, true
-- and those that make room for a received copy: wrapped, one showed 19 ms of work in a 9 ms frame
SKIP.Compacted, SKIP.Precompact = true, true
-- and the walk ahead over the copies' proofs: wrapped, it showed 145 ms of work in a 26 ms frame
SKIP.TallyProofsAhead = true
SKIP.ReadBoughtWith = true
SKIP.ReadSeenParts = true
-- and the index's read of every copy: wrapped, it showed 116 ms of work in a 17 ms frame
SKIP.ReadHolders = true

-- This frame's work and the last one's: { at, ms, kb, self = { [label] = ms }, roots = { [outermost label] = ms },
-- mem = all addons' KB as it began, done }.
-- GetTime changes once a frame (Warcraft Wiki, API_GetTime), so it tells them apart
local frame, before = { self = {}, roots = {} }, { self = {}, roots = {} }

local function CurrentFrame()
    local now = GetTime()
    if frame.at ~= now then
        frame, before = before, frame
        frame.at, frame.ms, frame.kb, frame.mem, frame.done = now, 0, 0, collectgarbage("count"), false
        frame.stage = nil
        -- measured from login: the loading screen's one long frame has its own report line
        frame.loading = Profiler.fromLogin and not CS.loadingMs
        wipe(frame.self)
        wipe(frame.roots)
    end
    return frame
end

local function Finish(label, start, mem, ...)
    local ms = debugprofilestop() - start
    -- a garbage collection step inside the call shrinks memory; its allocation is then unknown and counted as none.
    -- Lua runs those steps in whatever allocates, so a slow call may be the collector's time, not ours
    local grown = collectgarbage("count") - mem
    local kb = math.max(grown, 0)
    local depth = Profiler.depth
    if depth > 0 then
        local selfMs, selfKB = ms - Profiler.childMs[depth], math.max(kb - Profiler.childKB[depth], 0)
        Profiler.depth = depth - 1
        if depth > 1 then
            Profiler.childMs[depth - 1] = Profiler.childMs[depth - 1] + ms
            Profiler.childKB[depth - 1] = Profiler.childKB[depth - 1] + kb
        else
            frame.ms, frame.kb = frame.ms + ms, frame.kb + kb
            frame.roots[label] = (frame.roots[label] or 0) + ms
        end
        local s = Profiler.stats[label]
        if not s then
            s = { label = label, calls = 0, ms = 0, self = 0, peak = 0, kb = 0 }
            Profiler.stats[label] = s
        end
        s.calls, s.ms, s.self, s.kb = s.calls + 1, s.ms + ms, s.self + selfMs, s.kb + selfKB
        if ms > s.peak then s.peak, s.peakGC = ms, grown < 0 end
        frame.self[label] = (frame.self[label] or 0) + selfMs
    end
    return ...
end

local function Wrap(label, fn)
    return function(...)
        if not Profiler.active then return fn(...) end
        CurrentFrame()
        local depth = Profiler.depth + 1
        Profiler.depth, Profiler.childMs[depth], Profiler.childKB[depth] = depth, 0, 0
        Profiler.labels[depth] = label
        return Finish(label, debugprofilestop(), collectgarbage("count"), fn(...))
    end
end

-- For local functions and hooks the method wrapping can't reach; costs one check per call while stopped
function CS.Profile(label, fn)
    return Wrap(label, fn)
end

-- The warm-up's step this frame: its own time covers unwrapped steps and client calls, which the line then names
function Profiler:Stage(text)
    if self.active and text then CurrentFrame().stage = text end
end

-- Counts a redraw or other repeat under what set it going: the outermost measured call, or "a timer or click" when
-- that is the caller itself, as for a timer's own function
function Profiler:Tally(name, own)
    if not self.active then return end
    local root = self.depth > 0 and self.labels[1] or nil
    if not root or root == own then root = "a timer or click" end
    local t = self.tallies[name]
    if not t then
        t = {}
        self.tallies[name] = t
    end
    t[root] = (t[root] or 0) + 1
end

-- Logs when something happened and why, under the outermost measured call, for a cost that follows it: the first
-- NOTE_MAX, as the ones near login matter
local NOTE_MAX = 10
function Profiler:Note(name, why)
    if not self.active then return end
    local t = self.notes[name] or { n = 0 }
    self.notes[name] = t
    t.n = t.n + 1
    if #t < NOTE_MAX then
        t[#t + 1] = ("%.1f s %s%s"):format(GetTime() - self.startedAt, why,
            self.depth > 0 and (" (" .. self.labels[1] .. ")") or "")
    end
end

local function WrapTable(t, prefix)
    for key, fn in pairs(t) do
        if type(key) == "string" and type(fn) == "function" and not SKIP[key] then
            local wrapped = Wrap(prefix .. key, fn)
            t[key] = wrapped
            Profiler.originals[#Profiler.originals + 1] = { t, key, fn, wrapped }
        end
    end
end

-- The slow frames kept are the ones Craftseeker worked longest in, then the longest, in the order they came
local function KeepHitch(hitch)
    local list = Profiler.hitches
    list[#list + 1] = hitch
    if #list <= HITCH_MAX then return end
    local least = 1
    for i = 2, #list do
        local a, b = list[i], list[least]
        if a.ms < b.ms or (a.ms == b.ms and (a.frame or 0) < (b.frame or 0)) then least = i end
    end
    table.remove(list, least)
end

-- Counts a finished frame once; its length in ms is known only when the next one begins, never for the one Stop ends.
-- Listed when it was long, or when Craftseeker alone took a frame's budget: so the frame Stop ends shows too
local function CloseFrame(f, length)
    if f.done then return end
    f.done = true
    if f.loading then return end
    Profiler.frames = Profiler.frames + 1
    Profiler.frameSum = Profiler.frameSum + f.ms
    if f.ms > Profiler.framePeak then Profiler.framePeak = f.ms end
    if f.ms >= BUSY_MS then Profiler.busy = Profiler.busy + 1 end
    if (not length or length < HITCH_MS) and f.ms < BUSY_MS then return end
    local top = {}
    for label, ms in pairs(f.self) do top[#top + 1] = { label, ms } end
    table.sort(top, function(a, b) return a[2] > b[2] end)
    local parts = {}
    for i = 1, math.min(3, #top) do parts[i] = ("%s %.1f ms"):format(top[i][1], top[i][2]) end
    -- the outermost call that took longest: what set the work off, where the busiest shows only what it spent on
    local root, rootMs = nil, 0
    for label, ms in pairs(f.roots) do
        if ms > rootMs then root, rootMs = label, ms end
    end
    KeepHitch({ at = f.at - Profiler.startedAt, frame = length, ms = f.ms, kb = f.kb, grown = frame.mem - f.mem,
        top = #parts > 0 and table.concat(parts, ", ") or "nothing",
        from = root and ("%s %.1f ms"):format(root, rootMs) or nil, page = Profiler.Page and Profiler.Page(), stage = f.stage })
end

-- elapsed is the length of the frame before this one, so it belongs to the work done then
local ticker = CreateFrame("Frame")
ticker:Hide()
ticker:SetScript("OnUpdate", function(_, elapsed)
    Profiler.depth = 0
    CurrentFrame()
    CloseFrame(before, elapsed * 1000)
end)

local function AddonMemory()
    UpdateAddOnMemoryUsage()
    return GetAddOnMemoryUsage("Craftseeker") / 1024
end

-- Start and Stop clear the garbage, so the two sizes compare; it stalls the game for a moment. fromLogin: started
-- before the work behind the loading screen, which the tables then hold
function Profiler:Start(fromLogin)
    if self.active then return end
    self.fromLogin = fromLogin or false
    collectgarbage("collect")
    WrapTable(CS, "CS:")
    for name, module in CS:IterateModules() do WrapTable(module, name .. ":") end
    wipe(self.stats)
    wipe(self.hitches)
    wipe(self.tallies)
    wipe(self.notes)
    self.frames, self.frameSum, self.framePeak, self.depth, self.busy = 0, 0, 0, 0, 0
    self.startedAt, self.stoppedAt = GetTime(), nil
    self.memAtStart, self.memAtStop = AddonMemory(), nil
    -- this frame holds the stall, and the one before ran unmeasured: neither counts
    CurrentFrame().done, before.done = true, true
    self.active = true
    ticker:Show()
end

function Profiler:Stop()
    if not self.active then return end
    self.active, self.stoppedAt = false, GetTime()
    ticker:Hide()
    for i = #self.originals, 1, -1 do
        local t, key, fn, wrapped = unpack(self.originals[i])
        if t[key] == wrapped then t[key] = fn end
    end
    wipe(self.originals)
    -- the frame before may still wait for its length; this one has none yet
    CurrentFrame()
    CloseFrame(before, GetTickTime() * 1000)
    CloseFrame(frame)
    local full = AddonMemory()
    collectgarbage("collect")
    self.memAtStop = AddonMemory()
    self.cleared = math.max(full - self.memAtStop, 0)
    CS.data.profileReport = self:ReportLines()
    self:Refresh()
end

-- The measured numbers, for the window and the saved report
function Profiler:Summary()
    local seconds = math.max((self.stoppedAt or GetTime()) - (self.startedAt or GetTime()), 0.001)
    local list, totalKB = {}, 0
    for _, s in pairs(self.stats) do
        list[#list + 1] = s
        totalKB = totalKB + s.kb
    end
    local frames = self.frames or 0
    return { seconds = seconds, frames = frames, list = list, totalKB = totalKB,
        avg = frames > 0 and self.frameSum / frames or 0, peak = self.framePeak or 0, busy = self.busy or 0 }
end

-- When the background work was done, from the loading screen's end: what the first seconds of play still carry
function Profiler:ReadyLine()
    local ready = CS.readyAt
    local base = ready.loading or ready.loaded
    local function When(t)
        if not t then return "not yet" end
        if ready.loading and t <= ready.loading then return "behind it" end
        return ("+%.1f s"):format(t - base)
    end
    return ("Ready after the loading screen%s: warm-up %s, compendium index %s, window frames %s"):format(
        ready.loading and "" or " (its end not seen; from Craftseeker's load)", When(ready.warmUp), When(ready.index),
        When(ready.window))
end

-- Plain text lines kept in SavedVariables as profileReport, for reading after a /reload
function Profiler:ReportLines()
    local s = self:Summary()
    local version = C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata("Craftseeker", "Version") or "?"
    local function Count(t)
        local n = 0
        for _ in pairs(t or {}) do n = n + 1 end
        return n
    end
    local data = CS.data
    local lines = {
        ("Craftseeker profile %s, %.0f s, %d frames%s"):format(date("%Y-%m-%d %H:%M"), s.seconds, s.frames,
            self.fromLogin and ", measured from the reload or login" or ""),
        ("Version %s, client %s"):format(version, (GetBuildInfo())),
        ("Data: %d recipes, %d other users, %d other loot addon peers, %d Drop Tables creatures, %d creatures seen"):format(
            Count(CS.recipes), Count(data.peers), Count(data.bridges.fdSaved), Count(data.bridges.dt), Count(data.npcs)),
        self.memAtStop and ("Addon memory without garbage: %.1f MB at start, %.1f MB at stop; stop cleared %.1f MB of garbage")
            :format(self.memAtStart, self.memAtStop, self.cleared)
            or ("Addon memory %.1f MB at start without garbage, %.1f MB now with it"):format(self.memAtStart or 0, AddonMemory()),
        ("Craftseeker Lua avg %.3f ms/frame, peak %.1f ms, %d frames over %d ms; allocated %.1f MB, %.0f KB/s"):format(
            s.avg, s.peak, s.busy, BUSY_MS, s.totalKB / 1024, s.totalKB / s.seconds),
    }
    local loadingMs, ended, there = CS:WarmLoading()
    lines[#lines + 1] = ("Warm-up behind the loading screen: %.0f ms, %s; %s"):format(loadingMs,
        not ended and "still running" or there and "finished there" or "finished after it",
        CS.loadingMs and ("the loading screen lasted %.0f ms after Craftseeker loaded"):format(CS.loadingMs)
            or "the loading screen's end wasn't seen")
    lines[#lines + 1] = self:ReadyLine()
    local clean = CS.loadingClean
    lines[#lines + 1] = clean and ("Garbage cleared behind the loading screen: %.1f MB in %.0f ms"):format(clean.kb / 1024,
        clean.ms) or "Garbage cleared behind the loading screen: not yet"
    lines[#lines + 1] = ("Behind the loading screen: %d frame updates, creature lists %.0f ms"):format(
        CS.loadingUpdates or 0, CS.listsMs or 0)
    for name, t in pairs(self.tallies) do
        local by, n = {}, 0
        for root, count in pairs(t) do
            by[#by + 1] = { root, count }
            n = n + count
        end
        table.sort(by, function(a, b) return a[2] > b[2] end)
        local parts = {}
        for i = 1, math.min(5, #by) do parts[i] = ("%s %d"):format(by[i][1], by[i][2]) end
        lines[#lines + 1] = ("%s %d times, set going by: %s"):format(name, n, table.concat(parts, ", "))
    end
    for name, t in pairs(self.notes) do
        lines[#lines + 1] = ("%s %d times: %s%s"):format(name, t.n, table.concat(t, ", "), t.n > #t and ", ..." or "")
    end
    -- one fact after another, never padded columns: the copy box and chat both use proportional fonts
    local function Rows(title, key)
        lines[#lines + 1] = title
        table.sort(s.list, function(a, b) return a[key] > b[key] end)
        for i = 1, math.min(TOP, #s.list) do
            local r = s.list[i]
            lines[#lines + 1] = ("- %s: %d calls, %.1f ms total, %.1f ms own, slowest %.1f ms%s, %.0f KB"):format(r.label,
                r.calls, r.ms, r.self, r.peak, r.peakGC and " (garbage collected in it)" or "", r.kb)
        end
    end
    Rows("Most time", "self")
    Rows("Most garbage", "kb")
    lines[#lines + 1] = ("Frames of %d ms or more, or with %d ms of Craftseeker work (the %d it worked longest in)"):format(
        HITCH_MS, BUSY_MS, HITCH_MAX)
    for _, h in ipairs(self.hitches) do
        lines[#lines + 1] = ("- at %.1f s: %s, Craftseeker %.1f ms and %.0f KB, all addons %s;%s%s%s busiest: %s"):format(
            h.at, h.frame and ("frame %.0f ms"):format(h.frame) or "frame length unknown", h.ms, h.kb, h.grown < 0 and ("gc freed " .. math.floor(-h.grown) .. " KB")
            or ("+" .. math.floor(h.grown) .. " KB"), h.from and (" started by " .. h.from .. ";") or "",
            h.page and (" window on " .. h.page .. ";") or "", h.stage and (" warm-up at " .. h.stage .. ";") or "", h.top)
    end
    return lines
end

-- Window ----------------------------------------------------------------------
-- Laid out like the browser's recipe pane: a portrait frame, gold section lines, tables in a scrolling inset

local W, PAD_X, BUTTON_W = 760, 28, 100
local CONTENT_W = W - 2 * PAD_X - 26
local GREY, GOLD = "|cff9d9d9d", "|cffffd100"
local win, content, cursor
local pool, used = { text = {}, lines = {} }, { text = 0, lines = 0 }

local function GoldLine(parent)
    local line = CreateFrame("Frame", nil, parent)
    line:SetHeight(2)
    local tex = line:CreateTexture(nil, "ARTWORK")
    tex:SetAtlas("Options_HorizontalDivider")
    tex:SetAllPoints()
    tex:SetVertexColor(NORMAL_FONT_COLOR:GetRGB())
    return line
end

local function Text(x, width, text, font, justify, oneLine)
    used.text = used.text + 1
    local fs = pool.text[used.text]
    if not fs then
        fs = content:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        pool.text[used.text] = fs
    end
    fs:SetFontObject(font or "GameFontHighlight")
    fs:ClearAllPoints()
    fs:SetPoint("TOPLEFT", x, cursor)
    fs:SetWidth(width)
    fs:SetJustifyH(justify or "LEFT")
    -- set before the text: a string first wrapped keeps two lines' height and sits half a line low
    fs:SetWordWrap(not oneLine)
    fs:SetText(text)
    fs:Show()
    return fs
end

local function Line(text, font)
    local fs = Text(0, CONTENT_W, text, font)
    cursor = cursor - fs:GetStringHeight() - 6
end

local function Section(title)
    cursor = cursor - 14
    local fs = Text(0, CONTENT_W, title, "GameFontNormalMed2")
    cursor = cursor - fs:GetStringHeight() - 5
    used.lines = used.lines + 1
    local line = pool.lines[used.lines]
    if not line then
        line = GoldLine(content)
        line:SetWidth(CONTENT_W)
        pool.lines[used.lines] = line
    end
    line:ClearAllPoints()
    line:SetPoint("TOPLEFT", 0, cursor)
    line:Show()
    cursor = cursor - 10
end

-- name, calls, time, slowest, memory
local COLUMNS = { { 0, 300, "LEFT" }, { 300, 80, "RIGHT" }, { 380, 95, "RIGHT" }, { 475, 95, "RIGHT" }, { 570, CONTENT_W - 570, "RIGHT" } }

local function Row(cells, font, columns)
    for i, c in ipairs(columns or COLUMNS) do
        Text(c[1], c[2], cells[i] or "", font, c[3], true)
    end
    cursor = cursor - 20
end

local function Table(list, key)
    table.sort(list, function(a, b) return a[key] > b[key] end)
    Row({ "Part of Craftseeker", "Calls", "Time", "Slowest", "Garbage" }, "GameFontDisable")
    for i = 1, math.min(TOP, #list) do
        local r = list[i]
        Row({ r.label, tostring(r.calls), ("%.1f ms"):format(r.self), ("%.1f ms%s"):format(r.peak, r.peakGC and " gc" or ""),
            ("%.0f KB"):format(r.kb) })
    end
    if #list == 0 then Line(GREY .. "Nothing ran yet|r") end
end

-- From the average and how often Craftseeker alone filled a frame: one slow search or page draws a single spike,
-- which the player asked for and barely sees. Over the first seconds that spike alone would make the average heavy
local VERDICT_AFTER = 15
local function Verdict(avg, busy, seconds)
    if seconds < VERDICT_AFTER then return GREY .. ("No rating yet: it needs %d seconds of measuring|r"):format(VERDICT_AFTER) end
    local perMinute = busy * 60 / math.max(seconds, 60)
    if avg < 0.1 and perMinute <= 2 then return "|cff40ff40Light|r: you won't notice it" end
    if avg < 0.5 and perMinute <= 10 then return GOLD .. "Moderate|r: an occasional busy frame" end
    return "|cffff4040Heavy|r: it may cost frames; the tables show where"
end

-- when, the whole frame, Craftseeker's share, every addon's memory change, what Craftseeker ran most
local SLOW_COLUMNS = { { 0, 60, "RIGHT" }, { 70, 70, "RIGHT" }, { 150, 95, "RIGHT" }, { 255, 110, "RIGHT" },
    { 380, CONTENT_W - 380, "LEFT" } }

-- the buttons, in the report too: On reload is pressed there as well
local function Buttons()
    local self = Profiler
    win.Toggle:SetText(self.active and "Stop" or self.startedAt and "Start again" or "Start")
    win.HideButton:SetShown(self.active)
    win.LoginButton:SetShown(not self.active)
    win.LoginButton:SetText(CS.data.settings.profileAtLogin and "Not on reload" or "On reload")
end

function Profiler:Refresh()
    if not (win and win:IsShown()) then return end
    Buttons()
    if win.Copy:IsShown() then return end
    for kind, list in pairs(pool) do
        for _, w in ipairs(list) do w:Hide() end
        used[kind] = 0
    end
    cursor = -4
    local s = self:Summary()
    local armed = CS.data.settings.profileAtLogin
    win.Status:SetText(self.active and ("Measuring for %d s"):format(s.seconds)
        or armed and "Starts at the next /reload or login" or (self.startedAt and "Stopped" or "Not started"))

    if not self.startedAt then
        Line(GREY .. "Press Start, play and use Craftseeker as usual for a few minutes, then press Stop and Report."
            .. " Start and Stop clear garbage, so the game freezes for a moment.|r")
        content:SetHeight(-cursor + 10)
        return
    elseif self.active then
        Line(GREY .. "Play and use Craftseeker as usual for a few minutes, then press Stop and Report.|r")
    end

    Section("Speed")
    Line(Verdict(s.avg, s.busy, s.seconds))
    Line(("Average |cffffffff%.3f ms|r a frame, slowest |cffffffff%.1f ms|r, |cffffffff%d|r frames over %d ms"):format(
        s.avg, s.peak, s.busy, BUSY_MS))

    Section("Memory")
    -- the game's own memory read walks every addon and stalls a frame, so it isn't repeated each second
    Line(("|cffffffff%.1f MB|r when you started"):format(self.memAtStart)
        .. (self.memAtStop and (", |cffffffff%.1f MB|r when you stopped"):format(self.memAtStop) or "")
        .. GREY .. ", without garbage|r")
    if self.memAtStop then Line(("|cffffffff%.1f MB|r of garbage cleared when you stopped"):format(self.cleared)) end
    Line(("|cffffffff%.0f KB|r of garbage a second while measuring"):format(s.totalKB / s.seconds))

    Section("Most time")
    Table(s.list, "self")
    Section("Most garbage")
    Table(s.list, "kb")

    Section(("Slow frames, %d ms or more, or %d ms of Craftseeker work"):format(HITCH_MS, BUSY_MS))
    if #self.hitches == 0 then
        Line(GREY .. "None|r")
    else
        Row({ "At", "Frame", "Craftseeker", "All addons", "Craftseeker ran" }, "GameFontDisable", SLOW_COLUMNS)
    end
    for _, h in ipairs(self.hitches) do
        Row({ ("%.1f s"):format(h.at), h.frame and ("%.0f ms"):format(h.frame) or "unknown", ("%.1f ms"):format(h.ms),
            h.grown < 0 and ("%d KB freed"):format(math.floor(-h.grown)) or ("+%d KB"):format(math.floor(h.grown)),
            h.from and ("from %s: %s"):format(h.from, h.top) or h.top }, nil, SLOW_COLUMNS)
    end
    content:SetHeight(-cursor + 10)
end

-- One short line under a button; text may be a function, for buttons whose job changes
local function ButtonTip(button, text)
    button:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip_AddHighlightLine(GameTooltip, type(text) == "function" and text() or text)
        GameTooltip:Show()
    end)
    button:SetScript("OnLeave", GameTooltip_Hide)
end

local function Build()
    win = CreateFrame("Frame", "CraftseekerProfiler", UIParent, "PortraitFrameTemplate")
    win:SetSize(W, 560)
    win:SetPoint("CENTER", 60, -20)
    win:SetMovable(true)
    win:EnableMouse(true)
    win:RegisterForDrag("LeftButton")
    win:SetScript("OnDragStart", win.StartMoving)
    win:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        CS.data.settings.profilerAt = { self:GetLeft(), self:GetTop() }
    end)
    local at = CS.data.settings.profilerAt
    if at then
        win:ClearAllPoints()
        win:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", at[1], at[2])
    end
    -- above the browser window, which sits in HIGH
    win:SetFrameStrata("DIALOG")
    win:SetToplevel(true)
    win:SetClampedToScreen(true)
    win:SetTitle("Craftseeker profiler")
    win:SetPortraitToAsset("Interface\\Icons\\INV_Misc_PocketWatch_01")
    tinsert(UISpecialFrames, "CraftseekerProfiler")
    -- as for the browser window: the template's X does nothing in combat. The X alone stops the measuring
    local stopOnHide = false
    win.CloseButton:SetScript("OnClick", function()
        stopOnHide = true
        win:Hide()
    end)

    local toggle = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
    toggle:SetSize(BUTTON_W, 22)
    toggle:SetPoint("TOPRIGHT", -14, -38)
    toggle:SetScript("OnClick", function() Profiler:Toggle() end)
    win.Toggle = toggle
    ButtonTip(toggle, function()
        return Profiler.active and "Stop measuring and save the report" or "Measure from now"
    end)

    local panel = CreateFrame("Frame", nil, win)
    win.Panel = panel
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
    content = CreateFrame("Frame", nil, scroll)
    content:SetSize(CONTENT_W, 1)
    scroll:SetScrollChild(content)
    ScrollUtil.InitScrollFrameWithScrollBar(scroll, bar)
    win.Stats, win.StatsBar = scroll, bar

    -- the report as plain text, selected for Ctrl+C, in place of the stats
    local copy = CreateFrame("ScrollFrame", nil, panel)
    copy:SetPoint("TOPLEFT", PAD_X, -12)
    copy:SetPoint("BOTTOMRIGHT", -24, 8)
    local copyBar = CreateFrame("EventFrame", nil, panel, "MinimalScrollBar")
    copyBar:SetPoint("TOPLEFT", copy, "TOPRIGHT", 6, 0)
    copyBar:SetPoint("BOTTOMLEFT", copy, "BOTTOMRIGHT", 6, 0)
    local box = CreateFrame("EditBox", nil, copy)
    box:SetMultiLine(true)
    box:SetAutoFocus(false)
    box:SetFontObject("GameFontHighlight")
    box:SetWidth(CONTENT_W)
    box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    -- for copying only: any typing, cutting or pasting puts the report back
    box:SetScript("OnTextChanged", function(self, userInput)
        if userInput and self.report then
            self:SetText(self.report)
            self:HighlightText()
        end
    end)
    copy:SetScrollChild(box)
    ScrollUtil.InitScrollFrameWithScrollBar(copy, copyBar)
    copy:Hide()
    copyBar:Hide()
    win.Copy, win.CopyBar, win.CopyBox = copy, copyBar, box

    local report = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
    report:SetSize(BUTTON_W, 22)
    report:SetPoint("RIGHT", toggle, "LEFT", -6, 0)
    report:SetText("Report")
    -- the report needs the panel, so a minimized window opens up first
    report:SetScript("OnClick", function()
        if win.minimized then win.Size:Maximize() end
        Profiler:ShowReport(not win.Copy:IsShown())
    end)
    win.ReportButton = report
    ButtonTip(report, function() return win.Copy:IsShown() and "Back to the tables" or "The report as text, to copy" end)

    -- while measuring only: the window goes, the measuring goes on
    local hide = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
    hide:SetSize(BUTTON_W, 22)
    hide:SetPoint("RIGHT", report, "LEFT", -6, 0)
    hide:SetText("Hide")
    hide:SetScript("OnClick", function() win:Hide() end)
    win.HideButton = hide
    ButtonTip(hide, function() return "Hide the window and keep measuring; Shift-click the minimap button or /cs profiler shows it again" end)

    -- while stopped, in Hide's place: measuring from the next reload or login, the loading screen's work included
    local login = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
    login:SetSize(BUTTON_W, 22)
    login:SetPoint("RIGHT", report, "LEFT", -6, 0)
    login:SetScript("OnClick", function()
        CS.data.settings.profileAtLogin = not CS.data.settings.profileAtLogin or nil
        Profiler:Refresh()
    end)
    win.LoginButton = login
    ButtonTip(login, function()
        return CS.data.settings.profileAtLogin and "Don't start at the next /reload"
            or "Start measuring at the next /reload or login, with this window open"
    end)

    -- the heading stops short of the buttons, so a long status never runs under them
    local title = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge2")
    title:SetPoint("TOPLEFT", 66, -30)
    title:SetPoint("RIGHT", hide, "LEFT", -12, 0)
    title:SetJustifyH("LEFT")
    title:SetWordWrap(false)
    title:SetText("Time and memory")
    win.Heading = title
    win.Status = win:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    win.Status:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -3)
    win.Status:SetPoint("RIGHT", hide, "LEFT", -12, 0)
    win.Status:SetJustifyH("LEFT")
    win.Status:SetWordWrap(false)
    win.Status:SetTextColor(0.7, 0.7, 0.7)

    -- live numbers while measuring, once a second; Escape and Hide only hide the window, so a stray Escape stops nothing
    local elapsed = 0
    win:SetScript("OnUpdate", function(_, dt)
        elapsed = elapsed + dt
        if elapsed >= 1 and Profiler.active then
            elapsed = 0
            Profiler:Refresh()
        end
    end)
    win:SetScript("OnHide", function()
        if stopOnHide then Profiler:Stop() end
        stopOnHide = false
    end)

    -- the title bar's minimize button, as the profession window has; minimized, only the live numbers stay
    local size = CreateFrame("Frame", nil, win, "MaximizeMinimizeButtonFrameTemplate")
    size:SetPoint("RIGHT", win.CloseButton, "LEFT", 0, 0)
    size:SetOnMinimizedCallback(function() Profiler:SetMinimized(true) end)
    size:SetOnMaximizedCallback(function() Profiler:SetMinimized(false) end)
    win.Size = size
end

-- Minimized, the portrait ring's corner art is taller than the window, so the window drops the portrait as the game's
-- frames without one do; the top corners draw over the bottom ones' edges
local MIN_H, CORNER_TOP = 80, 6
local compactBorder
local function FitBorder(on)
    -- the portrait-less corners sit 5 further right; moved back, the title bar stays where it was
    if not compactBorder then
        compactBorder = CopyTable(NineSliceUtil.GetLayout("ButtonFrameTemplateNoPortrait"))
        compactBorder.TopLeftCorner.x, compactBorder.BottomLeftCorner.x = -13, -13
    end
    if on then NineSliceUtil.ApplyLayout(win.NineSlice, compactBorder) else win:SetBorder("PortraitFrameTemplate") end
    win:SetPortraitShown(not on)
    win.NineSlice.TopLeftCorner:SetDrawLayer("OVERLAY", 1)
    win.NineSlice.TopRightCorner:SetDrawLayer("OVERLAY", 1)
    win.Heading:SetPoint("TOPLEFT", on and 18 or 66, -30)
    if not on then return end
    -- the bottom corners' edges would rise above the window: their top is cut off, from the loaded texture's own coords
    for _, corner in ipairs({ win.NineSlice.BottomLeftCorner, win.NineSlice.BottomRightCorner }) do
        local full, h = corner:GetHeight(), MIN_H + 3 - CORNER_TOP
        if full > h then
            local ulx, uly, llx, lly, urx, ury, lrx, lry = corner:GetTexCoord()
            local cut = 1 - h / full
            corner:SetHeight(h)
            corner:SetTexCoord(ulx + (llx - ulx) * cut, uly + (lly - uly) * cut, llx, lly,
                urx + (lrx - urx) * cut, ury + (lry - ury) * cut, lrx, lry)
        end
    end
end

-- The top edge stays put while the window grows or shrinks under it
function Profiler:SetMinimized(on)
    local left, top = win:GetLeft(), win:GetTop()
    win:ClearAllPoints()
    win:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
    CS.data.settings.profilerAt = { left, top }
    win:SetHeight(on and MIN_H or 560)
    FitBorder(on)
    win.minimized = on
    win.Panel:SetShown(not on)
    if on and win.Copy:IsShown() then self:ShowReport(false) end
end

-- The report to copy and paste, or back to the stats
function Profiler:ShowReport(on)
    win.Copy:SetShown(on)
    win.CopyBar:SetShown(on)
    win.Stats:SetShown(not on)
    win.StatsBar:SetShown(not on)
    win.ReportButton:SetText(on and "Back" or "Report")
    if not on then
        win.CopyBox:ClearFocus()
        return self:Refresh()
    end
    -- nothing measured since the last /reload: the saved report
    local lines = not self.startedAt and CS.data.profileReport or self:ReportLines()
    win.CopyBox.report = table.concat(lines, "\n")
    win.CopyBox:SetText(win.CopyBox.report)
    win.CopyBox:SetHeight(#lines * 30 + 20) -- long lines wrap, so room for two each
    win.CopyBox:SetFocus()
    win.CopyBox:HighlightText()
    win.Status:SetText("Ctrl+C copies it, all selected")
end

-- /cs profiler: the window; measuring waits for Start
function Profiler:Open()
    if not win then Build() end
    win:Show()
    self:ShowReport(false)
end

function Profiler:Toggle()
    if self.active then self:Stop() else self:Start() end
    -- Stop or Start from the report goes back to the tables
    if win and win.Copy:IsShown() then self:ShowReport(false) end
    self:Refresh()
end
