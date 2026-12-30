-- Craftseeker: /cs profiler wraps the addon's methods while running and shows time and memory per function in a window
local _, CS = ...

local Profiler = { active = false, stats = {}, depth = 0, childMs = {}, childKB = {}, originals = {}, hitches = {},
    labels = {}, tallies = {}, notes = {}, picks = {} }
CS.Profiler = Profiler

local HITCH_MS = 25  -- a frame this long is logged with what Craftseeker did in it
local BUSY_MS = 16   -- Craftseeker alone taking a 60 fps frame's whole budget
local HITCH_MAX = 15
local TOP = 12
local RUNS = 10     -- finished runs kept in SavedVariables, to compare two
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
-- and a page's prices read ahead: wrapped, they showed 42 ms of work in a 19 ms frame
SKIP.ReadPricesAhead = true
-- and the bestiary's search for its creatures
SKIP.CreaturesGiving = true
-- Two tiny ones login calls half a million times: measured, its creature lists took twice as long
SKIP.LootedCorpses, SKIP.IsCountedItem = true, true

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
        frame.loading = Profiler.fromLogin and not CS.loadingMs or Profiler.pausedAt ~= nil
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
-- Listed, and then returned, when it was long, or when Craftseeker alone took a frame's budget: so the frame Stop ends
-- shows too
local function CloseFrame(f, length)
    if f.done then return end
    f.done = true
    if f.loading then
        if Profiler.screens > 0 then
            Profiler.screenMs, Profiler.screenKB = Profiler.screenMs + f.ms, Profiler.screenKB + f.kb
        end
        return
    end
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
    local hitch = { at = f.at - Profiler.startedAt, frame = length, ms = f.ms, kb = f.kb, grown = frame.mem - f.mem,
        top = #parts > 0 and table.concat(parts, ", ") or "nothing",
        from = root and ("%s %.1f ms"):format(root, rootMs) or nil, page = Profiler.Page and Profiler.Page(), stage = f.stage }
    KeepHitch(hitch)
    return hitch
end

-- The game's own count for the tick that just ended: its whole length, all addons' part, the busiest three
local function GameReading()
    if not C_AddOnProfiler.IsEnabled() then return end
    local last, top = Enum.AddOnProfilerMetric.LastTime, {}
    for _, r in ipairs(C_AddOnProfiler.GetTopKAddOnsForMetric(last, 3)) do
        if r.metricValue >= 0.1 then top[#top + 1] = ("%s %.1f ms"):format(r.addOnName, r.metricValue) end
    end
    return { tick = C_AddOnProfiler.GetApplicationMetric(last), ms = C_AddOnProfiler.GetOverallMetric(last),
        top = table.concat(top, ", ") }
end

-- The reading is that frame's when its tick is as long; it can also come a frame late, so one that isn't waits for the next
local late
local function Off(hitch) return math.abs(hitch.game.tick - hitch.frame) end
local function Unsure(hitch) return Off(hitch) > math.max(2, hitch.frame * 0.1) end

local function AddReading(hitch)
    if not (hitch or late) then return end
    local game = GameReading()
    if late and game and math.abs(game.tick - late.frame) < Off(late) then late.game = game end
    late = nil
    if hitch and hitch.frame and game then
        hitch.game = game
        if Unsure(hitch) then late = hitch end
    end
end

-- elapsed is the length of the frame before this one, so it belongs to the work done then
local ticker = CreateFrame("Frame")
ticker:Hide()
ticker:SetScript("OnUpdate", function(_, elapsed)
    Profiler.depth = 0
    CurrentFrame()
    AddReading(CloseFrame(before, elapsed * 1000))
end)

-- A loading screen while measuring, login's own apart: its frames and seconds don't count, its work shows in the tables.
-- GetTime stands still behind it, so its length comes from the other clock
local function Pause()
    if Profiler.pausedAt or Profiler.fromLogin and not CS.loadingMs then return end
    CurrentFrame().loading = true
    Profiler.pausedAt, Profiler.pausedFrom, Profiler.screens = GetTime(), GetTimePreciseSec(), Profiler.screens + 1
end

local function Resume()
    if not Profiler.pausedAt then return end
    CurrentFrame() -- the frame that ends it is its last
    local seconds = GetTimePreciseSec() - Profiler.pausedFrom
    Profiler.pausedAt, Profiler.startedAt = nil, Profiler.startedAt + seconds
    Profiler.screenSeconds = Profiler.screenSeconds + seconds
end

local screens = CreateFrame("Frame")
screens:SetScript("OnEvent", function(_, event)
    if event == "LOADING_SCREEN_ENABLED" then Pause() else Resume() end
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
    self.screens, self.screenSeconds, self.screenMs, self.screenKB, self.pausedAt = 0, 0, 0, 0, nil
    self.startedAt, self.stoppedAt, self.leaving, late = GetTime(), nil, nil, nil
    self.memAtStart, self.memAtStop = AddonMemory(), nil
    -- this frame holds the stall, and the one before ran unmeasured: neither counts
    CurrentFrame().done, before.done = true, true
    self.active = true
    ticker:Show()
    screens:RegisterEvent("LOADING_SCREEN_ENABLED")
    screens:RegisterEvent("LOADING_SCREEN_DISABLED")
    -- a reload or logout keeps the run too; called before the settings lose their default values, which the report reads
    CS.db.RegisterCallback(self, "OnDatabaseShutdown", function() self:Stop(true) end)
end

-- leaving: the interface goes away, so no cleanup or memory reading to make that longer
function Profiler:Stop(leaving)
    if not self.active then return end
    self.active, self.stoppedAt, self.leaving = false, self.pausedAt or GetTime(), leaving
    ticker:Hide()
    screens:UnregisterAllEvents()
    for i = #self.originals, 1, -1 do
        local t, key, fn, wrapped = unpack(self.originals[i])
        if t[key] == wrapped then t[key] = fn end
    end
    wipe(self.originals)
    -- the frame before may still wait for its length; this one has none yet
    CurrentFrame()
    AddReading(CloseFrame(before, GetTickTime() * 1000))
    CloseFrame(frame)
    self.pausedAt = nil
    if leaving then return self:SaveRun() end
    local full = AddonMemory()
    collectgarbage("collect")
    self.memAtStop = AddonMemory()
    self.cleared = math.max(full - self.memAtStop, 0)
    self:SaveRun()
    self:Refresh()
end

-- The game's count leaves out what a click runs: a page that took Craftseeker 205 ms showed 0.3 for all addons
local function Clicked(h) return h.game.ms + 1 < h.ms end

-- All addons' part of a slow frame and the busiest of them, by the game's count
local function GameText(h)
    if not h.game then return "unknown" end
    return ("%.1f ms%s%s%s"):format(h.game.ms, Clicked(h) and " besides the click" or "", h.game.top ~= "" and (" (%s)"):format(h.game.top) or "",
        Unsure(h) and (", unsure: the game's count is of a %.0f ms frame"):format(h.game.tick) or "")
end

-- The measured numbers, for the window and the saved report
function Profiler:Summary()
    local seconds = math.max((self.stoppedAt or self.pausedAt or GetTime()) - (self.startedAt or GetTime()), 0.001)
    local list, totalKB = {}, 0
    for _, s in pairs(self.stats) do
        list[#list + 1] = s
        totalKB = totalKB + s.kb
    end
    local frames = self.frames or 0
    totalKB = math.max(totalKB - (self.screenKB or 0), 0)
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
    return ("Ready after the loading screen%s: warm-up %s, compendium index %s, bestiary list %s, window frames %s"):format(
        ready.loading and "" or " (its end not seen; from Craftseeker's load)", When(ready.warmUp), When(ready.index),
        When(ready.bestiary), When(ready.window))
end

local function Version()
    return C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata("Craftseeker", "Version") or "?"
end

local function DataLine()
    local function Count(t)
        local n = 0
        for _ in pairs(t or {}) do n = n + 1 end
        return n
    end
    local data = CS.data
    return ("%d recipes, %d other users, %d other loot addon peers, %d Drop Tables creatures, %d creatures seen"):format(
        Count(CS.recipes), Count(data.peers), Count(data.bridges.fdSaved), Count(data.bridges.dt), Count(data.npcs))
end

-- What the player set that changes how much work a page is
local SWITCHES = { { "zoneOnly", "this zone only" }, { "nearLevel", "creatures near your level" },
    { "opposite", "opposite faction" }, { "unconfirmed", "unconfirmed recipes" }, { "others", "other professions" },
    { "tooltip", "tooltip line" }, { "share", "sharing" }, { "reopen", "reopen where left" }, { "debug", "debug messages" },
    { "models", "3D models" } }
local function SettingsLine()
    local settings = CS.data.settings
    local function List(parts)
        table.sort(parts)
        return #parts > 0 and table.concat(parts, ", ") or "none"
    end
    local sorts, on, filters = {}, {}, {}
    for key, pick in pairs(settings.sorts) do
        sorts[#sorts + 1] = ("%s by column %d%s"):format(key, pick[1], pick[2] and " reversed" or "")
    end
    if settings.bstSort then sorts[#sorts + 1] = "bestiary by " .. settings.bstSort end
    for _, switch in ipairs(SWITCHES) do
        if settings[switch[1]] then on[#on + 1] = switch[2] end
    end
    for key in pairs(settings.filters) do filters[#filters + 1] = tostring(key) end
    for _, name in ipairs(CS:BestiaryFilters()) do filters[#filters + 1] = "bestiary " .. name end
    return ("sorted tables: %s; switched on: %s; filters: %s"):format(List(sorts), List(on), List(filters))
end

-- The run as plain text lines, kept with it
function Profiler:ReportLines()
    local s = self:Summary()
    local lines = {
        ("Craftseeker profile %s, %.0f s, %d frames%s"):format(date("%Y-%m-%d %H:%M"), s.seconds, s.frames,
            self.fromLogin and ", measured from the reload or login" or ""),
        ("Version %s, client %s"):format(Version(), (GetBuildInfo())),
        "Data: " .. DataLine(),
        "Settings: " .. SettingsLine(),
        self.leaving and ("Addon memory %.1f MB at start without garbage; a reload or logout ended it, so none was read then")
            :format(self.memAtStart) or
        self.memAtStop and ("Addon memory without garbage: %.1f MB at start, %.1f MB at stop; stop cleared %.1f MB of garbage")
            :format(self.memAtStart, self.memAtStop, self.cleared)
            or ("Addon memory %.1f MB at start without garbage, %.1f MB now with it"):format(self.memAtStart or 0, AddonMemory()),
        ("Craftseeker Lua avg %.3f ms/frame, peak %.1f ms, %d frames over %d ms; allocated %.1f MB, %.0f KB/s"):format(
            s.avg, s.peak, s.busy, BUSY_MS, s.totalKB / 1024, s.totalKB / s.seconds),
    }
    if (self.screens or 0) > 0 then
        lines[#lines + 1] = ("Loading screens left out: %d, %.1f s, with %.1f ms of Craftseeker work"):format(self.screens,
            self.screenSeconds, self.screenMs)
    end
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
    if #self.hitches > 0 then
        lines[#lines + 1] = "All addons' time is the game's count: it leaves out clicks, and puts shared library work under the addon that loaded"
            .. " the library first"
    end
    for _, h in ipairs(self.hitches) do
        lines[#lines + 1] = ("- at %.1f s: %s, Craftseeker %.1f ms and %.0f KB, all addons %s, memory %s;%s%s%s Craftseeker ran: %s"):format(
            h.at, h.frame and ("frame %.0f ms"):format(h.frame) or "frame length unknown", h.ms, h.kb, GameText(h), h.grown < 0 and ("gc freed " .. math.floor(-h.grown) .. " KB")
            or ("+" .. math.floor(h.grown) .. " KB"), h.from and (" started by " .. h.from .. ";") or "",
            h.page and (" window on " .. h.page .. ";") or "", h.stage and (" warm-up at " .. h.stage .. ";") or "", h.top)
    end
    return lines
end

-- Runs --------------------------------------------------------------------------

local LISTED_MS = 1 -- parts with less own time in a run aren't kept with it

-- The run just ended, first in the list: its report, and the numbers two runs are compared by
function Profiler:SaveRun()
    local s = self:Summary()
    local run = { at = date("%Y-%m-%d %H:%M"), version = Version(), client = (GetBuildInfo()), login = self.fromLogin,
        seconds = s.seconds, avg = s.avg, peak = s.peak, busy = s.busy * 60 / s.seconds, kb = s.totalKB / s.seconds,
        memStart = self.memAtStart, memStop = self.memAtStop, data = DataLine(), settings = SettingsLine(), parts = {},
        lines = self:ReportLines() }
    for _, part in ipairs(s.list) do
        if part.self >= LISTED_MS then run.parts[part.label] = part.self * 60 / s.seconds end
    end
    local runs = CS.data.profileRuns or {}
    CS.data.profileRuns = runs
    table.insert(runs, 1, run)
    while #runs > RUNS do table.remove(runs) end
    wipe(self.picks)
end

-- A click picks a run or lets go of it; a third takes the place of the first
function Profiler:Pick(run)
    local picks = self.picks
    local at = tIndexOf(picks, run)
    if at or #picks == 2 then table.remove(picks, at or 1) end
    if not at then picks[#picks + 1] = run end
    self:Refresh()
end

-- The picked runs, the older first: the list has the newest first
function Profiler:Picked()
    local found = {}
    for _, run in ipairs(CS.data.profileRuns or {}) do
        if tContains(self.picks, run) then table.insert(found, 1, run) end
    end
    return found[1], found[2]
end

local MEASURES = { { "Average a frame", "avg", "%.3f ms" }, { "Slowest frame", "peak", "%.1f ms" },
    { ("Frames over %d ms, a minute"):format(BUSY_MS), "busy", "%.1f" }, { "Garbage a second", "kb", "%.0f KB" },
    { "Memory at start", "memStart", "%.1f MB" }, { "Memory at stop", "memStop", "%.1f MB" } }
local DIFFERS = { { "Version", "version" }, { "Client", "client" }, { "Data", "data" }, { "Settings", "settings" } }

-- { name, first, second, change } a row; fmt is the numbers' own, the change signed
local function Pair(label, a, b, fmt)
    return { label, a and fmt:format(a) or "-", b and fmt:format(b) or "-",
        a and b and (fmt:gsub("^%%", "%%+")):format(b - a) or "" }
end

-- Two runs, the older first: the measures, the parts whose own time changed most with their title, and what else differs
local function Compare(a, b)
    local measures, parts, notes, order = {}, {}, {}, {}
    -- two runs from login hold the same work there, which a minute's share made look heavier in the shorter one
    local whole = a.login and b.login
    local function Of(run, ms) return ms and (whole and ms * run.seconds / 60 or ms) end
    for i, m in ipairs(MEASURES) do measures[i] = Pair(m[1], a[m[2]], b[m[2]], m[3]) end
    for label, ms in pairs(a.parts) do order[#order + 1] = { label, Of(a, ms), Of(b, b.parts[label]) } end
    for label, ms in pairs(b.parts) do
        if not a.parts[label] then order[#order + 1] = { label, nil, Of(b, ms) } end
    end
    local function Change(o) return math.abs((o[3] or 0) - (o[2] or 0)) end
    table.sort(order, function(p, q)
        if Change(p) ~= Change(q) then return Change(p) > Change(q) end
        return p[1] < q[1]
    end)
    for i = 1, math.min(TOP, #order) do
        local o = order[i]
        local row = Pair(o[1], o[2], o[3], "%.1f ms")
        row[4] = ("%+.1f ms"):format((o[3] or 0) - (o[2] or 0))
        parts[i] = row
    end
    for _, d in ipairs(DIFFERS) do
        if a[d[2]] ~= b[d[2]] then notes[#notes + 1] = ("%s: %s, then %s"):format(d[1], a[d[2]], b[d[2]]) end
    end
    if a.login ~= b.login then
        notes[#notes + 1] = ("Only the %s was measured from a reload or login"):format(a.login and "first" or "second")
    end
    if math.max(a.seconds, b.seconds) > 1.2 * math.min(a.seconds, b.seconds) then
        notes[#notes + 1] = ("Length: %.0f s, then %.0f s%s"):format(a.seconds, b.seconds,
            whole and ". Login's work weighs more in the shorter one's averages" or "")
    end
    return measures, parts, notes, whole and "Own time in the whole run that changed most" or "Own time a minute that changed most"
end

local function CompareLines(a, b)
    local measures, parts, notes, title = Compare(a, b)
    local lines = { "Craftseeker profiles compared", ("First: %s, %.0f s"):format(a.at, a.seconds),
        ("Second: %s, %.0f s"):format(b.at, b.seconds) }
    for _, note in ipairs(notes) do lines[#lines + 1] = "Differs - " .. note end
    local function Rows(list)
        for _, r in ipairs(list) do
            lines[#lines + 1] = ("- %s: %s, then %s%s"):format(r[1], r[2], r[3], r[4] ~= "" and (" (%s)"):format(r[4]) or "")
        end
    end
    Rows(measures)
    lines[#lines + 1] = title .. (" (-: under %d ms in all)"):format(LISTED_MS)
    Rows(parts)
    return lines
end

-- Window ----------------------------------------------------------------------
-- Laid out like the browser's recipe pane: a portrait frame, gold section lines, tables in a scrolling inset

local W, PAD_X, BUTTON_W = 760, 28, 100
local CONTENT_W = W - 2 * PAD_X - 26
local GREY, GOLD = "|cff9d9d9d", "|cffffd100"
local win, content, cursor
local pool, used = { text = {}, lines = {}, runs = {} }, { text = 0, lines = 0, runs = 0 }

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

-- when, the whole frame, Craftseeker's share, every addon's time and memory change, what Craftseeker ran most
local SLOW_COLUMNS = { { 0, 60, "RIGHT" }, { 65, 65, "RIGHT" }, { 135, 85, "RIGHT" }, { 225, 80, "RIGHT" },
    { 310, 100, "RIGHT" }, { 425, CONTENT_W - 425, "LEFT" } }
-- when, version, length, average, slowest, busy frames a minute, garbage a second
local RUN_COLUMNS = { { 6, 130, "LEFT" }, { 140, 100, "LEFT" }, { 240, 70, "RIGHT" }, { 310, 95, "RIGHT" },
    { 405, 85, "RIGHT" }, { 490, 85, "RIGHT" }, { 575, CONTENT_W - 581, "RIGHT" } }
-- measure or part, first, second, change
local COMPARE_COLUMNS = { { 0, 300, "LEFT" }, { 300, 125, "RIGHT" }, { 425, 125, "RIGHT" }, { 550, CONTENT_W - 550, "RIGHT" } }

-- a clickable row under a run's text
local function RunButton(run, picked)
    used.runs = used.runs + 1
    local b = pool.runs[used.runs]
    if not b then
        b = CreateFrame("Button", nil, content)
        b:SetSize(CONTENT_W, 20)
        b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
        b.Picked = b:CreateTexture(nil, "BACKGROUND")
        b.Picked:SetAllPoints()
        b.Picked:SetColorTexture(1, 0.82, 0, 0.2)
        b:SetScript("OnClick", function(self, button)
            if button == "RightButton" then Profiler:ShowReport(true, self.run) else Profiler:Pick(self.run) end
        end)
        pool.runs[used.runs] = b
    end
    b.run = run
    b.Picked:SetShown(picked)
    b:ClearAllPoints()
    b:SetPoint("TOPLEFT", 0, cursor + 4)
    b:Show()
end

function Profiler:RefreshRuns()
    local runs = CS.data.profileRuns or {}
    Line(GREY .. ("The last %d runs. Click two to compare them, right-click one for its report.|r"):format(RUNS))
    if #runs == 0 then return Line("No runs yet") end
    Row({ "When", "Version", "Length", "Average", "Slowest", "Busy/min", "Garbage/s" }, "GameFontDisable", RUN_COLUMNS)
    local a, b = self:Picked()
    for _, run in ipairs(runs) do
        RunButton(run, run == a or run == b)
        Row({ run.at, run.version, ("%.0f s"):format(run.seconds), ("%.3f ms"):format(run.avg), ("%.1f ms"):format(run.peak),
            ("%.1f"):format(run.busy), ("%.0f KB"):format(run.kb) }, nil, RUN_COLUMNS)
    end
    if not b then return a and Line(GREY .. "Click a second run to compare them.|r") end
    local measures, parts, notes, title = Compare(a, b)
    Section("Compared")
    for _, note in ipairs(notes) do Line(GOLD .. "Differs|r  " .. note) end
    Row({ "", a.at, b.at, "Change" }, "GameFontDisable", COMPARE_COLUMNS)
    for _, r in ipairs(measures) do Row(r, nil, COMPARE_COLUMNS) end
    Section(title)
    for _, r in ipairs(parts) do Row(r, nil, COMPARE_COLUMNS) end
    if #parts == 0 then Line(GREY .. "Nothing took a millisecond in either|r") end
end

-- the buttons, in the report too: On reload is pressed there as well
local function Buttons()
    local self = Profiler
    win.Toggle:SetText(self.active and "Stop" or self.startedAt and "Start again" or "Start")
    win.HideButton:SetShown(self.active)
    win.LoginButton:SetShown(not self.active)
    win.LoginButton:SetText(CS.data.settings.profileAtLogin and "Not on reload" or "On reload")
    win.RunsButton:SetText(self.page == "runs" and "This run" or "Runs")
end

-- ticking: once a second while measuring; the runs' page doesn't change then, and its rows stay under the mouse
function Profiler:Refresh(ticking)
    if not (win and win:IsShown()) then return end
    Buttons()
    if win.Copy:IsShown() or ticking and self.page == "runs" then return end
    for kind, list in pairs(pool) do
        for _, w in ipairs(list) do w:Hide() end
        used[kind] = 0
    end
    cursor = -4
    local s = self:Summary()
    local armed = CS.data.settings.profileAtLogin
    win.Status:SetText(self.active and ("Measuring for %d s"):format(s.seconds)
        or armed and "Starts at the next /reload or login" or (self.startedAt and "Stopped" or "Not started"))

    if self.page == "runs" then
        self:RefreshRuns()
        content:SetHeight(-cursor + 10)
        return
    end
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
        Row({ "At", "Frame", "Craftseeker", "All addons", "Memory", "Craftseeker ran" }, "GameFontDisable", SLOW_COLUMNS)
    end
    for _, h in ipairs(self.hitches) do
        Row({ ("%.1f s"):format(h.at), h.frame and ("%.0f ms"):format(h.frame) or "unknown", ("%.1f ms"):format(h.ms),
            h.game and ("%.1f ms"):format(h.game.ms + (Clicked(h) and h.ms or 0)) or "unknown", h.grown < 0 and ("%d KB freed"):format(math.floor(-h.grown)) or ("+%d KB"):format(math.floor(h.grown)),
            h.from and ("from %s: %s"):format(h.from, h.top) or h.game and h.game.top ~= "" and "nothing; busiest " .. h.game.top
                or h.top }, nil, SLOW_COLUMNS)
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

    local runs = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
    runs:SetSize(BUTTON_W, 22)
    runs:SetPoint("RIGHT", report, "LEFT", -12 - BUTTON_W, 0) -- past Hide and On reload, which share a place
    runs:SetScript("OnClick", function()
        if win.minimized then win.Size:Maximize() end
        Profiler.page = Profiler.page ~= "runs" and "runs" or nil
        Profiler:ShowReport(false)
    end)
    win.RunsButton = runs
    ButtonTip(runs, function()
        return Profiler.page == "runs" and "Back to this run's tables" or "The last runs, to compare two"
    end)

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
    title:SetPoint("RIGHT", runs, "LEFT", -12, 0)
    title:SetJustifyH("LEFT")
    title:SetWordWrap(false)
    title:SetText("Time and memory")
    win.Heading = title
    win.Status = win:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    win.Status:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -3)
    win.Status:SetPoint("RIGHT", runs, "LEFT", -12, 0)
    win.Status:SetJustifyH("LEFT")
    win.Status:SetWordWrap(false)
    win.Status:SetTextColor(0.7, 0.7, 0.7)

    -- live numbers while measuring, once a second; Escape and Hide only hide the window, so a stray Escape stops nothing
    local elapsed = 0
    win:SetScript("OnUpdate", function(_, dt)
        elapsed = elapsed + dt
        if elapsed >= 1 and Profiler.active then
            elapsed = 0
            Profiler:Refresh(true)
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

-- The report to copy and paste, or back to the stats; run: a kept one's
function Profiler:ShowReport(on, run)
    win.Copy:SetShown(on)
    win.CopyBar:SetShown(on)
    win.Stats:SetShown(not on)
    win.StatsBar:SetShown(not on)
    win.ReportButton:SetText(on and "Back" or "Report")
    if not on then
        win.CopyBox:ClearFocus()
        return self:Refresh()
    end
    -- on the runs' page the two compared or the one picked; nothing measured since the last /reload: the last run
    local a, b
    if self.page == "runs" and not run then a, b = self:Picked() end
    run = run or a or (self.page == "runs" or not self.startedAt) and (CS.data.profileRuns or {})[1]
    local lines = b and CompareLines(a, b) or run and run.lines or self:ReportLines()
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
    self.page = nil
    win:Show()
    self:ShowReport(false)
end

function Profiler:Toggle()
    if self.active then self:Stop() else self:Start() end
    self.page = nil
    -- Stop or Start from the report goes back to the tables
    if win and win.Copy:IsShown() then self:ShowReport(false) end
    self:Refresh()
end
