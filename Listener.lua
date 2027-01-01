-- Craftseeker: reads the loot counts two other loot addons trade on Forever, so the drop rates grow with theirs too
local _, CS = ...
local Listener = CS:NewModule("Listener", "AceEvent-3.0", "AceTimer-3.0")

local TICK = 1.1

local function Enqueue(prefix, chatType, target, msg)
    CS.Transmit(prefix, chatType, target, msg, "NORMAL")
end

local function NpcFromGUID(guid)
    if not guid or CS.IsSecret(guid) then return nil end
    local kind, _, _, _, _, id = strsplit("-", guid)
    return (kind == "Creature" or kind == "Vehicle") and tonumber(id) or nil
end
CS.NpcFromGUID = NpcFromGUID

-- Drop Tables -----------------------------------------------------------------
-- Its users ask on a hidden channel about the mob they target ("Q|asker|npc|held") and whisper their counts back to
-- whoever asked ("D|origin|records"); "C|asker|npc" calls further answers off. Group members also send "D|" to the
-- group. Records are ";"-joined, numbers base 36: M<npc>.<bucket>.<kills>.<lootable>.<opened>.<money...> per level
-- bucket and I<npc>.<bucket>.<item>.<drops>.<qty>.<min>.<max>; the level, map and name records are skipped.
local DT_PREFIX, DT_OLD_CHANNEL = "DropTables", "DropTablesShare"
local DT_GAP = 5            -- seconds between two questions, the pace Drop Tables keeps
local DT_PAUSES = { 120, 300, 600, 1800 }  -- before the same mob again: answered, then each unanswered try
local DT_WINDOW = 120       -- answers are taken this long after the question
local DT_ENOUGH = 100       -- looted corpses of a mob worth asking for
local DT_ANSWERS = 10       -- installs that answered before the call-off
local DT_SOURCES = 12       -- installs kept per mob
-- Installs are kept by size, not number: DT_MAX numbers in all, about 4 MB and 480 installs of today's average. Past
-- it, a new install only takes the place of one not heard from for DT_STALE, as with the other loot addon's players
local DT_MAX, DT_STALE = 25000, 7 * 86400
local DT_FIELDS = { M = 9, I = 7, L = 3, Z = 3, P = 4 }
local dtChannel, dtName    -- the channel's number once in it, and the name it was asked for by
local dtLast = -DT_GAP
local dtWaiting = {}        -- mobs waiting for the gap, newest last
local dtAsked = {}          -- [npc] = { at, step, answers, origins = {}, calledOff }
local dtKnown = {}          -- installs we hold counts of, filled at login and as answers arrive
local dtRoomAt, dtRoom = -math.huge, false -- HasRoom's answer: a digest asks it once per install it names
local dtSenders = {}        -- [install] = the player who answered for it this session, for debug lines

local function DTEnabled()
    return CS.data.settings.dt
end

-- Since its 0.7.1 each ruleset has a channel of its own, the plain name only where the game names no ruleset
local function DTChannel()
    local ruleset = CS.Ruleset()
    return ruleset and DT_OLD_CHANNEL .. ruleset or DT_OLD_CHANNEL
end

-- The records of one message, all about one mob, or nil when anything in it is malformed or impossible
function Listener.DecodeDT(body)
    local recs, npc = {}, nil
    for text in (body .. ";"):gmatch("([^;]*);") do
        local kind = text:sub(1, 1)
        local id
        if kind == "N" then
            id = CS.FromBase36(text:match("^N([0-9a-z]+)%.") or "")
            if not id then return nil end
        else
            local want = DT_FIELDS[kind]
            if not want then return nil end
            local f = {}
            for v in (text:sub(2) .. "."):gmatch("([^.]*)%.") do
                if v == "" then
                    f[#f + 1] = false
                else
                    f[#f + 1] = CS.FromBase36(v)
                    if not f[#f] then return nil end
                end
            end
            if #f ~= want or not f[1] then return nil end
            id = f[1]
            if kind == "M" then
                local bucket, kills, lootable, opened = f[2], f[3], f[4], f[5]
                if not (bucket and kills and lootable and opened) or bucket < 1 or bucket > 6
                    or lootable > kills or opened > lootable then return nil end
                recs[#recs + 1] = { kind = "M", bucket = bucket, kills = kills, lootable = lootable, opened = opened }
            elseif kind == "I" then
                local bucket, item, drops = f[2], f[3], f[4]
                if not (bucket and item and drops) or bucket < 1 or bucket > 6 or drops < 1 then return nil end
                recs[#recs + 1] = { kind = "I", bucket = bucket, item = item, drops = drops }
            end
        end
        if npc and id ~= npc then return nil end
        npc = id
    end
    return npc, recs
end

-- An S| message: one mob's skinning, "K<npc>.<skinned>" and "U<npc>.<item>.<drops>.<qty>.<min>.<max>" records
function Listener.DecodeDTSkins(body)
    local npc, skinned, items = nil, nil, {}
    for text in (body .. ";"):gmatch("([^;]*);") do
        local kind, rest = text:sub(1, 1), text:sub(2)
        local f = {}
        for v in (rest .. "."):gmatch("([^.]*)%.") do f[#f + 1] = v end
        local id = CS.FromBase36(f[1] or "")
        if not id or (npc and id ~= npc) then return nil end
        npc = id
        if kind == "K" and #f == 2 then
            skinned = CS.FromBase36(f[2])
        elseif kind == "U" and #f == 6 then
            local item, drops = CS.FromBase36(f[2]), CS.FromBase36(f[3])
            if not item or not drops then return nil end
            items[item] = drops
        else
            return nil
        end
    end
    if not npc or not skinned or skinned < 1 then return nil end
    for _, drops in pairs(items) do
        if drops > skinned then return nil end
    end
    return npc, skinned, items
end

-- Numbers one record holds: three a level bucket and one an item, or a skin count and one an item
local function DTNumbers(e)
    local n = 0
    if e.k then
        n = 1
        for _ in pairs(e.i) do n = n + 1 end
        return n
    end
    for _ in pairs(e.b) do n = n + 3 end
    for _, items in pairs(e.i) do
        for _ in pairs(items) do n = n + 1 end
    end
    return n
end

-- Every install's numbers and when it was last heard from, and all numbers held
local function DTHeld()
    local b, size, last, total = CS.data.bridges, {}, {}, 0
    for _, book in ipairs({ b.dt, b.dtSkins }) do
        for _, origins in pairs(book) do
            for origin, e in pairs(origins) do
                local n = DTNumbers(e)
                size[origin], total = (size[origin] or 0) + n, total + n
                if (e.at or 0) > (last[origin] or -1) then last[origin] = e.at or 0 end
            end
        end
    end
    return size, last, total
end

-- Past DT_MAX the installs heard from least recently go, never the one that just arrived; runs when a new one arrives
local function DTTrimOrigins(keep)
    local size, last, total = DTHeld()
    dtRoomAt = -math.huge
    if total <= DT_MAX then return end
    local order, gone = {}, {}
    for origin in pairs(last) do order[#order + 1] = origin end
    table.sort(order, function(a, b)
        if last[a] ~= last[b] then return last[a] < last[b] end
        return a < b
    end)
    for _, origin in ipairs(order) do
        if total <= DT_MAX then break end
        if origin ~= keep then gone[origin], total = true, total - size[origin] end
    end
    local b = CS.data.bridges
    for _, book in ipairs({ b.dt, b.dtSkins }) do
        for npc, origins in pairs(book) do
            for origin in pairs(origins) do
                if gone[origin] then origins[origin] = nil end
            end
            if not next(origins) then book[npc] = nil end
        end
    end
    for origin in pairs(gone) do dtKnown[origin] = nil end
end

-- quiet: the caller sends the counts message once, after many; true when stored
local function DTSkinStore(origin, npc, skinned, items, quiet)
    local kept = {}
    for item, drops in pairs(items) do
        if CS:IsCountedItem(item) then kept[item] = drops end
    end
    if not next(kept) then return false end
    local mobs = CS.data.bridges.dtSkins
    mobs[npc] = mobs[npc] or {}
    mobs[npc][origin] = { p = "Skinning", k = skinned, i = kept, at = time() }
    local count, fewest, smallest = 0, math.huge, nil
    for o, e in pairs(mobs[npc]) do
        count = count + 1
        if e.k < fewest then smallest, fewest = o, e.k end
    end
    if count > DT_SOURCES then mobs[npc][smallest] = nil end
    if not dtKnown[origin] then
        dtKnown[origin] = true
        DTTrimOrigins(origin)
    end
    if not quiet then CS:CountsChanged(false, "dt") end
    return true
end

local function DTKills(entry)
    local n = 0
    for _, m in pairs(entry.b) do n = n + m[1] end
    return n
end

-- Looted corpses of a mob over every install we hold
local function DTSample(npc)
    local n = 0
    for _, entry in pairs(CS.data.bridges.dt[npc] or {}) do
        for _, m in pairs(entry.b) do n = n + m[3] end
    end
    return n
end

-- A record replaces the one with the same key; only counted items are kept. quiet as DTSkinStore's
local function DTStore(origin, npc, recs, quiet)
    local mobs = CS.data.bridges.dt
    mobs[npc] = mobs[npc] or {}
    local entry = mobs[npc][origin] or { b = {}, i = {} }
    for _, r in ipairs(recs) do
        if r.kind == "M" then
            entry.b[r.bucket] = { r.kills, r.lootable, r.opened }
        elseif r.kind == "I" and CS:IsCountedItem(r.item) then
            entry.i[r.bucket] = entry.i[r.bucket] or {}
            entry.i[r.bucket][r.item] = r.drops
        end
    end
    entry.at = time()
    mobs[npc][origin] = entry
    if not dtKnown[origin] then
        dtKnown[origin] = true
        DTTrimOrigins(origin)
    end
    if not quiet then CS:CountsChanged(false, "dt") end
    -- too many installs for one mob: the one with the fewest kills goes
    local count, smallest, fewest = 0, nil, math.huge
    for o, e in pairs(mobs[npc]) do
        count = count + 1
        local k = DTKills(e)
        if k < fewest then smallest, fewest = o, k end
    end
    if count > DT_SOURCES then mobs[npc][smallest] = nil end
end

-- A Drop Tables install's counts relayed by a Craftseeker user: { [npc] = { b, i } } and { [npc] = { k, i } }; a mob
-- replaces ours only with more kills or skins, so copies from several relays never add up
function Listener.StoreDT(origin, mobs, skins)
    local new = not dtKnown[origin]
    if new and not Listener.HasRoom("t") then return end
    local stored = false
    for npc, e in pairs(mobs) do
        local held = CS.data.bridges.dt[npc] and CS.data.bridges.dt[npc][origin]
        if not held or DTKills(e) > DTKills(held) then
            local recs = {}
            for bucket, m in pairs(e.b) do
                recs[#recs + 1] = { kind = "M", bucket = bucket, kills = m[1], lootable = m[2], opened = m[3] }
                for item, drops in pairs(e.i[bucket] or {}) do
                    recs[#recs + 1] = { kind = "I", bucket = bucket, item = item, drops = drops }
                end
            end
            if held then CS.data.bridges.dt[npc][origin] = nil end
            DTStore(origin, npc, recs, true)
            stored = true
        end
    end
    for npc, e in pairs(skins) do
        local held = CS.data.bridges.dtSkins[npc] and CS.data.bridges.dtSkins[npc][origin]
        if (not held or e.k > held.k) and DTSkinStore(origin, npc, e.k, e.i, true) then stored = true end
    end
    -- the trim at its first record counted that record alone
    if new and dtKnown[origin] then DTTrimOrigins(origin) end
    if stored then CS:CountsChanged(false, "dt") end
end

-- The question names the installs we already hold (id prefix and kills), as many as fit in one message
local function DTQuestion(npc)
    local head = ("Q|%s|%s|"):format(CS.data.dtInstall, CS.Base36(npc))
    local held, room = {}, 255 - #head
    for origin, entry in pairs(CS.data.bridges.dt[npc] or {}) do
        local tag = origin:sub(1, 6) .. CS.Base36(DTKills(entry))
        room = room - #tag - (#held > 0 and 1 or 0)
        if room < 0 then break end
        held[#held + 1] = tag
    end
    return head .. table.concat(held, ",")
end

function Listener:AskDT(npc)
    if not DTEnabled() or not dtChannel or not CS:CountsEmpty(npc) then return end
    local now, last = GetTime(), dtAsked[npc]
    if last and now - last.at < DT_PAUSES[last.answers > 0 and 1 or last.step] then return end
    if DTSample(npc) >= DT_ENOUGH and last then return end
    if now - dtLast < DT_GAP then
        for _, waiting in ipairs(dtWaiting) do if waiting == npc then return end end
        dtWaiting[#dtWaiting + 1] = npc
        if #dtWaiting > 3 then table.remove(dtWaiting, 1) end
        -- the ticker runs only while questions wait
        if not self.ticker then self.ticker = self:ScheduleRepeatingTimer("Tick", TICK) end
        return
    end
    dtLast = now
    dtAsked[npc] = { at = now, answers = 0, from = {},
        step = not last and 1 or last.answers > 0 and 1 or math.min(last.step + 1, #DT_PAUSES) }
    Enqueue(DT_PREFIX, "CHANNEL", dtName, DTQuestion(npc))
end

function Listener:OnDT(msg, chatType, sender)
    local kind, origin, body = msg:match("^([DSQC])|(%x+)|(.*)$")
    if not kind or kind == "Q" or kind == "C" or #origin ~= 16 or origin == CS.data.dtInstall then return end
    local npc, recs, skinned
    if kind == "S" then
        npc, skinned, recs = Listener.DecodeDTSkins(body)
    else
        npc, recs = Listener.DecodeDT(body)
    end
    if not npc then return end
    local group = chatType == "PARTY" or chatType == "RAID" or chatType == "INSTANCE_CHAT"
    local question = dtAsked[npc]
    if not group then
        -- whispered answers only to a question we asked a moment ago
        if chatType ~= "WHISPER" or not question or GetTime() - question.at > DT_WINDOW then return end
        if question.calledOff and not question.from[origin] then return end
    end
    if not dtKnown[origin] and not (Listener.HasRoom("t") and CS.AllowNewPeer("dt:" .. sender, 3)) then return end
    dtSenders[origin] = sender
    -- skinning comes after the same install's loot, so it never counts as a new answer
    if skinned then
        DTSkinStore(origin, npc, skinned, recs)
        CS:Debug("received skinning counts for %s from %s", CS:DebugCreature(npc), CS:DebugPlayer(sender))
        return
    end
    DTStore(origin, npc, recs)
    CS:Debug("received loot counts for %s from %s", CS:DebugCreature(npc), CS:DebugPlayer(sender))
    if not question or question.from[origin] then return end
    question.from[origin] = true
    question.answers = question.answers + 1
    -- enough installs or corpses: ask the others not to answer
    local enough = question.answers >= DT_ANSWERS or DTSample(npc) >= DT_ENOUGH
    if enough and not question.calledOff and dtChannel then
        question.calledOff = true
        Enqueue(DT_PREFIX, "CHANNEL", dtName, ("C|%s|%s"):format(CS.data.dtInstall, CS.Base36(npc)))
    end
end

-- The other loot addon --------------------------------------------------------
-- Its users announce what they hold ("H^origin^rev^version", "A^origin^rev") to the guild, the group and a hidden
-- channel; "W^origin^fromRev" whispered back asks for records newer than fromRev, which arrive as "R^origin^record"
-- and end with "E^origin^rev". Each message starts with 1 (whole), 2 (first piece), 3 (middle) or 4 (last).
-- A record is "~"-separated: key, revision, name, levels, times looted, ..., items "id:drops:qty,...", ...
local FD_PREFIX, FD_CHANNEL = "FDrops", "ForeverDropsShare"
local FD_PENDING, FD_TIMEOUT = 3, 60
-- Players are kept by size, not number: FD_MAX numbers in all, about 8 MB and 490 players of today's average,
-- and FD_PLAYER in a list of one, ten times today's largest. Past FD_MAX, a new player only takes the place of one not
-- heard from for FD_STALE: they would push each other out and be fetched over and over
local FD_MAX, FD_PLAYER, FD_STALE = 500000, 35000, 7 * 86400
local fdChannel, fdAsked   -- the channel's number once in it, and whether it was asked for
CS.FD_REV_MAX = 10000000    -- a player's revision counts their records, thousands in weeks: more is made up
local fdPending = {}        -- [origin] = { from, t, held = whether we held a copy of that player at any point since asking }
local fdNothing = {}        -- [origin] = the revision up to which a player we hold no copy of had nothing to keep, this session
local fdBuffers = {}        -- [sender:chat] = { pieces, at = time }
local FD_BUFFER_TTL, FD_BUFFERS = 60, 20

local function FDEnabled()
    return CS.data.settings.fd
end

-- A mob's record as { npc, rev, k = corpses looted, items = { [itemID] = drops } }, or nil
function Listener.ParseFD(text)
    if type(text) ~= "string" or #text > 4000 then return nil end
    local f = {}
    for v in (text .. "~"):gmatch("([^~]*)~") do f[#f + 1] = v end
    if #f ~= 11 and #f ~= 13 then return nil end
    -- M:<npc> corpse loot; K:<profession>:<npc> skinning, mining or herb gathering a corpse; G:<object> a node or chest
    local npc = tonumber(f[1]:match("^M:(%d+)$") or "")
    local prof, corpse = f[1]:match("^K:(%a+):(%d+)$")
    local node = tonumber(f[1]:match("^G:(%d+)$") or "")
    local gather = (corpse and "k") or (node and "g") or nil
    local id = npc or tonumber(corpse or "") or node
    local rev, k = tonumber(f[2]), tonumber(f[6])
    if not CS.IsRealId(id, node ~= nil) or not rev or rev > CS.FD_REV_MAX or not k or k < 0 or k > 1000000 or k ~= math.floor(k) then return nil end
    if gather and not prof then
        for _, v in ipairs(f) do
            if v == "Mining" or v == "Herbalism" or v == "Cultivation" or v == "Chest" then prof = v end
        end
    end
    local items = {}
    for entry in f[10]:gmatch("[^,]+") do
        local id, drops = entry:match("^(%d+):(%d+):%d+$")
        id, drops = tonumber(id), tonumber(drops)
        if not CS.IsRealId(id) or not drops or drops > k then return nil end
        items[id] = drops
    end
    if gather then
        return { gather = gather, id = id, prof = prof or "Chest", name = f[3] ~= "" and f[3] or nil, rev = rev, k = k,
            items = items }
    end
    return { npc = npc, rev = rev, k = k, items = items }
end

-- A player is { rev, at, creatures, gathered }: their records one after another in two lists, because a small table
-- or two for each of 25,000 records took three times the memory. CS.FD_HEAD has the length of a record's first part.
--   creatures: npc, revision, corpses looted, items, then itemID, drops for each item
--   gathered: "k" corpse or "g" node, id, profession, revision, times, items, then itemID, finds for each item
-- bridges.fdSaved holds a player's records only where they differ from the copy built into the release: the rest show
-- from that copy. A player whose records all match stays, for its revision
local HEAD = CS.FD_HEAD
local REV = { creatures = 1, gathered = 3 } -- a record's revision, after its first value

-- Where a list holds a creature (a), or a corpse or node (a its kind, b its id), and how long that record is
local function Find(list, kind, a, b)
    local head, i = HEAD[kind], 1
    while list[i] do
        local length = head + 2 * list[i + head - 1]
        if list[i] == a and (kind == "creatures" or list[i + 1] == b) then return i, length end
        i = i + length
    end
end

local function Key(kind, list, i)
    if kind == "creatures" then return list[i] end
    return list[i] .. list[i + 1]
end

-- Built-in players being read, with where each record starts: kept until the next garbage collection, as all of them
-- read at once take 9 MB
local bakedCache = setmetatable({}, { __mode = "v" })
local function Baked(origin)
    local text = CS.BUILTIN_PLAYERS and CS.BUILTIN_PLAYERS[origin]
    if not text then return nil end
    local baked = bakedCache[origin]
    -- the checks change the release's players in place
    if baked and baked.of[1] == text[1] and baked.of[2] == text[2] and baked.of[3] == text[3] then return baked end
    baked = CS:BakedPlayer(origin)
    baked.of, baked.index = { text[1], text[2], text[3] }, { creatures = {}, k = {}, g = {} }
    local list, i = baked.creatures, 1
    while list[i] do
        baked.index.creatures[list[i]] = i
        i = i + 4 + 2 * list[i + 3]
    end
    list, i = baked.gathered, 1
    while list[i] do
        baked.index[list[i]][list[i + 1]] = i
        i = i + 6 + 2 * list[i + 5]
    end
    bakedCache[origin] = baked
    return baked
end

local function BakedAt(baked, kind, a, b)
    if kind == "creatures" then return baked.index.creatures[a] end
    local ids = baked.index[a]
    return ids and ids[b]
end

-- The record of a player we hold that shows: ours, else the built-in one. Its list and where it starts, or nil
local function Shown(origin, peer, kind, a, b)
    local at = Find(peer[kind], kind, a, b)
    if at then return peer[kind], at end
    local baked = Baked(origin)
    at = baked and BakedAt(baked, kind, a, b)
    if at then return baked[kind], at end
end

-- Whether two records say the same: all but their revisions, items in any order
local function Same(kind, x, i, y, j)
    local head = HEAD[kind]
    for k = 0, head - 1 do
        if k ~= REV[kind] and x[i + k] ~= y[j + k] then return false end
    end
    local last = j + head + 2 * y[j + head - 1] - 1
    for k = i + head, i + head + 2 * x[i + head - 1] - 1, 2 do
        local found = false
        for m = j + head, last, 2 do
            if y[m] == x[k] then
                found = y[m + 1] == x[k + 1]
                break
            end
        end
        if not found then return false end
    end
    return true
end

-- A record as a list: its first part, then its items. Finds of nothing are left out: they say nothing the times don't
local function Record(items, ...)
    local rec, n = { ... }, 0
    local head = #rec + 1
    for item, count in pairs(items) do
        if count > 0 then
            n = n + 1
            rec[head + 2 * n - 1], rec[head + 2 * n] = item, count
        end
    end
    rec[head] = n
    return rec
end

local function FindKey(kind, list, i)
    if kind == "creatures" then return list[i] end
    return list[i] == "k" and list[i + 1] or "g" .. list[i + 1]
end

-- Creatures, and nodes as "g" .. id, another loot addon's player found something counted on: the built-in players'
-- and ours, read once when first asked, then kept up by Take. One whose player is dropped stays until the next login
-- or a reset. The warm-up reads them a player at a time (Next), Take adding to the read meanwhile
local finds, findsOf, reading
function Listener.ReadFinds(Next)
    local saved = CS.data.bridges.fdSaved
    if finds and findsOf == saved then return end
    local out, origins = {}, {}
    reading = out
    local sources = CS.BUILTIN_PLAYER_SOURCES or {}
    for id in (sources[1] or ""):gmatch("%d+") do out[tonumber(id)] = true end
    for kind, id in (sources[2] or ""):gmatch(",(%a)(%d+)") do out[kind == "k" and tonumber(id) or "g" .. id] = true end
    -- a list: players arrive while the read waits for the next frame
    for origin in pairs(saved) do origins[#origins + 1] = origin end
    for _, origin in ipairs(origins) do
        if Next and (Next() or reading ~= out or CS.data.bridges.fdSaved ~= saved) then return end
        local peer = saved[origin]
        for kind, head in pairs(HEAD) do
            local list, i = peer and peer[kind] or {}, 1
            while list[i] do
                if list[i + head - 1] > 0 then out[FindKey(kind, list, i)] = true end
                i = i + head + 2 * list[i + head - 1]
            end
        end
    end
    finds, findsOf, reading = out, saved, nil
end

function Listener.HasFinds(npc)
    if not finds or findsOf ~= CS.data.bridges.fdSaved then Listener.ReadFinds() end
    return finds[npc] == true
end

-- A record of a player we hold takes the place of the one shown, ours or the built-in one, in the list and in the
-- totals. Ours is kept only where it differs from the built-in one; false when the player has no room left for it
local function Take(origin, peer, kind, rec)
    local list, b = peer[kind], kind == "gathered" and rec[2] or nil
    local at, length = Find(list, kind, rec[1], b)
    local baked = Baked(origin)
    local bakedAt = baked and BakedAt(baked, kind, rec[1], b)
    local same = bakedAt and Same(kind, rec, 1, baked[kind], bakedAt)
    if same and not at then return true end
    if not same and #list - (at and length or 0) + #rec > FD_PLAYER then return false end
    if at then CS:CountFD(kind, list, at, -1) elseif bakedAt then CS:CountFD(kind, baked[kind], bakedAt, -1) end
    if at and (same or length ~= #rec) then
        -- out of the list; a new one goes last
        local last = #list
        for j = at + length, last do list[j - length] = list[j] end
        for j = last, last - length + 1, -1 do list[j] = nil end
        at = nil
    end
    if same then
        CS:CountFD(kind, baked[kind], bakedAt, 1)
        return true
    end
    at = at or #list + 1
    for j = 1, #rec do list[at + j - 1] = rec[j] end
    CS:CountFD(kind, list, at, 1)
    if rec[HEAD[kind]] > 0 then
        if finds then finds[FindKey(kind, rec, 1)] = true end
        if reading then reading[FindKey(kind, rec, 1)] = true end
    end
    return true
end

-- What takes the place of the record shown (y at j) when another (x at i) arrives, or nil when y stays: x, unless it
-- has fewer tries. Tries only grow, while a copy passed on stamps each record with the player's revision, also ones it
-- held from long before, and 1.4.0 and earlier cut records above 300 tries to 300. A copy passed on (carry) also
-- lacks the items its sender doesn't count: of one profession, the record with more tries keeps the other's drops of
-- items it lacks. As many tries are one loot, each item's most drops. Of two professions on one corpse, the newer
local function Newer(kind, x, i, y, j, carry)
    local head, rev = HEAD[kind], REV[kind]
    local k = head - 2
    local even, oneProfession = x[i + k] == y[j + k], kind == "creatures" or x[i + 2] == y[j + 2]
    if not oneProfession then
        if x[i + k] < y[j + k] or even and x[i + rev] <= y[j + rev] then return nil end
        return { unpack(x, i, i + head + 2 * x[i + head - 1] - 1) }
    end
    if not even and not carry then
        return x[i + k] > y[j + k] and { unpack(x, i, i + head + 2 * x[i + head - 1] - 1) } or nil
    end
    local hi, a, lo, b = x, i, y, j
    if y[j + k] > x[i + k] then hi, a, lo, b = y, j, x, i end
    local drops = {}
    for m = b + head, b + head + 2 * lo[b + head - 1] - 1, 2 do drops[lo[m]] = lo[m + 1] end
    for m = a + head, a + head + 2 * hi[a + head - 1] - 1, 2 do
        if not even or (drops[hi[m]] or 0) < hi[m + 1] then drops[hi[m]] = hi[m + 1] end
    end
    local from, at = hi, a
    if even and y[j + rev] > x[i + rev] then from, at = y, j end
    local rec = Record(drops, unpack(from, at, at + head - 2))
    if Same(kind, rec, 1, y, j) then return nil end
    return rec
end

-- A player's records of ours into the totals in place of the built-in ones (sign 1), or out, the built-in ones back
local function Overlay(origin, peer, sign)
    CS:FDChanged()
    if not CS:CountsFD() then return end
    local baked = Baked(origin)
    for kind, head in pairs(HEAD) do
        local list, i = peer[kind], 1
        while list[i] do
            local at = baked and BakedAt(baked, kind, list[i], list[i + 1])
            if at then CS:CountFD(kind, baked[kind], at, -sign) end
            CS:CountFD(kind, list, i, sign)
            i = i + head + 2 * list[i + head - 1]
        end
    end
end

-- A player we hold goes: the built-in copy, if any, shows again in place of its records
local function Drop(origin)
    Overlay(origin, CS.data.bridges.fdSaved[origin], -1)
    CS.data.bridges.fdSaved[origin] = nil
end

local function Size(peer)
    return #peer.creatures + #peer.gathered
end

local roomAt, room = -math.huge, false -- an answer a digest of hundreds of players asks for again and again
local function RoomChanged() roomAt = -math.huge end

-- Past FD_MAX the players heard from least recently go, never the one that just arrived. One with no records of its
-- own takes no room and stays, so its revision does
local function TrimFD(keep)
    local saved, order, total = CS.data.bridges.fdSaved, {}, 0
    for origin, peer in pairs(saved) do
        local size = Size(peer)
        total = total + size
        if size > 0 then order[#order + 1] = origin end
    end
    RoomChanged()
    if total <= FD_MAX then return end
    table.sort(order, function(a, b)
        local x, y = saved[a].at or 0, saved[b].at or 0
        if x ~= y then return x < y end
        return a < b
    end)
    for _, origin in ipairs(order) do
        if total <= FD_MAX then break end
        if origin ~= keep then
            total = total - Size(saved[origin])
            Drop(origin)
        end
    end
end

-- A record's items that count; nil when neither they nor its tries say anything about a drop
local function Kept(items, id, kind)
    local kept = {}
    for item, count in pairs(items or {}) do
        if CS:IsCountedItem(item) then kept[item] = count end
    end
    if next(kept) then return kept end
    if kind == "g" then return CS:NodeHasFinds(id) and kept or nil end
    return CS:CountsEmpty(id) and kept or nil
end

local function FDStore(origin, rec)
    local kept = Kept(rec.items, rec.npc or rec.id, rec.gather)
    if not kept then return end
    local saved = CS.data.bridges.fdSaved
    local peer, new = saved[origin], false
    if not peer then
        -- the built-in copy shows already: only what is newer was asked for
        peer, new = { rev = CS:BakedRev(origin), creatures = {}, gathered = {} }, true
        saved[origin] = peer
    end
    local kind, record
    if rec.gather then
        -- no name: its language is unknown, and the built-in data or QuestieDB names the node
        kind, record = "gathered", Record(kept, rec.gather, rec.id, rec.prof, rec.rev, rec.k)
    else
        kind, record = "creatures", Record(kept, rec.npc, rec.rev, rec.k)
    end
    local list, at = Shown(origin, peer, kind, record[1], record[2])
    if list and list[at + REV[kind]] > rec.rev then return end
    -- their own transfer holds every item they found
    if list then record = Newer(kind, record, 1, list, at) end
    local stored = record and Take(origin, peer, kind, record)
    peer.at = time()
    if new then TrimFD(origin) end
    if stored then CS:CountsChanged(false, "fd", true) end
end

-- A player's records relayed by a Craftseeker user arrive over those shown (Newer), as their own transfer would.
-- Records the copy lacks stay
function Listener.StoreFD(origin, rev, npcs, gather)
    local saved = CS.data.bridges.fdSaved
    local peer = saved[origin]
    if (peer and peer.rev or CS:BakedRev(origin)) >= rev or not peer and not Listener.HasRoom("f") then return end
    if not peer then
        peer = { rev = rev, creatures = {}, gathered = {} }
        saved[origin] = peer
    end
    -- Take's work with records found by key and each list rebuilt once: a search of the list per record took 28 ms
    local baked, index, size, put, last = Baked(origin), {}, {}, {}, {}
    for kind, head in pairs(HEAD) do
        local list, at, i = peer[kind], {}, 1
        while list[i] do
            at[Key(kind, list, i)] = i
            i = i + head + 2 * list[i + head - 1]
        end
        index[kind], size[kind], put[kind], last[kind] = at, #list, {}, {}
    end
    local function Store(kind, rec)
        local key, list, head = Key(kind, rec, 1), peer[kind], HEAD[kind]
        local at = index[kind][key]
        local bakedAt = baked and BakedAt(baked, kind, rec[1], rec[2])
        if at then
            rec = Newer(kind, rec, 1, list, at, true)
        elseif bakedAt then
            rec = Newer(kind, rec, 1, baked[kind], bakedAt, true)
        end
        if not rec then return end
        local length = at and head + 2 * list[at + head - 1] or 0
        local same = bakedAt and Same(kind, rec, 1, baked[kind], bakedAt)
        if same and not at then return end
        if not same and size[kind] - length + #rec > FD_PLAYER then return end
        if at then CS:CountFD(kind, list, at, -1) elseif bakedAt then CS:CountFD(kind, baked[kind], bakedAt, -1) end
        if same then
            size[kind], put[kind][key] = size[kind] - length, false
            CS:CountFD(kind, baked[kind], bakedAt, 1)
            return
        end
        size[kind] = size[kind] - length + #rec
        -- as Take: in its place when as long, else last
        if at and length == #rec then
            put[kind][key] = rec
        else
            if at then put[kind][key] = false end
            last[kind][#last[kind] + 1] = rec
        end
        CS:CountFD(kind, rec, 1, 1)
        if rec[head] > 0 then
            if finds then finds[FindKey(kind, rec, 1)] = true end
            if reading then reading[FindKey(kind, rec, 1)] = true end
        end
    end
    for npc, c in pairs(npcs) do
        local kept = Kept(c.items, npc)
        if kept then Store("creatures", Record(kept, npc, rev, c.opened)) end
    end
    for _, kind in ipairs({ "k", "g" }) do
        for id, e in pairs(gather[kind] or {}) do
            local kept = Kept(e.i, id, kind)
            if kept then Store("gathered", Record(kept, kind, id, e.p, rev, e.k)) end
        end
    end
    for kind, head in pairs(HEAD) do
        if next(put[kind]) or last[kind][1] then
            local list, out, i = peer[kind], {}, 1
            local function Add(from, first, length)
                for j = first, first + length - 1 do out[#out + 1] = from[j] end
            end
            while list[i] do
                local length = head + 2 * list[i + head - 1]
                local rec = put[kind][Key(kind, list, i)]
                if rec == nil then Add(list, i, length) elseif rec then Add(rec, 1, #rec) end
                i = i + length
            end
            for _, rec in ipairs(last[kind]) do Add(rec, 1, #rec) end
            peer[kind] = out
        end
    end
    peer.rev, peer.at = rev, time()
    TrimFD(origin)
    CS:CountsChanged(false, "fd", true)
end

-- A player's records as tables, to pass on: { [npc] = { opened, items } } and { k, g = { [id] = { p, k, i, r } } }
function Listener.UnpackFD(peer)
    local counts, gather = {}, { k = {}, g = {} }
    local function Items(list, first, n)
        local items = {}
        for j = first, first + 2 * n - 2, 2 do items[list[j]] = list[j + 1] end
        return items
    end
    local list, i = peer.creatures, 1
    while list[i] do
        local n = list[i + 3]
        counts[list[i]] = { opened = list[i + 2], items = Items(list, i + 4, n), r = list[i + 1] }
        i = i + 4 + 2 * n
    end
    list, i = peer.gathered, 1
    while list[i] do
        local n = list[i + 5]
        gather[list[i]][list[i + 1]] = { p = list[i + 2], k = list[i + 4], i = Items(list, i + 6, n), r = list[i + 3] }
        i = i + 6 + 2 * n
    end
    return counts, gather
end

-- A player as shown, to pass on whole: the built-in records, with ours in their place. Nil when there is neither
function Listener.FullFD(origin)
    local peer, baked = CS.data.bridges.fdSaved[origin], Baked(origin)
    if not peer then return baked end
    local full = { rev = peer.rev, creatures = {}, gathered = {} }
    for kind, head in pairs(HEAD) do
        local out, over = full[kind], {}
        local function Copy(list, i, length)
            for j = i, i + length - 1 do out[#out + 1] = list[j] end
        end
        local list, i = peer[kind], 1
        while list[i] do
            local length = head + 2 * list[i + head - 1]
            over[Key(kind, list, i)] = true
            Copy(list, i, length)
            i = i + length
        end
        list, i = baked and baked[kind] or {}, 1
        while list[i] do
            local length = head + 2 * list[i + head - 1]
            if not over[Key(kind, list, i)] then Copy(list, i, length) end
            i = i + length
        end
    end
    return full
end

local function IsRealRecord(list, kind, i)
    return CS.IsRealId(list[kind == "creatures" and i or i + 1], list[i] == "g")
end

-- False for a list that isn't whole records: walking it would never end, or stop every lookup with an error. Also
-- whether one has a false id
local function Whole(list, kind)
    if type(list) ~= "table" then return false end
    local head, i, last, odd = HEAD[kind], 1, #list, false
    while i <= last do
        local n = list[i + head - 1]
        if type(n) ~= "number" or n < 0 or n ~= math.floor(n) or type(list[i + head - 2]) ~= "number"
            or type(list[i + REV[kind]]) ~= "number" then return false end
        if kind == "gathered" and list[i] ~= "k" and list[i] ~= "g" then return false end
        odd = odd or not IsRealRecord(list, kind, i)
        for j = i + head, i + head + 2 * n - 1, 2 do odd = odd or not CS.IsRealId(list[j]) end
        i = i + head + 2 * n
    end
    return i == last + 1, odd
end

-- The list without the records and items that have one: versions to 1.13.9 took them from copies joined out of two
local function WithoutFalseIds(list, kind)
    local head, out, i = HEAD[kind], {}, 1
    while list[i] do
        local items, last = i + head, i + head + 2 * list[i + head - 1] - 1
        if IsRealRecord(list, kind, i) then
            for j = i, items - 1 do out[#out + 1] = list[j] end
            local count, n = #out, 0
            for j = items, last, 2 do
                if CS.IsRealId(list[j]) then out[#out + 1], out[#out + 2], n = list[j], list[j + 1], n + 1 end
            end
            out[count] = n
        end
        i = last + 1
    end
    return out
end

-- A player we hold, compared with a new release's built-in copy: the built-in record arrives over ours (Newer), and
-- ours goes where what shows then is the built-in one
local function Recheck(origin, peer)
    peer.rev = math.max(peer.rev, CS:BakedRev(origin))
    local baked = Baked(origin)
    if not baked then return end
    Overlay(origin, peer, -1)
    for kind, head in pairs(HEAD) do
        local list, kept, i = peer[kind], {}, 1
        local other = baked[kind]
        while list[i] do
            local length = head + 2 * list[i + head - 1]
            local at = BakedAt(baked, kind, list[i], list[i + 1])
            local keep = { unpack(list, i, i + length - 1) }
            if at then
                keep = Newer(kind, other, at, list, i, true) or keep
                if Same(kind, keep, 1, other, at) then keep = nil end
            end
            for j = 1, keep and #keep or 0 do kept[#kept + 1] = keep[j] end
            i = i + length
        end
        peer[kind] = kept
    end
    Overlay(origin, peer, 1)
end

-- A whole player, as 1.7.0 and earlier save them, joins the one we hold, each record arriving over the one shown
local function Merge(origin, whole)
    local saved = CS.data.bridges.fdSaved
    local peer = saved[origin]
    if not peer then
        peer = { rev = CS:BakedRev(origin), creatures = {}, gathered = {} }
        saved[origin] = peer
    end
    Overlay(origin, peer, -1)
    local at = math.max(peer.at or 0, whole.at or 0)
    peer.rev, peer.at = math.max(peer.rev, whole.rev), at > 0 and at or nil
    local baked = Baked(origin)
    for kind, head in pairs(HEAD) do
        local ours = peer[kind]
        local held, taken, theirs = {}, {}, {}
        local i = 1
        while ours[i] do
            held[Key(kind, ours, i)] = i
            i = i + head + 2 * ours[i + head - 1]
        end
        local list = whole[kind]
        i = 1
        while list[i] do
            local length, key = head + 2 * list[i + head - 1], Key(kind, list, i)
            local bakedAt = baked and BakedAt(baked, kind, list[i], list[i + 1])
            local shown, j = ours, held[key]
            if not j and bakedAt then shown, j = baked[kind], bakedAt end
            local new = not taken[key]
                and (j and Newer(kind, list, i, shown, j, true) or not j and { unpack(list, i, i + length - 1) })
            if new then
                taken[key] = true
                if not (bakedAt and Same(kind, new, 1, baked[kind], bakedAt)) then
                    for m = 1, #new do theirs[#theirs + 1] = new[m] end
                end
            end
            i = i + length
        end
        local merged = {}
        i = 1
        while ours[i] do
            local length = head + 2 * ours[i + head - 1]
            if not taken[Key(kind, ours, i)] then
                for m = i, i + length - 1 do merged[#merged + 1] = ours[m] end
            end
            i = i + length
        end
        for m = 1, #theirs do merged[#merged + 1] = theirs[m] end
        peer[kind] = merged
    end
    Overlay(origin, peer, 1)
end

-- At login: damaged players are left out; after a new release ours are compared with its built-in ones; whole players
-- 1.7.0 and earlier saved (fdLists) join ours, and so do 1.4.0's, a table for every record (fd). Both stay empty, so
-- going back to those versions finds nothing to misread
function Listener.Compact()
    local b = CS.data.bridges
    for _, book in ipairs({ b.dt, b.dtSkins }) do
        for npc in pairs(book) do
            if not CS.IsRealId(npc) then book[npc] = nil end
        end
    end
    local function Valid(peer)
        if type(peer) ~= "table" then return false end
        for kind in pairs(HEAD) do
            local whole, odd = Whole(peer[kind], kind)
            if not whole then return false end
            if odd then peer[kind] = WithoutFalseIds(peer[kind], kind) end
        end
        peer.rev, peer.at = tonumber(peer.rev) or 0, tonumber(peer.at)
        return true
    end
    for origin, peer in pairs(b.fdSaved) do
        if not Valid(peer) then b.fdSaved[origin] = nil end
    end
    local stamp = CS.BUILTIN_PLAYERS_STAMP or 0
    if b.fdStamp ~= stamp then
        for origin, peer in pairs(b.fdSaved) do Recheck(origin, peer) end
        b.fdStamp = stamp
    end
    for origin, peer in pairs(b.fdLists) do
        if Valid(peer) then Merge(origin, peer) end
    end
    wipe(b.fdLists)
    local function Table(t) return type(t) == "table" and t or {} end
    local function Good(id, e)
        if type(id) ~= "number" or type(e) ~= "table" or type(e.k) ~= "number" or type(e.r or 0) ~= "number"
            or type(e.p or "") ~= "string" or type(e.i or {}) ~= "table" then return false end
        for item, n in pairs(e.i or {}) do
            if type(item) ~= "number" or type(n) ~= "number" then return false end
        end
        return true
    end
    for origin, old in pairs(b.fd) do
        if type(old) == "table" then
            local whole = { rev = tonumber(old.rev) or 0, at = tonumber(old.at) or time(), creatures = {}, gathered = {} }
            local function Add(list, rec)
                for j = 1, #rec do list[#list + 1] = rec[j] end
            end
            for npc, e in pairs(Table(old.npcs)) do
                if Good(npc, e) then Add(whole.creatures, Record(e.i or {}, npc, e.r or 0, e.k)) end
            end
            for _, kind in ipairs({ "k", "g" }) do
                for id, e in pairs(Table(Table(old.gather)[kind])) do
                    if Good(id, e) then Add(whole.gathered, Record(e.i or {}, kind, id, e.p or "Chest", e.r or 0, e.k)) end
                end
            end
            if Valid(whole) then Merge(origin, whole) end
        end
    end
    wipe(b.fd)
end

-- Room for one more relayed player ("f") or install ("t") without pushing out one we hold, or for one only one not
-- heard from for a week
function Listener.HasRoom(kind)
    local n = 0
    if kind == "f" then
        if GetTime() - roomAt > 60 then
            local oldest = math.huge
            -- one with no records of its own is never pushed out
            for _, peer in pairs(CS.data.bridges.fdSaved) do
                local size = Size(peer)
                n = n + size
                if size > 0 then oldest = math.min(oldest, peer.at or 0) end
            end
            roomAt, room = GetTime(), n < FD_MAX or time() - oldest > FD_STALE
        end
        return room
    end
    if GetTime() - dtRoomAt > 60 then
        local _, last, total = DTHeld()
        local oldest = math.huge
        for _, at in pairs(last) do oldest = math.min(oldest, at) end
        dtRoomAt, dtRoom = GetTime(), total < DT_MAX or time() - oldest > DT_STALE
    end
    return dtRoom
end

-- Whether we hold counts of a Drop Tables install
function Listener.HoldsDT(origin)
    return dtKnown[origin] == true
end

-- The player who answered for a Drop Tables install this session, or nil
function Listener.DTSender(origin)
    return dtSenders[origin]
end

-- After a reset: whom we asked, and who had nothing for what we held then
function Listener.ForgetAsked()
    wipe(dtAsked)
    wipe(dtKnown)
    dtRoomAt = -math.huge
    wipe(fdNothing)
    finds, reading = nil, nil
end

function Listener:ConsiderFD(origin, rev, sender)
    rev = tonumber(rev)
    if not rev or rev > CS.FD_REV_MAX or not origin or #origin > 20 or not sender then return end
    local peer = CS.data.bridges.fdSaved[origin]
    local known = peer and peer.rev or math.max(CS:BakedRev(origin), fdNothing[origin] or 0)
    if rev <= known then return end
    local now, active = GetTime(), 0
    for o, p in pairs(fdPending) do
        if now - p.t > FD_TIMEOUT then fdPending[o] = nil else active = active + 1 end
    end
    if fdPending[origin] or active >= FD_PENDING then return end
    -- those built into the release are no strangers: a new install would get only three a day updated from each sender
    if not peer and not (Listener.HasRoom("f") and (CS:BakedRev(origin) > 0 or CS.AllowNewPeer("fd:" .. sender, 3))) then return end
    fdPending[origin] = { from = sender, t = now, held = peer ~= nil }
    Enqueue(FD_PREFIX, "WHISPER", sender, "1W^" .. origin .. "^" .. known)
end

-- Only records from the player we asked count, and only until the transfer ends or goes quiet
local function Asked(origin, sender)
    local wait = fdPending[origin]
    return wait and wait.from == sender and wait or nil
end

local fdKinds = {
    H = function(self, origin, rest, sender) self:ConsiderFD(origin, rest:match("^(%d+)"), sender) end,
    R = function(_, origin, rest, sender)
        local wait = Asked(origin, sender)
        if not wait then return end
        wait.t = GetTime()
        local saved = CS.data.bridges.fdSaved
        -- their copy was dropped since we asked, and these records are only what was newer than it
        if wait.held and not saved[origin] then return end
        local rec = Listener.ParseFD(rest)
        if rec then FDStore(origin, rec) end
        wait.held = saved[origin] ~= nil
    end,
    E = function(_, origin, rest, sender)
        local wait = Asked(origin, sender)
        if not wait then return end
        fdPending[origin] = nil
        local peer, rev = CS.data.bridges.fdSaved[origin], tonumber(rest)
        if rev and rev > CS.FD_REV_MAX then rev = nil end
        if peer and rev then
            peer.rev = math.max(peer.rev, rev)
        elseif rev and not wait.held then
            fdNothing[origin] = math.max(rev, fdNothing[origin] or 0)
        end
        TrimFD(origin)
        CS:Debug("received loot counts from %s", CS:DebugPlayer(sender))
    end,
}
fdKinds.A = fdKinds.H

function Listener:HandleFD(payload, sender, chatType)
    local kind, origin, rest = payload:match("^(%a)%^([^%^]+)%^?(.*)$")
    local handle = kind and fdKinds[kind]
    if handle then handle(self, origin, rest, sender, chatType) end
end

local PIECE = { ["1"] = "whole", ["2"] = "first", ["3"] = "middle", ["4"] = "last" }
local MAX_PIECES = 16

function Listener:OnFD(msg, chatType, sender)
    local piece = PIECE[msg:sub(1, 1)]
    if not piece then return end
    local key, body = sender .. "\0" .. chatType, msg:sub(2)
    if piece == "whole" or piece == "first" then
        fdBuffers[key] = nil
        if piece == "whole" then
            self:HandleFD(body, sender, chatType)
            return
        end
        -- a sender who never finishes holds no memory for long
        local now, open = GetTime(), 0
        for k, b in pairs(fdBuffers) do
            if now - b.at > FD_BUFFER_TTL then fdBuffers[k] = nil else open = open + 1 end
        end
        if open < FD_BUFFERS then fdBuffers[key] = { body, at = now } end
        return
    end
    local parts = fdBuffers[key]
    if not parts or #parts >= MAX_PIECES then
        fdBuffers[key] = nil
        return
    end
    parts[#parts + 1] = body
    if piece == "last" then
        fdBuffers[key] = nil
        self:HandleFD(table.concat(parts), sender, chatType)
    end
end

-- Both ------------------------------------------------------------------------

function Listener:CHAT_MSG_ADDON(_, prefix, msg, chatType, sender)
    if CS.IsSecret(prefix, msg, chatType, sender) or type(msg) ~= "string" or type(sender) ~= "string" then return end
    if chatType ~= "CHANNEL" and (prefix == DT_PREFIX or prefix == FD_PREFIX) then CS.Reachable(sender) end
    if prefix == DT_PREFIX and DTEnabled() then
        self:OnDT(msg, chatType, sender)
    elseif prefix == FD_PREFIX and FDEnabled() and sender ~= UnitName("player") then
        self:OnFD(msg, chatType, sender)
    end
end

function Listener:PLAYER_TARGET_CHANGED()
    local npc = NpcFromGUID(UnitGUID("target"))
    if npc then self:AskDT(npc) end
end

function Listener:Tick()
    if dtWaiting[1] and GetTime() - dtLast >= DT_GAP then self:AskDT(table.remove(dtWaiting, 1)) end
    if not dtWaiting[1] and self.ticker then
        self:CancelTimer(self.ticker)
        self.ticker = nil
    end
end

-- Joins or leaves the two hidden channels as the settings say: leaves at once, joins at most once a minute, as Share
-- does; CS.JoinHidden waits until either is safe
local APPLY_GAP = 60
local lastJoin = -APPLY_GAP
function Listener:Apply()
    if self.pendingJoin then
        self:CancelTimer(self.pendingJoin)
        self.pendingJoin = nil
    end
    if not DTEnabled() and dtName then
        CS.LeaveHidden(dtName)
        dtChannel, dtName = nil, nil
    end
    if not FDEnabled() and fdAsked then
        CS.LeaveHidden(FD_CHANNEL)
        fdChannel, fdAsked = nil, false
    end
    local joinDT, joinFD = DTEnabled() and not dtName, FDEnabled() and not fdAsked
    if not joinDT and not joinFD then return end
    local wait = lastJoin + APPLY_GAP - GetTime()
    if wait > 0 then
        self.pendingJoin = self:ScheduleTimer("Apply", wait)
        return
    end
    lastJoin = GetTime()
    if joinDT then
        dtName = DTChannel()
        -- the plain one, joined by 1.4.0, lasts a /reload; Drop Tables itself leaves it when loaded
        if dtName ~= DT_OLD_CHANNEL and CS.ChannelNumber(DT_OLD_CHANNEL) and not C_AddOns.IsAddOnLoaded("DropTables") then
            CS.LeaveHidden(DT_OLD_CHANNEL)
        end
        local name = dtName
        CS.JoinHidden(name, function(id)
            dtChannel = id
            CS.HideChannel(name)
        end)
    end
    if joinFD then
        fdAsked = true
        CS.JoinHidden(FD_CHANNEL, function(id)
            fdChannel = id
            CS.HideChannel(FD_CHANNEL)
        end)
    end
end

-- Counts not refreshed in a month go at login
function Listener.Prune()
    local now, b = time(), CS.data.bridges
    for npc, origins in pairs(b.dt) do
        for origin, entry in pairs(origins) do
            entry.at = entry.at or now
            if now - entry.at > CS.PEER_MAX_AGE then origins[origin] = nil else dtKnown[origin] = true end
        end
        if not next(origins) then b.dt[npc] = nil end
    end
    for npc, origins in pairs(b.dtSkins) do
        for origin, entry in pairs(origins) do
            if now - (entry.at or now) > CS.PEER_MAX_AGE then origins[origin] = nil end
        end
        if not next(origins) then b.dtSkins[npc] = nil end
    end
    for origin, peer in pairs(b.fdSaved) do
        peer.at = peer.at or now
        if now - peer.at > CS.PEER_MAX_AGE then Drop(origin) end
    end
    TrimFD()
    CS:CountsChanged()
end

-- Install ids and mobs held, for /cs stats
function Listener:Stats()
    local dtInstalls, fdPeers = {}, 0
    for _, origins in pairs(CS.data.bridges.dt) do
        for o in pairs(origins) do dtInstalls[o] = true end
    end
    for _ in pairs(CS.data.bridges.fdSaved) do fdPeers = fdPeers + 1 end
    local n = 0
    for _ in pairs(dtInstalls) do n = n + 1 end
    return n, fdPeers
end

function Listener:OnEnable()
    if not CS.data.dtInstall then
        local parts = {}
        for i = 1, 4 do parts[i] = ("%04x"):format(math.random(0, 0xffff)) end
        CS.data.dtInstall = table.concat(parts)
    end
    Listener.Prune()
    C_ChatInfo.RegisterAddonMessagePrefix(DT_PREFIX)
    C_ChatInfo.RegisterAddonMessagePrefix(FD_PREFIX)
    self:RegisterEvent("CHAT_MSG_ADDON")
    self:RegisterEvent("PLAYER_TARGET_CHANGED")
    self:ScheduleTimer("Apply", 10)
end
