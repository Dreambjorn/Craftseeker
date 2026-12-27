-- Craftseeker: addon-message helpers for our own sharing and for reading other loot addons' counts
local _, CS = ...

local RESULT = Enum.SendAddonMessageResult or {}
-- Sending -------------------------------------------------------------------
-- Everything goes through ChatThrottleLib, which shares one bandwidth budget with every addon using it, so Craftseeker
-- never crowds out a raid or meter addon. Messages wait out combat lockdown and boss fights, and a whisper the client
-- refuses outright to "First Last" gets one more try as "First-Last".
local CTL = ChatThrottleLib
local THROTTLED = RESULT.AddonMessageThrottle or 3
local TARGET_OFFLINE = RESULT.TargetOffline
local LOCKED = RESULT.AddOnMessageLockdown
local CHANNEL_FULL = RESULT.ChannelThrottle -- ChatThrottleLib retries only the prefix throttle
local channelFullAt = -60
local HELD_MAX = 1200  -- messages a boss fight may hold back: one source has up to 1000, and no new one starts then
local LOCKED_TRIES = 5 -- times a message the game refused in lockdown is held again
local held, flushing = {}, false
local Transmit
-- A channel's own limit is unpublished: past it the game refuses messages there. As ChatThrottleLib does with a refused
-- prefix, only that channel waits, the refused message first in line and requests before data. Each refusal doubles
-- the wait, jittered as players refused together would retry together, and each message sent shortens it
local CHANNEL_GAP_MAX, CHANNEL_GAP_STEP, CHANNEL_CALM, CHANNEL_REQUESTS = 8, 0.1, 60, 100
local channels = {} -- [channel name] = { gap, fullAt, timer, high = requests, low = data }, once one was refused

-- Whispers the server answers with "No player named ...": offline, or the other faction, which a shared channel also
-- holds and nothing tells apart beforehand. We whisper, hide that line for our own
-- whispers only, and leave the name alone for UNREACHABLE seconds, across reloads; a message from them by whisper,
-- guild or group clears it. A busy server answers late, one line per whisper: every one within ERROR_WINDOW is hidden.
local ERROR_WINDOW, UNREACHABLE = 60, 3 * 3600
local whispered = {} -- [name] = GetTime() of our last whisper to them

local function Prune(now)
    for name, at in pairs(whispered) do
        if now - at > ERROR_WINDOW then whispered[name] = nil end
    end
end

local function Unreachable(name)
    local list = CS.data and CS.data.unreachable
    local at = list and list[name]
    if at and time() - at > UNREACHABLE then
        list[name], at = nil, nil
    end
    return at ~= nil
end

-- Forever's rulesets share the channel but not whispers: a player who says they play another one is never whispered.
-- Kept for the session; each hello says it again.
local elsewhere = {}  -- [name] = true

function CS.SetRuleset(name, other)
    if type(name) ~= "string" then return end
    local fresh = other and not elsewhere[name]
    elsewhere[name] = other or nil
    -- what was queued for them moves on, as for a failed whisper
    if fresh and CS.onUnreachable then CS.onUnreachable(name) end
end

function CS.IsUnreachable(name)
    return elsewhere[name] == true or Unreachable(name)
end

-- They said they play another ruleset this session: the channel still reaches them
function CS.IsElsewhere(name)
    return elsewhere[name] == true
end

-- This character's ruleset, or nil where the game names none
function CS.Ruleset()
    local id = C_GameRules and C_GameRules.GetCurrentGameModeRecordID and C_GameRules.GetCurrentGameModeRecordID()
    return type(id) == "number" and id > 0 and id or nil
end

-- Names past their hours are cleared only when looked up; at load the rest go, so the saved list stays short
function CS.PruneUnreachable()
    local list = CS.data and CS.data.unreachable
    if not list then return end
    for name in pairs(list) do Unreachable(name) end
end

-- They reached us by whisper, guild or group: whispers to them work again, in every form of the name
function CS.Reachable(name)
    local list = CS.data and CS.data.unreachable
    if not list or type(name) ~= "string" or not list[name] then return end
    for _, key in ipairs({ name, (name:gsub(" ", "-")), (name:gsub("-", " ")) }) do list[key] = nil end
    if CS.onReachable then CS.onReachable(name) end
end

local pruneAt = 0
local function MaybePrune(now)
    if now - pruneAt > ERROR_WINDOW then
        pruneAt = now
        Prune(now)
    end
end

local function Remember(m)
    local now = GetTime()
    MaybePrune(now)
    whispered[m.target] = now
end

-- The server may name the player with a space or a dash, and without the realm
local function WhisperedLately(name)
    local since = GetTime() - ERROR_WINDOW
    for _, key in ipairs({ name, (name:gsub(" ", "-")), (name:gsub("-", " ")) }) do
        if whispered[key] and whispered[key] >= since then return true end
    end
    for key, at in pairs(whispered) do
        if key:match("^[^-]+") == name and at >= since then return true end
    end
    return false
end

-- Marks every form we whispered the name in, so no queued message to them goes out either
local function MarkUnreachable(name)
    local list = CS.data and CS.data.unreachable
    if not list then return end
    local fresh = not Unreachable(name)
    if fresh then CS:Debug("%s can't be whispered: offline, opposite faction or another ruleset. Skipped for 3 hours.", CS:DebugPlayer(name)) end
    local now = time()
    for _, key in ipairs({ name, (name:gsub(" ", "-")), (name:gsub("-", " ")) }) do list[key] = now end
    for key in pairs(whispered) do
        if key:match("^[^-]+") == name then list[key] = now end
    end
    -- what was queued for them moves on at once
    if fresh and CS.onUnreachable then CS.onUnreachable(name) end
end

local notFoundPattern
local function OfflineFilter(_, _, text)
    if not notFoundPattern or type(text) ~= "string" or CS.IsSecret(text) then return false end
    local name = text:match(notFoundPattern)
    if not name or not WhisperedLately(name) then return false end
    MarkUnreachable(name)
    return true
end

if type(ERR_CHAT_PLAYER_NOT_FOUND_S) == "string" then
    notFoundPattern = "^" .. ERR_CHAT_PLAYER_NOT_FOUND_S:gsub("[%(%)%.%[%]%*%+%-%?%^%$]", "%%%0"):gsub("%%s", "(.+)") .. "$"
    ChatFrameUtil.AddMessageEventFilter("CHAT_MSG_SYSTEM", OfflineFilter)
end

local function Flush()
    flushing = false
    if CS.MessagingBlocked() then
        flushing = true
        C_Timer.After(5, Flush)
        return
    end
    local list = held
    held = {}
    for _, m in ipairs(list) do Transmit(m) end
end

local function Hold(m)
    if #held < HELD_MAX then held[#held + 1] = m end
    if not flushing then
        flushing = true
        C_Timer.After(5, Flush)
    end
end

local function Gap(c)
    if GetTime() - c.fullAt > CHANNEL_CALM then c.gap = 0 end
    return c.gap
end

local Release
local function Schedule(c)
    if c.timer then return end
    c.timer = true
    C_Timer.After(Gap(c) * (0.5 + math.random() / 2), function() Release(c) end)
end

function Release(c)
    c.timer = false
    local q = c.high[1] and c.high or c.low
    local m = table.remove(q, 1)
    if not m then return end
    q.front = math.max(q.front - 1, 0)
    Transmit(m, true)
    if c.high[1] or c.low[1] then Schedule(c) end
end

-- Waits its channel's turn; one refused goes before those that never went out
local function Pace(m, refused)
    local c = channels[m.target]
    local q = m.prio == "BULK" and c.low or c.high
    if refused then
        q.front = q.front + 1
        table.insert(q, q.front, m)
    elseif #q < (q == c.high and CHANNEL_REQUESTS or HELD_MAX) then
        q[#q + 1] = m
    elseif m.onSent then
        -- dropped: a relay moves on to the next
        m.onSent(false)
    end
    Schedule(c)
end

local function Sent(m, didSend, result)
    local full = CHANNEL_FULL and result == CHANNEL_FULL
    local c = m.chatType == "CHANNEL" and channels[m.target]
    if full and not c then
        c = { gap = 0, fullAt = 0, high = { front = 0 }, low = { front = 0 } }
        channels[m.target] = c
    end
    if full then
        -- those queued before the first refusal are refused with it: only it and each released one double the wait
        if Gap(c) == 0 or m.released then c.gap = math.min(math.max(c.gap * 2, 1), CHANNEL_GAP_MAX) end
        c.fullAt = GetTime()
    elseif c and didSend then
        c.gap = math.max(c.gap - CHANNEL_GAP_STEP, 0)
    end
    -- queued before the lockdown, refused in it: without this piece its whole transfer would be lost
    if not didSend and (LOCKED and result == LOCKED or full) and (m.locked or 0) < LOCKED_TRIES then
        m.locked = (m.locked or 0) + 1
        if not full then return Hold(m) end
        if GetTime() - channelFullAt >= 60 then
            channelFullAt = GetTime()
            CS:Debug("sharing channel %s is busy; its messages are sent again, slower", m.target)
        end
        return Pace(m, true)
    end
    if m.onSent then m.onSent(didSend) end
    if didSend and m.chatType == "WHISPER" then Remember(m) end
    -- the client may know they're gone before the server says so: no chat line then
    if m.chatType == "WHISPER" and TARGET_OFFLINE and result == TARGET_OFFLINE then
        MarkUnreachable(m.target)
        return
    end
    if not didSend and m.chatType == "WHISPER" and not m.dashed and result ~= THROTTLED and CS.DashedName(m.target) then
        m.target, m.dashed = CS.DashedName(m.target), true
        Transmit(m)
    end
end

-- release: its channel's turn came
function Transmit(m, release)
    if m.chatType == "WHISPER" and CS.IsUnreachable(m.target) then return end
    if CS.MessagingBlocked() then return Hold(m) end
    local c = m.chatType == "CHANNEL" and not release and channels[m.target]
    if c and (Gap(c) > 0 or c.high[1] or c.low[1]) then return Pace(m) end
    -- looked up at each sending: a reordered channel list gives our channel another number
    local target = m.target
    if m.chatType == "CHANNEL" then
        target = CS.ChannelNumber(target)
        if not target then
            if m.onSent then m.onSent(false) end
            return
        end
    end
    m.released = release
    if m.chatType == "BN" then
        CTL:BNSendGameData(m.prio, m.prefix, m.msg, "WHISPER", m.target, nil, Sent, m)
    else
        -- noted when queued as well as when sent, so a whisper waiting in the queue is covered too
        if m.chatType == "WHISPER" then Remember(m) end
        CTL:SendAddonMessage(m.prio, m.prefix, m.msg, m.chatType, target, nil, Sent, m)
    end
end

-- target: a player, a game account, or a channel by name.
-- prio: "NORMAL" for announcements and requests, "BULK" for data; onSent(didSend) runs once it really goes out
function CS.Transmit(prefix, chatType, target, msg, prio, onSent)
    Transmit({ prefix = prefix, chatType = chatType, target = target, msg = msg, prio = prio or "NORMAL", onSent = onSent })
end

-- To one player a transfer's pieces go one at a time: ChatThrottleLib can't take back what it holds, so one who logs
-- off got the rest anyway. No answer for PIECE_WAIT seconds sends the rest at once, as before; the channel always was
local PIECE_WAIT = 10
function CS.TransmitPieces(prefix, chatType, target, msgs, prio, onSent, onStopped)
    local n = #msgs
    if chatType == "CHANNEL" or n <= 1 then
        for i = 1, n do CS.Transmit(prefix, chatType, target, msgs[i], prio, i == n and onSent or nil) end
        return
    end
    local i, at, over, watch = 0, GetTime(), false, nil
    local function Gone()
        return chatType == "WHISPER" and CS.IsUnreachable(target)
    end
    local function Stop()
        over = true
        watch:Cancel()
        if onStopped then onStopped() end
    end
    local Next
    -- only the latest piece's answer moves on: a whisper refused as "First Last" answers again as "First-Last"
    local function Piece(k)
        return function() if i == k and not over then Next() end end
    end
    function Next()
        if Gone() then return Stop() end
        i, at = i + 1, GetTime()
        if i == n then
            over = true
            watch:Cancel()
        end
        CS.Transmit(prefix, chatType, target, msgs[i], prio, i == n and onSent or Piece(i))
    end
    watch = C_Timer.NewTicker(1, function()
        if over or GetTime() - at < PIECE_WAIT then return end
        if Gone() then return Stop() end
        over = true
        watch:Cancel()
        for k = i + 1, n do CS.Transmit(prefix, chatType, target, msgs[k], prio, k == n and onSent or nil) end
    end)
    Next()
end

-- Combat lockdown and boss fights hold addon messages back
function CS.MessagingBlocked()
    return (C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown())
        or C_InstanceEncounter.IsEncounterInProgress()
end

function CS.ChannelNumber(name)
    local id = GetChannelName(name)
    return type(id) == "number" and id > 0 and id or nil
end

-- Hidden channels carry addon messages only, so they leave every chat window
function CS.HideChannel(name)
    for i = 1, Constants.ChatFrameConstants.MaxChatWindows do
        _G["ChatFrame" .. i]:RemoveChannel(name)
    end
end

-- Hidden channels are joined and left only when safe: not in combat or a messaging lockdown,
-- where the game may block it. Instances are fine: a login in one still shares. A join never takes /1, nor, right
-- after a loading screen, a number below one of the player's channels, which the game may still be joining: theirs
-- would come back under another number. One join at a time, JOIN_GAP apart; a failed one waits longer each time
local JOIN_GAP, JOIN_CHECK, JOIN_RETRY, JOIN_BACKOFF, SETTLE = 4, 3, 15, 600, 60
local joins, leaves = {}, {}  -- joins: { name, joined = fn(id), wait, at = next try } in order; leaves: [name] = true
local checking, lastJoin, loadedAt, joinTicker = nil, -JOIN_GAP, -math.huge, nil
local JoinStep

local loading = CreateFrame("Frame")
loading:RegisterEvent("PLAYER_ENTERING_WORLD")
loading:SetScript("OnEvent", function() loadedAt = GetTime() end)

local function SafeForChannels()
    return not InCombatLockdown() and not CS.MessagingBlocked()
end

-- Whether a join may take the lowest free number now
local function NumberFree()
    local list, used, highest = { GetChannelList() }, {}, 0
    for i = 1, #list, 3 do
        used[list[i]] = true
        highest = math.max(highest, list[i])
    end
    if not used[1] then return false end
    local lowest = 1
    while used[lowest] do lowest = lowest + 1 end
    return lowest > highest or GetTime() - loadedAt >= SETTLE
end

local function FindJoin(name)
    for i, j in ipairs(joins) do
        if j.name == name then return i, j end
    end
end

local function Later(j)
    j.at, j.wait = GetTime() + j.wait, math.min(j.wait * 2, JOIN_BACKOFF)
end

local function CheckJoin(j)
    if checking ~= j then
        -- given up while the join was on its way
        if not FindJoin(j.name) and CS.ChannelNumber(j.name) then leaves[j.name] = true end
        return JoinStep()
    end
    checking = nil
    local id = CS.ChannelNumber(j.name)
    if id == 1 then pcall(LeaveChannelByName, j.name) end
    if id ~= 1 and id then
        table.remove(joins, (FindJoin(j.name)))
        j.joined(id)
    else
        Later(j)
    end
    JoinStep()
end

function JoinStep()
    -- one we are in already, as after a /reload, needs no join
    local done = {}
    for i = #joins, 1, -1 do
        local id = joins[i] ~= checking and CS.ChannelNumber(joins[i].name)
        if id and id ~= 1 then done[#done + 1] = { table.remove(joins, i), id } end
    end
    if SafeForChannels() then
        for name in pairs(leaves) do
            pcall(LeaveChannelByName, name)
            leaves[name] = nil
        end
        local now = GetTime()
        if not checking and now - lastJoin >= JOIN_GAP then
            for _, j in ipairs(joins) do
                if now >= j.at then
                    if NumberFree() then
                        lastJoin, checking = now, j
                        if pcall(JoinTemporaryChannel, j.name) then
                            C_Timer.After(JOIN_CHECK, function() CheckJoin(j) end)
                        else
                            checking = nil
                            Later(j)
                        end
                    end
                    break
                end
            end
        end
    end
    local work = joins[1] ~= nil or next(leaves) ~= nil
    if work and not joinTicker then
        joinTicker = C_Timer.NewTicker(JOIN_GAP, JoinStep)
    elseif not work and joinTicker then
        joinTicker:Cancel()
        joinTicker = nil
    end
    for _, d in ipairs(done) do d[1].joined(d[2]) end
end

-- Joins a hidden channel once it is safe; joined(id) runs when the player is in it
function CS.JoinHidden(name, joined)
    leaves[name] = nil
    local _, j = FindJoin(name)
    if j then
        j.joined = joined
    else
        joins[#joins + 1] = { name = name, joined = joined, wait = JOIN_RETRY, at = -math.huge }
    end
    JoinStep()
end

-- Leaves a hidden channel once it is safe, and gives up a join still waiting
function CS.LeaveHidden(name)
    local i = FindJoin(name)
    if i then table.remove(joins, i) end
    if checking and checking.name == name then checking = nil end
    if CS.ChannelNumber(name) then leaves[name] = true end
    JoinStep()
end

-- Forever writes some names "First Last"; a whisper the server refuses that way is tried as "First-Last"
function CS.DashedName(name)
    return type(name) == "string" and name:find(" ") and (name:gsub(" ", "-")) or nil
end

local BASE36 = "0123456789abcdefghijklmnopqrstuvwxyz"

-- Whole numbers from 0 up, in lower-case base 36
function CS.Base36(n)
    n = math.max(0, math.floor(n))
    local digit = BASE36:sub(n % 36 + 1, n % 36 + 1)
    return n < 36 and digit or CS.Base36(n / 36) .. digit
end

-- Six digits stay below 2^32, which is as far as tonumber(s, 36) reaches
function CS.FromBase36(s)
    if type(s) ~= "string" or s == "" or #s > 6 or not s:match("^[0-9a-z]+$") then return nil end
    return tonumber(s, 36)
end

-- Our counts have news. They are dated by the server's clock, as a wrong one here would make others refuse them; a date
-- up to AHEAD later, from an earlier version's clock, still has to move on
CS.AHEAD = 86400
function CS:News()
    local now, last = GetServerTime(), self.data.countsStamp or 0
    self.data.countsStamp = last > now and last <= now + CS.AHEAD and last + 1 or now
end

-- A date no clock can give yet: a wrong clock or made up, and whatever has it would keep out all that comes after
function CS.IsFuture(stamp)
    return stamp > GetServerTime() + CS.AHEAD
end

-- Other players' counts not refreshed for this long are dropped at login, so saved data doesn't grow for ever
CS.PEER_MAX_AGE = 30 * 86400

-- A sender may bring only a few installs a day we've never seen, so nobody fills our tables with made-up ones
local newBySender = {} -- [sender] = { day, n }, this session only
function CS.AllowNewPeer(sender, limit)
    local day = math.floor(time() / 86400)
    local e = newBySender[sender]
    if not e or e.day ~= day then
        e = { day = day, n = 0 }
        newBySender[sender] = e
    end
    if e.n >= limit then return false end
    e.n = e.n + 1
    return true
end

-- Items whose drop counts are kept: reagents and recipe items
function CS:IsCountedItem(itemID)
    return self.usedIn[itemID] ~= nil or self.recipeItems[itemID] ~= nil
end

-- Clams: no recipe uses them, yet their drops are counted, each against its own corpse count below
CS.CLAM_ITEMS = { [5523] = true, [5524] = true, [7973] = true }
-- Containers only pickpocketing gives: opened anywhere, so their rows say that in place of a zone
CS.JUNKBOXES = { [16882] = true, [16883] = true, [16884] = true, [16885] = true }
-- An id no item has: in a creature's counts, the corpses looted since clams were counted there, as every corpse
-- before held clams uncounted. Older versions keep and pass it on like any item and never show it. A clam added
-- later needs an id of its own: its corpses start later
CS.CLAM_CORPSES = 2147483647

-- Creatures known to drop a clam; only their corpses count toward clams
function CS:IsClamDropper(npc)
    if not self.clamDroppers then
        local set = {}
        for clam in pairs(self.CLAM_ITEMS) do
            local src = self.BUILTIN_ITEM_SOURCES and self.BUILTIN_ITEM_SOURCES[clam]
            for _, id in ipairs(src and src[1] or {}) do set[id] = true end
            local r = self.BUILTIN_RATES and self.BUILTIN_RATES[clam]
            for i = 1, r and #r or 0, 4 do set[r[i]] = true end
        end
        self.clamDroppers = set
    end
    return self.clamDroppers[npc] == true
end

-- A clam, crate or tool reagents come from: no recipe uses it, yet its page says where to get it. Never gear: some
-- disenchants were saved as containers opened
function CS:IsSourceItem(itemID)
    if self.IsGear(itemID) then return false end
    if self.BUILTIN_SOURCE_ITEMS and self.BUILTIN_SOURCE_ITEMS[itemID] then return true end
    local own = self.data.gather.c[itemID]
    for id in pairs(own and own.i or {}) do
        if self:IsCountedItem(id) then return true end
    end
    return false
end

-- Creatures worth asking about: the built-in rates, installs or players list them, or our own loot of them held a
-- counted item
function CS:IsRelevantNpc(npc)
    if not self.relevantNpcs then
        self.relevantNpcs = {}
        for _, r in pairs(self.BUILTIN_RATES or {}) do
            for i = 1, #r, 4 do self.relevantNpcs[r[i]] = true end
        end
        for _, b in pairs(self:BakedInstalls()) do
            local c, i = b.loot.c, 1
            while c[i] do
                if c[i + 2] > 0 then self.relevantNpcs[c[i]] = true end
                i = i + 3 + 2 * c[i + 2]
            end
        end
        for id in (self.BUILTIN_PLAYER_SOURCES or { "" })[1]:gmatch("%d+") do self.relevantNpcs[tonumber(id)] = true end
    end
    local own = self.data.counts[npc]
    return self.relevantNpcs[npc] or (own and own.items ~= nil) or false
end
