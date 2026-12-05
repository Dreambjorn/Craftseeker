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
    Enqueue(DT_PREFIX, "CHANNEL", dtChannel, DTQuestion(npc))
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
        CS:Debug("Skinning counts for %s received from %s", CS:DebugCreature(npc), CS:DebugPlayer(sender))
        return
    end
    DTStore(origin, npc, recs)
    CS:Debug("Loot counts for %s received from %s", CS:DebugCreature(npc), CS:DebugPlayer(sender))
    if not question or question.from[origin] then return end
    question.from[origin] = true
    question.answers = question.answers + 1
    -- enough installs or corpses: ask the others not to answer
    local enough = question.answers >= DT_ANSWERS or DTSample(npc) >= DT_ENOUGH
    if enough and not question.calledOff and dtChannel then
        question.calledOff = true
        Enqueue(DT_PREFIX, "CHANNEL", dtChannel, ("C|%s|%s"):format(CS.data.dtInstall, CS.Base36(npc)))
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
    if not id or not rev or rev > CS.FD_REV_MAX or not k or k < 0 or k > 1000000 or k ~= math.floor(k) then return nil end
    if gather and not prof then
        for _, v in ipairs(f) do
            if v == "Mining" or v == "Herbalism" or v == "Cultivation" or v == "Chest" then prof = v end
        end
    end
    local items = {}
    for entry in f[10]:gmatch("[^,]+") do
        local id, drops = entry:match("^(%d+):(%d+):%d+$")
        id, drops = tonumber(id), tonumber(drops)
        if not id or not drops or drops > k then return nil end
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
local HEAD = CS.FD_HEAD

-- Where a list holds a creature (a), or a corpse or node (a its kind, b its id), and how long that record is
local function Find(list, kind, a, b)
    local head, i = HEAD[kind], 1
    while list[i] do
        local length = head + 2 * list[i + head - 1]
        if list[i] == a and (kind == "creatures" or list[i + 1] == b) then return i, length end
        i = i + length
    end
end

-- Creatures, and nodes as "g" .. id, another loot addon's player found something counted on: read once when first
-- asked, then kept up by Put. One whose player is dropped stays until the next login, or until all are, as by a reset
local finds
function Listener.HasFinds(npc)
    local lists = CS.data.bridges.fdLists
    if not finds or not next(lists) then
        finds = {}
        for _, peer in pairs(lists) do
            local list, i = peer.creatures, 1
            while list[i] do
                if list[i + 3] > 0 then finds[list[i]] = true end
                i = i + 4 + 2 * list[i + 3]
            end
            list, i = peer.gathered, 1
            while list[i] do
                if list[i + 5] > 0 then finds[list[i] == "k" and list[i + 1] or "g" .. list[i + 1]] = true end
                i = i + 6 + 2 * list[i + 5]
            end
        end
    end
    return finds[npc] == true
end

-- The record in the list from here on, in place of the one held; false when the player has no room left for it. Finds
-- of nothing are left out: they say nothing the times don't
local function Put(list, kind, at, length, items, ...)
    local rec, n = { ... }, 0
    local head = #rec + 1
    for item, count in pairs(items) do
        if count > 0 then
            n = n + 1
            rec[head + 2 * n - 1], rec[head + 2 * n] = item, count
        end
    end
    rec[head] = n
    local last = #list
    if last - (at and length or 0) + #rec > FD_PLAYER then return false end
    if at then
        CS:CountFD(kind, list, at, -1)
        if length ~= #rec then
            -- out of the list, and the new one goes last
            for j = at + length, last do list[j - length] = list[j] end
            for j = last, last - length + 1, -1 do list[j] = nil end
            at = last - length + 1
        end
    else
        at = last + 1
    end
    for j = 1, #rec do list[at + j - 1] = rec[j] end
    CS:CountFD(kind, list, at, 1)
    if finds and n > 0 then finds[kind == "creatures" and rec[1] or rec[1] == "k" and rec[2] or "g" .. rec[2]] = true end
    return true
end

-- 1.4.0 and earlier pass a record of more than 300 tries on cut to 300, its finds rounded, some to none: a fuller one
-- we have stays, whatever its revision
local OLD_CAP = 300
local function IsCut(k, held)
    return k == OLD_CAP and held > OLD_CAP
end

-- Every record of a player into the totals, or out of them
local function CountAll(peer, sign)
    for kind, head in pairs(HEAD) do
        local list, i = peer[kind], 1
        while list[i] do
            CS:CountFD(kind, list, i, sign)
            i = i + head + 2 * list[i + head - 1]
        end
    end
end

-- A player whose copy of ours came or went: the built-in one, if any, counts only while there is none
local function CountBaked(origin, sign)
    local baked = CS:CountsFD() and CS:BakedPlayer(origin)
    if baked then CountAll(baked, sign) end
end

local function Size(peer)
    return #peer.creatures + #peer.gathered
end

local roomAt, room = -math.huge, false -- an answer a digest of hundreds of players asks for again and again
local function RoomChanged() roomAt = -math.huge end

-- Past FD_MAX the players heard from least recently go, never the one that just arrived
local function TrimFD(keep)
    local lists, order, total = CS.data.bridges.fdLists, {}, 0
    for origin, peer in pairs(lists) do
        order[#order + 1], total = origin, total + Size(peer)
    end
    RoomChanged()
    if total <= FD_MAX then return end
    table.sort(order, function(a, b)
        local x, y = lists[a].at or 0, lists[b].at or 0
        if x ~= y then return x < y end
        return a < b
    end)
    for _, origin in ipairs(order) do
        if total <= FD_MAX then break end
        if origin ~= keep then
            total = total - Size(lists[origin])
            CountAll(lists[origin], -1)
            lists[origin] = nil
            CountBaked(origin, 1)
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
    local lists = CS.data.bridges.fdLists
    local peer, new = lists[origin], false
    if not peer then
        -- it starts from the built-in copy, which counts already: only what is newer was asked for
        peer, new = CS:BakedPlayer(origin) or { rev = 0, creatures = {}, gathered = {} }, true
        lists[origin] = peer
    end
    local stored
    if rec.gather then
        local at, length = Find(peer.gathered, "gathered", rec.gather, rec.id)
        if at and peer.gathered[at + 3] > rec.rev then return end
        -- no name: its language is unknown, and the built-in data or QuestieDB names the node
        stored = Put(peer.gathered, "gathered", at, length, kept, rec.gather, rec.id, rec.prof, rec.rev, rec.k)
    else
        local at, length = Find(peer.creatures, "creatures", rec.npc)
        if at and peer.creatures[at + 1] > rec.rev then return end
        stored = Put(peer.creatures, "creatures", at, length, kept, rec.npc, rec.rev, rec.k)
    end
    peer.at = time()
    if new then TrimFD(origin) end
    if stored then CS:CountsChanged(false, "fd", true) end
end

-- A player's records relayed by a Craftseeker user replace what we hold of them, as their own transfer would
function Listener.StoreFD(origin, rev, npcs, gather)
    local lists = CS.data.bridges.fdLists
    local held = lists[origin]
    if (held and held.rev or CS:BakedRev(origin)) >= rev or not held and not Listener.HasRoom("f") then return end
    if held then CountAll(held, -1) else CountBaked(origin, -1) end
    local peer = { rev = rev, at = time(), creatures = {}, gathered = {} }
    local before = held
    -- takes our own record over a cut one; the built-in player is read only when a record may be cut
    local function Fuller(kind, k, a, b)
        if k ~= OLD_CAP then return false end
        before = before or CS:BakedPlayer(origin) or { creatures = {}, gathered = {} }
        local list, head = before[kind], HEAD[kind]
        local at, length = Find(list, kind, a, b)
        if not at or not IsCut(k, list[at + head - 2]) then return false end
        local items = {}
        for j = at + head, at + length - 2, 2 do items[list[j]] = list[j + 1] end
        return Put(peer[kind], kind, nil, nil, items, unpack(list, at, at + head - 2))
    end
    for npc, c in pairs(npcs) do
        local kept = Kept(c.items, npc)
        if kept and not Fuller("creatures", c.opened, npc) then
            Put(peer.creatures, "creatures", nil, nil, kept, npc, rev, c.opened)
        end
    end
    for _, kind in ipairs({ "k", "g" }) do
        for id, e in pairs(gather[kind] or {}) do
            if not Fuller("gathered", e.k, kind, id) then
                Put(peer.gathered, "gathered", nil, nil, e.i or {}, kind, id, e.p, rev, e.k)
            end
        end
    end
    lists[origin] = peer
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

-- False for a list that isn't whole records: walking it would never end, or stop every lookup with an error
local function Whole(list, kind)
    if type(list) ~= "table" then return false end
    local head, i, last = HEAD[kind], 1, #list
    while i <= last do
        local n = list[i + head - 1]
        if type(n) ~= "number" or n < 0 or n ~= math.floor(n) or type(list[i + head - 2]) ~= "number" then return false end
        if kind == "gathered" and list[i] ~= "k" and list[i] ~= "g" then return false end
        i = i + head + 2 * n
    end
    return i == last + 1
end

-- A list with each record's newer copy from another added: all of other's, and ours that are newer or missing there
local function Newer(ours, other, kind)
    local head, at = HEAD[kind], {}
    local function Key(list, i) return kind == "creatures" and list[i] or list[i] .. list[i + 1] end
    local rev = kind == "creatures" and 1 or 3
    local out = {}
    local function Copy(list, i)
        for j = i, i + head + 2 * list[i + head - 1] - 1 do out[#out + 1] = list[j] end
    end
    local i = 1
    while ours[i] do
        at[Key(ours, i)] = i
        i = i + head + 2 * ours[i + head - 1]
    end
    i = 1
    while other[i] do
        local key = Key(other, i)
        local mine = at[key]
        if mine and (ours[mine + rev] >= other[i + rev] or IsCut(other[i + head - 2], ours[mine + head - 2])) then
            Copy(ours, mine)
        else
            Copy(other, i)
        end
        at[key] = nil
        i = i + head + 2 * other[i + head - 1]
    end
    for _, mine in pairs(at) do Copy(ours, mine) end
    return out
end

-- Players saved by 1.4.0 and earlier, a table for every record, go into the lists, record by record: either copy may
-- hold newer ones after a while on the older version. A damaged player is left out. A player older than the copy built
-- into this release takes its newer records, so nothing this account holds is lost
function Listener.Compact()
    local b = CS.data.bridges
    local lists = b.fdLists
    for origin, peer in pairs(lists) do
        if type(peer) == "table" and Whole(peer.creatures, "creatures") and Whole(peer.gathered, "gathered") then
            peer.rev, peer.at = tonumber(peer.rev) or 0, tonumber(peer.at)
        else
            lists[origin] = nil
        end
    end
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
        local peer = lists[origin]
        local merge = peer ~= nil
        if type(old) == "table" then
            if not peer then
                CountBaked(origin, -1)
                peer = { rev = 0, creatures = {}, gathered = {} }
                lists[origin] = peer
            end
            peer.rev = math.max(peer.rev, tonumber(old.rev) or 0)
            peer.at = math.max(peer.at or 0, tonumber(old.at) or time())
            for npc, e in pairs(Table(old.npcs)) do
                if Good(npc, e) then
                    local at, length
                    if merge then at, length = Find(peer.creatures, "creatures", npc) end
                    if not at or peer.creatures[at + 1] <= (e.r or 0) then
                        Put(peer.creatures, "creatures", at, length, e.i or {}, npc, e.r or 0, e.k)
                    end
                end
            end
            for _, kind in ipairs({ "k", "g" }) do
                for id, e in pairs(Table(Table(old.gather)[kind])) do
                    if Good(id, e) then
                        local at, length
                        if merge then at, length = Find(peer.gathered, "gathered", kind, id) end
                        if not at or peer.gathered[at + 3] <= (e.r or 0) then
                            Put(peer.gathered, "gathered", at, length, e.i or {}, kind, id, e.p or "Chest", e.r or 0, e.k)
                        end
                    end
                end
            end
        end
    end
    wipe(b.fd)
    for origin, baked in pairs(CS.BUILTIN_PLAYERS or {}) do
        local peer = lists[origin]
        if peer and peer.rev < baked[1] then
            local newer = CS:BakedPlayer(origin)
            CountAll(peer, -1)
            peer.creatures = Newer(peer.creatures, newer.creatures, "creatures")
            peer.gathered = Newer(peer.gathered, newer.gathered, "gathered")
            peer.rev = baked[1]
            CountAll(peer, 1)
        end
    end
end

-- Room for one more relayed player ("f") or install ("t") without pushing out one we hold, or for one only one not
-- heard from for a week
function Listener.HasRoom(kind)
    local n = 0
    if kind == "f" then
        if GetTime() - roomAt > 60 then
            local oldest = math.huge
            for _, peer in pairs(CS.data.bridges.fdLists) do
                n, oldest = n + Size(peer), math.min(oldest, peer.at or 0)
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
end

function Listener:ConsiderFD(origin, rev, sender)
    rev = tonumber(rev)
    if not rev or rev > CS.FD_REV_MAX or not origin or #origin > 20 or not sender then return end
    local peer = CS.data.bridges.fdLists[origin]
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
        local lists = CS.data.bridges.fdLists
        -- their copy was dropped since we asked, and these records are only what was newer than it
        if wait.held and not lists[origin] then return end
        local rec = Listener.ParseFD(rest)
        if rec then FDStore(origin, rec) end
        wait.held = lists[origin] ~= nil
    end,
    E = function(_, origin, rest, sender)
        local wait = Asked(origin, sender)
        if not wait then return end
        fdPending[origin] = nil
        local peer, rev = CS.data.bridges.fdLists[origin], tonumber(rest)
        if rev and rev > CS.FD_REV_MAX then rev = nil end
        if peer and rev then
            peer.rev = math.max(peer.rev, rev)
        elseif rev and not wait.held then
            fdNothing[origin] = math.max(rev, fdNothing[origin] or 0)
        end
        TrimFD(origin)
        CS:Debug("Loot counts received from %s", CS:DebugPlayer(sender))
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
    for origin, peer in pairs(b.fdLists) do
        peer.at = peer.at or now
        if now - peer.at > CS.PEER_MAX_AGE then b.fdLists[origin] = nil end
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
    for _ in pairs(CS.data.bridges.fdLists) do fdPeers = fdPeers + 1 end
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
