-- Craftseeker: counts reagents and recipe items in every character's bags and bank
local _, CS = ...
local Inventory = CS:NewModule("Inventory", "AceEvent-3.0", "AceBucket-3.0")

local BAGS = { Enum.BagIndex.Backpack, Enum.BagIndex.ReagentBag }
local BANK = { Enum.BagIndex.CharacterBankTab_1, Enum.BagIndex.CharacterBankTab_9 }
local bankOpen = false
local bankReadAt                 -- the bank was read from item counts this session
local bankClosedAt               -- GetTime() the bank last closed
local SETTLE = 5                 -- seconds after that in which the server may still confirm a move

local function Mine()
    local key = CS.CharKey()
    local items = CS.data.items
    if not items[key] then items[key] = { bags = {}, bank = {} } end
    return items[key]
end

-- Only reagents, recipe items and gear an enchanter could disenchant are kept, so the saved data stays small
local function Scan(range)
    local out, gear = {}, {}
    for bag = range[1], range[2] do
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            local id = info and info.itemID
            if id and not CS.IsSecret(id) then
                if CS.usedIn[id] or CS.recipeItems[id] then
                    out[id] = (out[id] or 0) + (info.stackCount or 1)
                elseif (info.quality or 0) >= 2 and info.quality <= 4 then
                    local classID = select(6, C_Item.GetItemInfoInstant(id))
                    if classID == 2 or classID == 4 then gear[id] = (gear[id] or 0) + 1 end
                end
            end
        end
    end
    return out, gear
end

-- The game knows the bank's contents without a visit: an item's count with the bank, less the one without it
local function InBank(id)
    local all, carried = C_Item.GetItemCount(id, true), C_Item.GetItemCount(id)
    if not CS.IsSecret(all, carried) then return math.max(all - carried, 0) end
end

local function BankFromCounts()
    local out = {}
    for _, set in ipairs({ CS.usedIn, CS.recipeItems }) do
        for id in pairs(set) do
            local n = not out[id] and InBank(id)
            if n and n > 0 then out[id] = n end
        end
    end
    return out
end

-- What we last saw in the bank, with the given items counted again
local function Recount(held, items)
    local out = {}
    for id, n in pairs(held or {}) do out[id] = n end
    for id in pairs(items) do
        local n = InBank(id)
        if n then out[id] = n > 0 and n or nil end
    end
    return out
end

-- Marks in `into` every item whose count differs between two scans
local function Diff(old, new, into)
    for id, n in pairs(new) do
        if old[id] ~= n then into[id] = true end
    end
    for id in pairs(old) do
        if new[id] == nil then into[id] = true end
    end
end

-- Only a change in reagent or recipe-item counts is news: moving items or looting other things redraws nothing
function Inventory:Update()
    local mine, changed, gearChanged = Mine(), {}, {}
    local bags, gear = Scan(BAGS)
    Diff(mine.bags or {}, bags, changed)
    Diff(mine.bagGear or {}, gear, gearChanged)
    mine.bags, mine.bagGear = bags, gear
    -- the bank tabs fill in while the bank is open. A closed bank can't change, so item counts (two calls for every
    -- reagent, tens of ms) stand in only once, for a character whose bank Craftseeker hasn't seen open
    local bank
    if bankOpen then
        -- no slots: the bank hasn't loaded yet, and would read as empty
        if (C_Container.GetContainerNumSlots(BANK[1]) or 0) > 0 then
            bank, gear = Scan(BANK)
            Diff(mine.bankGear or {}, gear, gearChanged)
            mine.bankGear = gear
            mine.bankSeen = true
        end
    elseif bankClosedAt and GetTime() - bankClosedAt < SETTLE then
        -- a move made just before closing may be confirmed only now, when the bank's slots can't be read any more
        bank, gear = Recount(mine.bank, changed), Recount(mine.bankGear, gearChanged)
        Diff(mine.bankGear or {}, gear, gearChanged)
        mine.bankGear = gear
    elseif not bankReadAt and not mine.bankSeen then
        bankReadAt = GetTime()
        -- counts not loaded yet read as an empty bank; keep the last known contents then
        bank = BankFromCounts()
        if not next(bank) and next(mine.bank or {}) then bank = nil end
    end
    if bank then
        Diff(mine.bank or {}, bank, changed)
        mine.bank = bank
    end
    if next(changed) then
        CS.bagsVersion = (CS.bagsVersion or 0) + 1
        self:SendMessage("CRAFTSEEKER_ITEMS", changed)
    end
    if next(gearChanged) then self:SendMessage("CRAFTSEEKER_GEAR") end
end

-- At login: counts stand in for a bank this character never had open
function Inventory:ReadBank()
    bankReadAt = nil
    self:Update()
end

function Inventory:BANKFRAME_OPENED()
    bankOpen = true
    self:Update()
end

-- Fires twice a closing (Warcraft Wiki), and only the first is ours
function Inventory:BANKFRAME_CLOSED()
    if bankOpen then bankOpen, bankClosedAt = false, GetTime() end
end

-- With the bank open, at once: it could close before the bucket fires. Other bag changes wait for the bucket
function Inventory:BAG_UPDATE_DELAYED()
    if bankOpen then self:Update() end
end

function Inventory:BagsSettled()
    if not bankOpen then self:Update() end
end

-- This character's count (bags and bank), the alts that have some ({ { name, count }, ... } most first), and its bank count
function CS:ItemCounts(itemID)
    local me, have, alts, bank = self.CharKey(), 0, {}, 0
    for char, c in pairs(self.data.items) do
        local n = (c.bags[itemID] or 0) + (c.bank[itemID] or 0)
        if char == me then
            have, bank = n, c.bank[itemID] or 0
        elseif n > 0 then
            alts[#alts + 1] = { char:match("^[^-]+") or char, n }
        end
    end
    table.sort(alts, function(a, b) return a[2] > b[2] end)
    return have, alts, bank
end

-- Reagents the tracked recipes still need for one craft each, bags and bank counted: { { itemID, missing }, ... }
function CS:ShoppingList()
    local need = {}
    for _, id in ipairs(self:TrackedRecipes()) do
        local rec = self.recipes[id]
        for _, r in ipairs(rec and rec.r or {}) do
            if not r[3] then need[r[1]] = (need[r[1]] or 0) + r[2] end
        end
    end
    local out = {}
    for itemID, n in pairs(need) do
        local have = self:ItemCounts(itemID)
        if have < n then out[#out + 1] = { itemID, n - have } end
    end
    return out
end

function Inventory:OnEnable()
    self:RegisterEvent("BANKFRAME_OPENED")
    self:RegisterEvent("BANKFRAME_CLOSED")
    self:RegisterEvent("BAG_UPDATE_DELAYED")
    self:RegisterBucketEvent("BAG_UPDATE_DELAYED", 1, "BagsSettled")
    self:Update()
    -- item counts can still be empty right after login; read the bank again shortly
    C_Timer.After(10, function() self:ReadBank() end)
end
