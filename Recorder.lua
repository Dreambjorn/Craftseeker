-- Craftseeker: records where reagents came from (vendors, loot, gathering, fishing)
local _, CS = ...
local Recorder = CS:NewModule("Recorder", "AceEvent-3.0")

local guidNames, guidCount = {}, 0 -- creature GUID -> name, from target and mouseover; also marks creatures learned
local lastCast                     -- what the last opening or gathering cast was sent at, e.g. "Copper Vein"
local lootCounted = false          -- LOOT_READY can fire more than once for one loot window

-- Recipes learned with no trainer, recipe item or quest: a book on the ground (Felcloth Bag) or an NPC's gossip. Every
-- recipe item teaches through one use spell (ItemXItemEffect), so its cast tells those apart; an object names itself
-- only in its tooltip, without a GUID on Forever, so the last one hovered names it
local RECIPE_ITEM_USE = 402265
local LEARN_GRACE, OBJECT_GRACE = 3, 30
local trainerOpen, gossipOpen = false, false
local itemUsedAt, questDoneAt, trainerClosedAt = -LEARN_GRACE, -LEARN_GRACE, -LEARN_GRACE
local rewardOpen = false -- a quest's reward page is open: Forever can tell of the hand-in a minute late, or never
local objectSeen -- { name, at } of the last object tooltip

local function ObjectTooltip(_, data)
    local line = type(data) == "table" and data.lines and data.lines[1]
    local name = line and CS.RealName(line.leftText)
    if name then objectSeen = { name = name, at = GetTime() } end
end

local function Bucket(itemID, kind)
    local all = CS.data.sources
    local s = all[itemID]
    if not s then
        s = {}
        all[itemID] = s
    end
    s[kind] = s[kind] or {}
    return s[kind]
end

-- A bucket keeps its BUCKET_MAX busiest places, so a reagent farmed everywhere doesn't grow without end
local BUCKET_MAX = 40
local function Bump(tbl, key)
    if not tbl[key] then
        local count, least = 0, nil
        for k, n in pairs(tbl) do
            count = count + 1
            if not least or n < tbl[least] then least = k end
        end
        if count >= BUCKET_MAX then tbl[least] = nil end
    end
    tbl[key] = (tbl[key] or 0) + 1
end

-- The zone we are in, or nil when the game names none. Right after a loading screen it may still name the last one: two
-- innkeepers were once saved where their visitors had used their hearthstones
local ARRIVING = 5
local arrivedAt = -ARRIVING
local function Zone()
    local zone = CS.ZoneHere()
    return GetTime() - arrivedAt >= ARRIVING and zone ~= "" and zone or nil
end

local function IsNPCGUID(guid)
    local kind = guid:match("^(%a+)")
    return kind == "Creature" or kind == "Vehicle"
end

local function NpcOf(guid)
    if not guid or CS.IsSecret(guid) or not IsNPCGUID(guid) then return nil end
    return tonumber((select(6, strsplit("-", guid))))
end

-- Where the player stands, in thousandths of the map; nil where the game gives no position (most instances)
local function PlayerPin()
    local map = C_Map.GetBestMapForUnit("player")
    if not map or CS.IsSecret(map) then return nil end
    local ok, pos = pcall(C_Map.GetPlayerMapPosition, map, "player")
    if not ok or not pos then return nil end
    local x, y = pos:GetXY()
    if not x or CS.IsSecret(x, y) or x <= 0 or y <= 0 then return nil end
    return { map, math.floor(x * 1000 + 0.5), math.floor(y * 1000 + 0.5) }
end
CS.PlayerPin = PlayerPin

-- What we learn about a creature the game data may leave blank: name, level range, zones and, when we stood next
-- to it (loot, a vendor or trainer window), a map pin. New facts count as news for other Craftseeker users.
local RANK_CODE = { elite = 1, rareelite = 2, worldboss = 3, rare = 4 }
local FACTION_CODE = { Alliance = 1, Horde = 2 }

-- corpseRank: a rank code read from its corpse; a look at the unit itself knows better
local function Learn(npc, name, level, near, unit, corpseRank)
    local e, news = CS.data.npcs[npc], false
    if not e then
        e, news = { z = {} }, true
        CS.data.npcs[npc] = e
    end
    name = CS.RealName(name)
    if name and e.n ~= name then e.n, news = name, true end
    if level and not CS.IsSecret(level) and level > 0 then
        if not e.lo or level < e.lo then e.lo, news = level, true end
        if not e.hi or level > e.hi then e.hi, news = level, true end
    end
    local zone = Zone()
    if zone and (near or not e.z[zone]) then
        news = news or not e.z[zone]
        e.z[zone] = (e.z[zone] or 0) + 1
    end
    if near and not e.p then
        e.p = PlayerPin()
        news = news or e.p ~= nil
    end
    -- rank (elite, rare...) from any look at the unit; faction only from a vendor or trainer we spoke to (3 neutral)
    if unit then
        local class = UnitClassification(unit)
        local rank = class and not CS.IsSecret(class) and RANK_CODE[class]
        if rank and e.r ~= rank then e.r, news = rank, true end
        if near then
            local faction = UnitFactionGroup(unit)
            local code = faction and not CS.IsSecret(faction) and FACTION_CODE[faction] or 3
            if e.f ~= code then e.f, news = code, true end
        end
    end
    if corpseRank and not e.r then e.r, news = corpseRank, true end
    if news then CS:News() end
    CS:ForgetSeenNpc(npc)
end
CS.LearnNpc = Learn

local function Remember(unit)
    local guid = UnitGUID(unit)
    if not guid or CS.IsSecret(guid) or not IsNPCGUID(guid) then return end
    if guidNames[guid] then return end
    local npc = NpcOf(guid)
    if npc and CS:IsSourceNpc(npc) then Learn(npc, UnitName(unit), UnitLevel(unit), false, unit) end
    local name = CS.RealName(UnitName(unit))
    if not name then return end
    -- session-only cache; drop it rather than let it grow all evening
    if guidCount >= 1000 then
        wipe(guidNames)
        guidCount = 0
    end
    guidNames[guid] = name
    guidCount = guidCount + 1
end

function Recorder:PLAYER_TARGET_CHANGED() Remember("target") end
function Recorder:UPDATE_MOUSEOVER_UNIT() Remember("mouseover") end

-- The bag item a cast names, the locked one first: Disenchant's target is the item's name
local function BagItemNamed(name)
    local found
    for bag = 0, NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4 do
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            local id = info and not CS.IsSecret(info.itemID) and info.itemID
            if id and C_Item.GetItemNameByID(id) == name then
                if info.isLocked then return id end
                found = found or id
            end
        end
    end
    return found
end

local disenchanting -- { id, at }: the item a Disenchant cast was sent at
local DISENCHANT = 13262 -- the only Disenchant in SpellName, build 71139

-- Profession casts that open a loot window: skinning, mining or herb gathering a corpse, or a node, and the tauren
-- Cultivation, for herbs only it can pick. Told by ID in every language (SpellEffect in build 71139: skinning, and
-- opening herb and ore locks); the English names are for any the list lacks
local GATHER_IDS = {}
for prof, ids in pairs({ Skinning = { 8613, 8617, 8618, 10768 },
    Mining = { 2575, 2576, 2577, 2578, 2579, 3564, 10248, 1235230, 1264639 },
    Herbalism = { 2366, 2368, 2369, 2371, 3570, 11993, 1235236 }, Cultivation = { 1312650 },
    Disenchanting = { DISENCHANT } }) do
    for _, id in ipairs(ids) do GATHER_IDS[id] = prof end
end
local GATHER_SPELLS = { Skinning = "Skinning", Mining = "Mining", Herbalism = "Herbalism", ["Herb Gathering"] = "Herbalism",
    Cultivation = "Cultivation" }

-- The profession a cast gathers with, or nil
local function GatherCast(spellID)
    local name = not GATHER_IDS[spellID] and C_Spell.GetSpellName(spellID)
    return GATHER_IDS[spellID] or name and not CS.IsSecret(name) and GATHER_SPELLS[name] or nil
end

-- True for a cast that opens an object: one of the many spells named Opening or Pick Lock, told by name in any language
local OPENINGS = { 3365, 1804 }
local function OpeningCast(spellID)
    local name = C_Spell.GetSpellName(spellID)
    if not name or CS.IsSecret(name) then return false end
    for _, id in ipairs(OPENINGS) do
        if name == C_Spell.GetSpellName(id) then return true end
    end
    return false
end

-- Pick Pocket opens a loot window like a corpse's, with the living creature as its source. What is left in the pocket can
-- turn up on the corpse, before its own loot or with it, so the corpse counts only once its pocket was seen emptied
local PICK_POCKET = 921
local PICK_WINDOW = 2       -- seconds from the cast being sent to its loot window
local PICK_UNITS = { "target", "mouseover", "softenemy" }
local pick                  -- { at, guid = who was marked for it } of the last Pick Pocket sent, until its loot window
local pockets = {}          -- [creature GUID] = { at, open = something may be left in its pocket }
local pocket                -- { guid, slots = those not taken yet } of the pocket whose window is open

-- The cast names who it was sent at. Of two with that name this may be the wrong one, until its window shows
local function PickSent(target)
    pick = { at = GetTime() }
    local known = target and not CS.IsSecret(target) and target
    for _, unit in ipairs(PICK_UNITS) do
        local guid, name, dead = UnitGUID(unit), UnitName(unit), UnitIsDead(unit)
        if NpcOf(guid) and not CS.IsSecret(dead) and not dead and (not known or not CS.IsSecret(name) and name == known) then
            -- another try at one already emptied gives nothing
            if not pockets[guid] then
                pockets[guid], pick.guid = { at = pick.at, open = true }, guid
            end
            return
        end
    end
end

-- The creature whose pocket this loot window shows, or nil for a corpse or anything else. A unit we can see tells by
-- being alive; one we can't, by the cast
local function PocketShown()
    for slot = 1, GetNumLootItems() do
        local source = GetLootSourceInfo(slot)
        if NpcOf(source) then
            for _, unit in ipairs(PICK_UNITS) do
                local guid, dead = UnitGUID(unit), UnitIsDead(unit)
                if not CS.IsSecret(guid) and not CS.IsSecret(dead) and guid == source then return not dead and source or nil end
            end
            return pick and GetTime() - pick.at < PICK_WINDOW and source or nil
        end
    end
end

function Recorder:UNIT_SPELLCAST_SENT(_, unit, target, _, spellID)
    if not CS.IsSecret(unit) and not CS.IsSecret(spellID) and unit == "player" and spellID == PICK_POCKET then PickSent(target) end
    -- the whole payload can be secret, and comparing a secret value errors
    if CS.IsSecret(unit) or CS.IsSecret(target) or CS.IsSecret(spellID) or unit ~= "player" then return end
    if spellID == RECIPE_ITEM_USE then itemUsedAt = GetTime() end
    -- other casts name whoever was healed or hit, which once named a chest opened just after
    if target and target ~= "" and (GatherCast(spellID) or OpeningCast(spellID)) then
        lastCast = { target = target, t = GetTime() }
    end
    if spellID == DISENCHANT and target and target ~= "" then
        local id = BagItemNamed(target)
        disenchanting = id and { id = id, at = GetTime() } or nil
    end
end

-- True when a price saved under the same discount differs, so the NPC's prices changed and the saved ones are out of
-- date. Keys are standing * unit, plus the Bartering rank for vendors (unit 10)
local function PriceChanged(prices, key, copper, unit)
    local tier = CS.PriceTier(math.floor(key / unit))
    for k, saved in pairs(prices) do
        if saved ~= copper and k % unit == key % unit and CS.PriceTier(math.floor(k / unit)) == tier then return true end
    end
    return false
end

-- What a vendor asks for slot i besides money, { kind, id, count, ... } per stack; nil when nothing or not all of it
-- reads. The game's merchant window shows at most 3 (MAX_ITEM_COST)
local MAX_COSTS = 3
local function Costs(i)
    local out = {}
    for j = 1, MAX_COSTS do
        local ok, texture, count, link = pcall(GetMerchantItemCostItem, i, j)
        if not ok then return nil end
        if texture then
            if CS.IsSecret(count, link) or type(count) ~= "number" or count < 1 or type(link) ~= "string" then
                return nil
            end
            local kind, id = "i", tonumber(link:match("item:(%d+)"))
            if not id then kind, id = "c", tonumber(link:match("currency:(%d+)")) end
            if not id then return nil end
            local n = #out
            out[n + 1], out[n + 2], out[n + 3] = kind, id, count
        end
    end
    return out[1] and out or nil
end

local function SameCosts(a, b)
    if not a or a.stack ~= b.stack or #a ~= #b then return false end
    for i = 1, #a do
        if a[i] ~= b[i] then return false end
    end
    return true
end

-- The list can still load after the window opens, and a filter can hide part of it: each change is read too. The vendor's
-- own details count once a visit
local visited
function Recorder:MERCHANT_SHOW()
    visited = nil
    self:MERCHANT_UPDATE()
end

function Recorder:MERCHANT_UPDATE()
    local vendor = UnitName("npc")
    if not vendor or CS.IsSecret(vendor) then return end
    local npc = NpcOf(UnitGUID("npc"))
    local real = CS.RealName(vendor) -- the one name saved as the vendor's own; a source text may do with less
    vendor = real or npc and (CS:NpcName(npc) or "NPC #" .. npc) or vendor
    local key = vendor .. " (" .. (Zone() or "?") .. ")"
    local changed, sells = false, false
    -- the game shows prices after our discounts, so each is kept with what they depend on
    local standing = UnitReaction("npc", "player")
    local at = not CS.IsSecret(standing) and standing and standing * 10 + CS.Bartering() or nil
    for i = 1, GetMerchantNumItems() do
        local itemID = GetMerchantItemID(i)
        -- only reagents and recipe items; the price covers the whole stack the vendor sells, e.g. 5 for x
        if itemID and (CS.usedIn[itemID] or CS.recipeItems[itemID]) then
            CS:ProveItem(itemID)
            local ok, info = pcall(C_MerchantFrame.GetItemInfo, i)
            local copper, stack = ok and info and info.price, ok and info and math.max(info.stackCount or 1, 1) or 1
            -- stock that sells out and restocks; -1 is none
            local stock = ok and info and info.numAvailable
            local limited = type(stock) == "number" and not CS.IsSecret(stock) and stock >= 0 or nil
            if CS.usedIn[itemID] then
                Bucket(itemID, "vendor")[key] = copper and math.floor(copper / stack + 0.5) or 0
                Bucket(itemID, "vendorAt")[key] = at
            end
            if npc and copper and copper > 0 then
                sells = true
                local prices = CS.data.prices[itemID] or {}
                CS.data.prices[itemID] = prices
                local old = prices[npc]
                local s = old and old[2] == stack and old.s or {}
                if at and PriceChanged(s, at, copper, 10) then s = {} end
                -- news is a new price at this standing: characters of other standings take turns in the first field
                if at then
                    changed = changed or s[at] ~= copper
                    s[at] = copper
                else
                    changed = changed or not old or old[1] ~= copper or old[2] ~= stack
                end
                changed = changed or (old and old.l) ~= limited
                prices[npc] = { copper, stack, real, s = next(s) and s or nil, l = limited }
            end
            -- the latest tokens or currency asked; a vendor now asking money only loses its record
            if npc and ok and info then
                local costs = info.hasExtendedCost and Costs(i)
                local held = CS.data.costs[itemID]
                local old = held and held[npc]
                if costs then
                    sells = true
                    costs.stack, costs.name = stack, real
                    if not SameCosts(old, costs) then changed, CS.costsVersion = true, (CS.costsVersion or 0) + 1 end
                    held = held or {}
                    CS.data.costs[itemID] = held
                    held[npc] = costs
                elseif old and not info.hasExtendedCost then
                    changed, CS.costsVersion = true, (CS.costsVersion or 0) + 1
                    held[npc] = nil
                    if not next(held) then CS.data.costs[itemID] = nil end
                end
            end
        end
    end
    if npc and npc ~= visited and (sells or CS:IsSourceNpc(npc)) then
        visited = npc
        Learn(npc, real, UnitLevel("npc"), true, "npc")
    end
    -- a new price is news for other Craftseeker users, like new loot, and redraws an open window
    if changed then
        CS:News()
        CS:CountsChanged(true)
    end
end

-- The bag item a loot window was opened from (a clam, a lockbox); it is still in the bags while its loot shows
local function ContainerID(guid)
    local ok, id = pcall(C_Item.GetItemIDByGUID, guid)
    return ok and type(id) == "number" and not CS.IsSecret(id) and id or nil
end

-- A node or chest's name: the game's own for its GUID, or where that is hidden, the cast's
local CAST_NAMES = 8 -- seconds from the cast being sent
local function ObjectName(guid)
    local name = CS.RealName(UnitNameFromGUID(guid))
    if name then return name end
    return lastCast and GetTime() - lastCast.t < CAST_NAMES and lastCast.target or nil
end

local function RecordSource(itemID, guid, gathering)
    if not guid or CS.IsSecret(guid) then return end
    local kind = guid:match("^(%a+)")
    if kind == "Creature" or kind == "Vehicle" then
        -- area loot takes corpses never targeted or moused over, so fall back to QuestieDB's name
        local npcID = select(6, strsplit("-", guid))
        local name = guidNames[guid] or CS:NpcName(tonumber(npcID)) or CS:SeenNpcName(tonumber(npcID))
            or ("NPC #" .. (npcID or "?"))
        if gathering then
            Bump(Bucket(itemID, "gather"), gathering .. " " .. name .. " (" .. (Zone() or "?") .. ")")
        else
            Bump(Bucket(itemID, "loot"), name .. " (" .. (Zone() or "?") .. ")")
        end
    elseif kind == "GameObject" then
        Bump(Bucket(itemID, "gather"), (ObjectName(guid) or "Node/object") .. " (" .. (Zone() or "?") .. ")")
    elseif kind == "Item" then
        local id = ContainerID(guid)
        Bump(Bucket(itemID, "container"), id and CS:ItemName(id) or "Container")
    end
end

local GATHER_WINDOW = 1.5   -- seconds from the cast finishing to its loot window
local LOOTED_TTL = 600      -- a corpse or node reopened within this (full bags) counts once
local lastGather            -- { prof, at } of the last gathering cast
local looted = {}           -- ["d"/"g" .. guid] = GetTime() it was counted

function Recorder:NEW_RECIPE_LEARNED(_, recipeID)
    if CS.IsSecret(recipeID) or not CS.recipes[recipeID] then return end
    if CS.BUILTIN_CLASS and CS.BUILTIN_CLASS[recipeID] then return end
    local now = GetTime()
    if trainerOpen or rewardOpen or now - itemUsedAt < LEARN_GRACE or now - questDoneAt < LEARN_GRACE
        or now - trainerClosedAt < LEARN_GRACE or CS:IsQuestTaught(recipeID) then return end
    -- learned with the profession or with another recipe
    local row = CS:LearnRow(recipeID)
    if row and row[2]:find("[al]") then return end
    -- an object with a window of its own is the "npc" unit while it is open
    local guid = gossipOpen and UnitGUID("npc")
    if CS.IsSecret(guid) then guid = nil end
    local npc = NpcOf(guid)
    if not npc and CS:IsItemTaught(recipeID) then return end
    local name = (npc or guid and guid:find("^GameObject")) and UnitName("npc")
        or objectSeen and now - objectSeen.at < OBJECT_GRACE and objectSeen.name
    name = CS.RealName(name)
    local e = CS.data.learned[recipeID] or { z = {} }
    CS.data.learned[recipeID] = e
    e.g, e.n, e.p = npc or e.g, name or e.n, e.p or PlayerPin()
    local zone = Zone()
    if zone then e.z[zone] = (e.z[zone] or 0) + 1 end
    if npc then Learn(npc, name, UnitLevel("npc"), true, "npc") end
    CS:News()
    CS:CountsChanged(true)
end

function Recorder:TRAINER_CLOSED() trainerOpen, trainerClosedAt = false, GetTime() end
function Recorder:GOSSIP_SHOW() gossipOpen = true end
function Recorder:GOSSIP_CLOSED() gossipOpen = false end
function Recorder:QUEST_TURNED_IN() questDoneAt = GetTime() end
function Recorder:QUEST_COMPLETE(event)
    rewardOpen = true
    self:QuestRewards(event)
end
function Recorder:QUEST_FINISHED()
    if rewardOpen then rewardOpen, questDoneAt = false, GetTime() end
end

function Recorder:UNIT_SPELLCAST_SUCCEEDED(_, unit, _, spellID)
    if CS.IsSecret(unit, spellID) or unit ~= "player" or not spellID then return end
    if spellID == RECIPE_ITEM_USE then itemUsedAt = GetTime() end
    local prof = GatherCast(spellID)
    if prof then lastGather = { prof = prof, at = GetTime() } end
end

-- The level and rank code of the corpse being looted. Instances hide who a unit is but not these, so the corpse is told by
-- being under the mouse or the interact key's pick. Never the target: the interact key leaves the last kill targeted
local LOOTED_UNITS = { "mouseover", "softinteract" }
local function CorpseLooks(npc)
    local level, rank
    -- false once the two units differ
    local function Agreed(was, new)
        if was == nil then return new end
        return was == new and was
    end
    for _, unit in ipairs(LOOTED_UNITS) do
        local dead, player, guid = UnitIsDead(unit), UnitIsPlayer(unit), UnitGUID(unit)
        if not CS.IsSecret(dead, player) and dead and not player and (CS.IsSecret(guid) or NpcOf(guid) == npc) then
            local lv, class = UnitLevel(unit), UnitClassification(unit)
            if not CS.IsSecret(lv) and lv and lv > 0 then level = Agreed(level, lv) end -- a boss shows a skull: -1
            if not CS.IsSecret(class) and class then rank = Agreed(rank, RANK_CODE[class] or 0) end
        end
    end
    return level or nil, rank and rank > 0 and rank or nil
end

-- A corpse we stood at, when its creature's details are kept. lone: the one kind of creature the loot came from, if one
local function Met(npc, guid, lone)
    if not CS:IsSourceNpc(npc) then return end
    local level, rank
    if lone == npc then level, rank = CorpseLooks(npc) end
    Learn(npc, guidNames[guid], level, true, nil, rank)
end

-- Own drop counts feed CS:GetDropRates: each corpse counts once as opened, and reagents and recipe items count per
-- corpse they came from
local function CountCorpse(opened, guid, itemID, again)
    local npc = NpcOf(guid)
    if not npc or CS.DUMMIES[npc] then return end
    local c = CS.data.counts[npc]
    if not c then
        c = {}
        CS.data.counts[npc] = c
    end
    local clams = CS:IsClamDropper(npc)
    if again then opened[guid] = true end
    if not opened[guid] then
        opened[guid] = true
        c.opened = (c.opened or 0) + 1
        c.name = c.name or guidNames[guid]
        if clams then
            c.items = c.items or {}
            c.items[CS.CLAM_CORPSES] = (c.items[CS.CLAM_CORPSES] or 0) + 1
        end
    end
    if itemID and (clams or not CS.CLAM_ITEMS[itemID]) then
        c.items = c.items or {}
        c.items[itemID] = (c.items[itemID] or 0) + 1
    end
end

-- Gathering counts, kept apart from creature drops: "k" a corpse skinned (or mined, herb-gathered) by creature,
-- "g" a node or chest by object, "c" a container opened from the bags by item
local function Gather(kind, id, prof, name, items)
    local book = CS.data.gather[kind] or {}
    CS.data.gather[kind] = book
    local e = book[id]
    if not e then
        e = { k = 0, i = {} }
        book[id] = e
    end
    e.k, e.p = e.k + 1, prof
    -- the language marks the name as the game's own (CS:IsSureObjectName)
    if name then e.n, e.l = name, GetLocale() end
    for item in pairs(items) do e.i[item] = (e.i[item] or 0) + 1 end
    return e
end

-- Chests and other objects that gave a reagent or recipe: where they stand
local function RecordObject(guid)
    local id = tonumber((select(6, strsplit("-", guid))))
    if not id then return end
    if not CS.data.objectPins[id] then
        CS.data.objectPins[id] = PlayerPin()
        if CS.data.objectPins[id] then CS:News() end
    end
    local zone = Zone()
    if not zone then return end
    local zones = CS.data.objects[id] or {}
    CS.data.objects[id] = zones
    if not zones[zone] then CS:News() end
    zones[zone] = (zones[zone] or 0) + 1
end

-- A slot whose item the game is still loading has a name but no link, and fast looting empties it before the link comes:
-- it is counted once the item has loaded
local LATE = 2
local function SlotItem(slot)
    local link = GetLootSlotLink(slot)
    if link then return CS.ItemIDFromText(link) end
    if GetLootSlotType(slot) ~= Enum.LootSlotType.Item then return nil end
    local name = select(2, GetLootSlotInfo(slot))
    return nil, name and not CS.IsSecret(name) and name ~= "" and name or nil
end

local function CountLate(late)
    -- [name] = the reagent or recipe item of that name, false when two share it
    local ids = {}
    for _, s in ipairs(late) do ids[s.name] = 0 end
    for _, set in ipairs({ CS.usedIn, CS.recipeItems, CS.CLAM_ITEMS }) do
        for id in pairs(set) do
            local name = C_Item.IsItemDataCachedByID(id) and C_Item.GetItemNameByID(id)
            local known = name and ids[name]
            if known and known ~= id then ids[name] = known == 0 and id end
        end
    end
    local news = false
    for _, s in ipairs(late) do
        local id = ids[s.name]
        if id and id ~= 0 then
            if not CS.CLAM_ITEMS[id] then CS:ProveItem(id) end
            s.Count(id)
            news = true
        end
    end
    if news then
        CS:News()
        CS:CountsChanged(true)
    end
end

-- The corpse a window with nothing in it was opened on: no slot names it, so the units looted from do, the target too,
-- as a click makes it that. In a group a corpse can be ours to loot and hold nothing. nil when two corpses are named,
-- as the interact key leaves the last kill targeted: a corpse left out harms less than a wrong one
local function EmptyCorpse()
    local now = GetTime()
    if IsFishingLoot() or lastGather and now - lastGather.at < GATHER_WINDOW
        or lastCast and now - lastCast.t < CAST_NAMES then return nil end
    local found
    for _, unit in ipairs({ "target", "mouseover", "softinteract" }) do
        local guid, dead = UnitGUID(unit), UnitIsDead(unit)
        if not CS.IsSecret(dead) and dead and NpcOf(guid) then
            if found and found ~= guid then return nil end
            found = guid
        end
    end
    return found
end

-- An empty corpse counts once its window closes, as its loot can still come in while it is open
local empty        -- { guid } while an open window has shown nothing, guid nil when no corpse is sure
local emptied = {} -- [corpse GUID] = true once counted as empty
local function CountEmpty()
    if not empty then return end
    local guid = empty.guid
    -- the cast that opened it is used up, as with a window that had loot
    empty, lastGather, lastCast = nil, nil, nil
    if not guid or looted["d" .. guid] or pockets[guid] and pockets[guid].open then return end
    looted["d" .. guid], emptied[guid] = GetTime(), true
    CountCorpse({}, guid)
    Met(NpcOf(guid), guid, NpcOf(guid))
    CS:News()
    CS:CountsChanged(true)
end

function Recorder:LOOT_READY()
    if lootCounted then return end
    if GetNumLootItems() == 0 and not (lastGather and lastGather.prof == "Disenchanting") then
        empty = empty or { guid = EmptyCorpse() }
        return
    end
    lootCounted, empty = true, nil
    local now = GetTime()
    for key, at in pairs(looted) do
        if now - at > LOOTED_TTL then looted[key], emptied[key:sub(2)] = nil, nil end
    end
    for guid, p in pairs(pockets) do
        if now - p.at > LOOTED_TTL then pockets[guid] = nil end
    end
    local picked = PocketShown()
    if picked then
        if pick and pick.guid then pockets[pick.guid] = nil end
        pick, pockets[picked], pocket = nil, { at = now, open = true }, { guid = picked, slots = {} }
        for slot = 1, GetNumLootItems() do
            pocket.slots[slot] = true
            local link = GetLootSlotLink(slot)
            local itemID = link and CS.ItemIDFromText(link)
            if itemID and CS:IsCountedItem(itemID) then CS:ProveItem(itemID) end
        end
        return
    end
    local fishing = IsFishingLoot()
    local gathering = lastGather and now - lastGather.at < GATHER_WINDOW and lastGather.prof or nil
    lastGather = nil
    -- loot from a weapon or armour piece is a disenchant of it, even when the cast named no item or its success comes
    -- after the window
    local source = GetNumLootItems() > 0 and GetLootSourceInfo(1)
    local gear = source and not CS.IsSecret(source) and source:match("^Item") and ContainerID(source)
    if gear and CS.IsGear(gear) then
        gathering, disenchanting = "Disenchanting", { id = gear, at = now }
    end
    -- a disenchant counts once per item, whatever source the loot names; the item is gone by now
    if gathering == "Disenchanting" then
        local item = disenchanting and now - disenchanting.at < 10 and disenchanting.id
        disenchanting = nil
        local items, late, e = {}, {}, nil
        for slot = 1, GetNumLootItems() do
            local itemID, name = SlotItem(slot)
            if itemID and CS.usedIn[itemID] then
                CS:ProveItem(itemID)
                items[itemID] = true
            elseif name and item then
                late[#late + 1] = { name = name, Count = function(id) e.i[id] = (e.i[id] or 0) + 1 end }
            end
        end
        if late[1] then C_Timer.After(LATE, function() CountLate(late) end) end
        if item then
            e = Gather("e", item, "Disenchanting", nil, items)
            CS:News()
            CS:CountsChanged(true)
        end
        return
    end
    -- leather from a creature was skinned, even when its cast wasn't seen or comes later
    for slot = 1, gathering and 0 or GetNumLootItems() do
        local link, guid = GetLootSlotLink(slot), GetLootSourceInfo(slot)
        if link and NpcOf(guid) and CS.SKINS[CS.ItemIDFromText(link)] then gathering = "Skinning" end
    end
    local opened, gathered, placed, fished = {}, {}, {}, false
    local late, records = {}, {} -- records[guid] = the gathering record it was counted in
    local lone -- the one kind of creature the loot came from, or false for several
    for slot = 1, GetNumLootItems() do
        local itemID, name = SlotItem(slot)
        local counted = itemID and (CS.usedIn[itemID] or CS.recipeItems[itemID]) and itemID or nil
        if counted then CS:ProveItem(counted) end
        -- clams count on corpses and in catches only
        local clam = itemID and CS.CLAM_ITEMS[itemID] and itemID or nil
        -- area loot gives guid, quantity pairs, one per corpse or node
        local src = { GetLootSourceInfo(slot) }
        if name then
            local zone = fishing and Zone()
            late[#late + 1] = { name = name, Count = function(id)
                if zone and (CS.usedIn[id] or CS.CLAM_ITEMS[id]) then Bump(Bucket(id, "fish"), zone) end
                for i = 1, fishing and 0 or #src, 2 do
                    local guid = not CS.IsSecret(src[i]) and src[i] or ""
                    local e = records[guid]
                    if opened[guid] then CountCorpse(opened, guid, id) end
                    -- clams count on corpses only, as when their name is known at once
                    if e and not CS.CLAM_ITEMS[id] and not gathered[guid][id] then
                        gathered[guid][id], e.i[id] = true, (e.i[id] or 0) + 1
                    end
                    if e and not placed[guid] and guid:match("^GameObject") then
                        placed[guid] = true
                        RecordObject(guid)
                    end
                    if CS.usedIn[id] and NpcOf(guid) then RecordSource(id, guid, gathering) end
                end
            end }
        end
        for i = 1, #src, 2 do
            local guid = src[i]
            local creature = NpcOf(guid)
            if creature then lone = (lone == nil or lone == creature) and creature end
            if guid and not CS.IsSecret(guid) and not fishing then
                local object = guid:match("^GameObject") ~= nil
                if gathering or object or guid:match("^Item") then
                    gathered[guid] = gathered[guid] or {}
                    if counted then gathered[guid][counted] = true end
                    if object and counted and not placed[guid] then
                        placed[guid] = true
                        RecordObject(guid)
                    end
                elseif (emptied[guid] or not looted["d" .. guid]) and not (pockets[guid] and pockets[guid].open) then
                    -- loot after all in one counted as empty: it was opened once
                    CountCorpse(opened, guid, counted or clam, emptied[guid])
                end
            end
            if clam and fishing then
                local zone = i == 1 and Zone()
                if zone then
                    Bump(Bucket(clam, "fish"), zone)
                    fished = true
                end
            end
            if counted and CS.usedIn[counted] then
                if fishing then
                    local zone = i == 1 and Zone()
                    if zone then
                        Bump(Bucket(counted, "fish"), zone)
                        fished = true
                    end
                else
                    RecordSource(counted, guid, gathering)
                end
            end
        end
    end
    for guid, items in pairs(gathered) do
        -- a stack of containers shares one GUID, so each opening counts; loot left in one and reopened counts twice
        local container = guid:match("^Item") and ContainerID(guid)
        if container then
            records[guid] = Gather("c", container, "Container", nil, items)
        elseif not guid:match("^Item") and not looted["g" .. guid] then
            looted["g" .. guid] = now
            local id = tonumber((select(6, strsplit("-", guid))))
            if id and guid:match("^GameObject") then
                records[guid] = Gather("g", id, gathering or "Chest", ObjectName(guid), items)
            elseif id then
                records[guid] = Gather("k", id, gathering, nil, items)
                -- a corpse we looted told its place then
                if not looted["d" .. guid] or not CS.data.npcs[id] then Met(id, guid, lone) end
            end
        end
    end
    -- last, as a first find makes a creature one whose place is kept
    for guid in pairs(opened) do
        looted["d" .. guid], emptied[guid] = now, nil
        Met(NpcOf(guid), guid, lone)
    end
    lastCast = nil
    if late[1] then C_Timer.After(LATE, function() CountLate(late) end) end
    if next(opened) or next(gathered) or fished then
        CS:News()
        CS:CountsChanged(true)
    end
end

-- Quests whose rewards hold a reagent or recipe item, or that teach a recipe: name, giver and the factions that saw them
-- offered. Only the offer shows the giver: another creature may take the finished quest
function Recorder:QuestRewards(event)
    if not GetQuestID then return end
    local id = GetQuestID()
    if not id or CS.IsSecret(id) or id == 0 then return end
    local items = {}
    for _, kind in ipairs({ { "reward", GetNumQuestRewards() }, { "choice", GetNumQuestChoices() } }) do
        for i = 1, kind[2] or 0 do
            local link = GetQuestItemLink(kind[1], i)
            local itemID = link and not CS.IsSecret(link) and CS.ItemIDFromText(link)
            -- an item the game is still loading has no link yet, but its ID is known; a currency's is no item's
            if not link and (kind[1] == "reward" or GetQuestItemInfoLootType(kind[1], i) == 0) then
                itemID = select(6, GetQuestItemInfo(kind[1], i))
                if CS.IsSecret(itemID) then itemID = nil end
            end
            -- also a key or clam a reagent comes from
            if itemID and (CS.usedIn[itemID] or CS.recipeItems[itemID] or CS.BUILTIN_SOURCE_ITEMS
                and CS.BUILTIN_SOURCE_ITEMS[itemID]) then
                items[itemID] = true
                CS:ProveItem(itemID)
            end
        end
    end
    if not next(items) and not CS:IsRecipeQuest(id) then return end
    local q, news = CS.data.quests[id], false
    if not q then
        q, news = { i = {} }, true
        CS.data.quests[id] = q
    end
    local title = GetTitleText()
    if title and not CS.IsSecret(title) and title ~= "" then q.n = title end
    -- o, never g: versions before 1.5.0 saved the creature that took the finished quest as g
    local giver = event == "QUEST_DETAIL" and NpcOf(UnitGUID("npc"))
    if giver then
        if q.o ~= giver then q.o, news = giver, true end
        Learn(giver, UnitName("npc"), UnitLevel("npc"), true, "npc")
    end
    local side = UnitFactionGroup("player") == "Horde" and 2 or 1
    if q.s ~= side and q.s ~= 3 then q.s, news = (q.s and q.s ~= side) and 3 or side, true end
    for item in pairs(items) do
        if not q.i[item] then q.i[item], news = true, true end
    end
    if news then CS:News() end
end

-- The recipe a trainer's service teaches, by the spell its tooltip is of
local function ServiceRecipe(i)
    local data = C_TooltipInfo.GetTrainerService(i)
    if not data or CS.IsSecret(data.type, data.id) or data.type ~= Enum.TooltipDataType.Spell then return nil end
    return CS.recipes[data.id] and data.id
end

-- A trainer's services prove the recipes they teach. At a profession trainer a service whose tooltip tells none goes by
-- its name, within the profession most names belong to; a name two recipes of that profession share proves neither.
-- Never by name at a class trainer: the spells Corruption and Tranquility are also recipes' names, and a spell's ranks
-- share one (Blizzard_TrainerUI reads services the same way, the step index aside)
function Recorder:TRAINER_UPDATE()
    local names, taught, told, step = {}, {}, {}, GetTrainerServiceStepIndex()
    local byName = IsTradeskillTrainer()
    for i = 1, GetNumTrainerServices() do
        local name = i ~= step and GetTrainerServiceInfo(i)
        if name and not CS.IsSecret(name) then
            local cost, id = GetTrainerServiceCost(i), ServiceRecipe(i)
            cost = cost and not CS.IsSecret(cost) and cost or 0
            if id then taught[id], told[name] = cost, true end
            if byName then names[name] = cost end
        end
    end
    local byProf, best = {}, nil
    for id, rec in pairs(CS.recipes) do
        if rec.n and names[rec.n] then
            local p = byProf[rec.p or "?"] or {}
            byProf[rec.p or "?"] = p
            p[rec.n] = p[rec.n] == nil and id or false
        end
    end
    local function Size(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end
    for p, list in pairs(byProf) do
        if not best or Size(list) > Size(byProf[best]) then best = p end
    end
    for name, id in pairs(best and byProf[best] or {}) do
        if id and not told[name] then taught[id] = names[name] end
    end
    -- and what this trainer teaches, at what price: shared, so every recipe's trainers fill in
    local npc = NpcOf(UnitGUID("npc"))
    local book = npc and CS.data.trainers[npc] or {}
    local prices = npc and CS.data.trainerPrices[npc] or {}
    -- the cost has our reputation discount in it, so it is kept by standing; Bartering doesn't cut training
    local standing = UnitReaction("npc", "player")
    if CS.IsSecret(standing) then standing = nil end
    local news = false
    for id, cost in pairs(taught) do
        CS:Prove(id)
        if npc and standing and cost > 0 then
            local p = prices[id] or {}
            if p[standing] ~= cost then
                if PriceChanged(p, standing, cost, 1) then p = {} end
                p[standing] = cost
                prices[id], news = p, true
            end
        elseif npc and book[id] ~= cost then
            news = true
        end
        if npc then book[id] = cost end
    end
    if news then
        CS.data.trainers[npc] = book
        CS.data.trainerPrices[npc] = next(prices) and prices or nil
        CS:News()
        CS:CountsChanged(true)
    end
    -- its faction keeps it off the opposite faction's lists, built-in trainer or not; also for books saved before
    local e = npc and CS.data.trainers[npc] and CS.data.npcs[npc]
    if npc and CS.data.trainers[npc] and not (e and e.f) then
        Learn(npc, UnitName("npc"), UnitLevel("npc"), true, "npc")
    end
end

-- Trainers that teach recipes: where they stand
function Recorder:TRAINER_SHOW()
    trainerOpen = true
    local npc = NpcOf(UnitGUID("npc"))
    if npc and CS:IsSourceNpc(npc) then Learn(npc, UnitName("npc"), UnitLevel("npc"), true, "npc") end
    self:TRAINER_UPDATE()
end

-- Services load their names one by one: read together, while that trainer's window is still open
local naming = false
function Recorder:TRAINER_SERVICE_INFO_NAME_UPDATE()
    if naming then return end
    naming = true
    C_Timer.After(0.5, function()
        naming = false
        if NpcOf(UnitGUID("npc")) and GetNumTrainerServices() > 0 then self:TRAINER_UPDATE() end
    end)
end

function Recorder:PLAYER_ENTERING_WORLD()
    arrivedAt = GetTime()
end
Recorder.LOADING_SCREEN_DISABLED = Recorder.PLAYER_ENTERING_WORLD

function Recorder:LOOT_SLOT_CLEARED(_, slot)
    if empty then empty.guid = nil end -- something was in it
    if pocket and not CS.IsSecret(slot) and slot then pocket.slots[slot] = nil end
end

function Recorder:LOOT_CLOSED()
    lootCounted = false
    CountEmpty()
    if pocket and not next(pocket.slots) then pockets[pocket.guid].open = false end
    pocket = nil
end

function Recorder:OnEnable()
    CS:CleanOwnNames()
    self:RegisterEvent("PLAYER_TARGET_CHANGED")
    self:RegisterEvent("UPDATE_MOUSEOVER_UNIT")
    self:RegisterEvent("UNIT_SPELLCAST_SENT")
    self:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")
    self:RegisterEvent("MERCHANT_SHOW")
    self:RegisterEvent("MERCHANT_UPDATE")
    self:RegisterEvent("TRAINER_SERVICE_INFO_NAME_UPDATE")
    self:RegisterEvent("PLAYER_ENTERING_WORLD")
    self:RegisterEvent("LOADING_SCREEN_DISABLED")
    self:RegisterEvent("TRAINER_SHOW")
    self:RegisterEvent("TRAINER_UPDATE")
    self:RegisterEvent("QUEST_DETAIL", "QuestRewards")
    self:RegisterEvent("QUEST_COMPLETE")
    self:RegisterEvent("QUEST_FINISHED")
    self:RegisterEvent("LOOT_READY")
    self:RegisterEvent("LOOT_SLOT_CLEARED")
    self:RegisterEvent("LOOT_CLOSED")
    self:RegisterEvent("NEW_RECIPE_LEARNED")
    self:RegisterEvent("TRAINER_CLOSED")
    self:RegisterEvent("GOSSIP_SHOW")
    self:RegisterEvent("GOSSIP_CLOSED")
    self:RegisterEvent("QUEST_TURNED_IN")
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Object, ObjectTooltip)
end
