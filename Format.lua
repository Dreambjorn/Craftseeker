-- Craftseeker: recipe and source line text for the browser
local _, CS = ...

local GREY = "|cff9d9d9d"
local ALT = "|cff66bbff"
local KNOWN = "|A:common-icon-checkmark:16:16|a"

-- The profession window's colours; white without the profession, red when the skill is still too low
CS.DIFFICULTY_COLOR = { learn = "|cffff4040", orange = "|cffff8040", yellow = "|cffffff00", green = "|cff40bf40",
    grey = "|cff808080" }

-- The profession window's skill-up arrows: orange high, yellow medium, green low chance; none once grey
CS.SKILL_ATLAS = { orange = "Professions-Icon-Skill-High", yellow = "Professions-Icon-Skill-Medium",
    green = "Professions-Icon-Skill-Low" }

-- Profession, the name (blue when only an alt knows it, red while the skill is too low, grey when not seen on Forever
-- yet), a check when this character knows it, and the skill-up arrow
function CS:RecipeLine(recipeID, reagentID)
    local rec = self.recipes[recipeID]
    local who = self:WhoKnows(recipeID)
    local diff = self:Difficulty(recipeID)
    local color = not self:IsProven(recipeID) and GREY or who == "alt" and ALT
        or diff == "learn" and self.DIFFICULTY_COLOR.learn or "|cffffffff"
    local _, optional = self.ReagentQty(rec, reagentID)
    local text = color .. (rec.n or "?") .. "|r"
    if optional then text = text .. GREY .. " (optional)|r" end
    -- the opposite faction's emblem instead of a long note, so the name keeps its room; the tooltip says why
    local right = who == "me" and KNOWN or nil
    if who ~= "me" and not self:IsObtainable(recipeID) then
        right = self.PlayerFaction() == 2 and "|A:AllianceSymbol:16:16|a" or "|A:HordeSymbol:16:16|a"
    end
    return (rec.p or "?"), text, right, self.SKILL_ATLAS[diff or ""]
end

-- Sorts list in place by get(entry); entries without a value go last, ties keep their order (table.sort isn't stable)
function CS.SortBy(list, get, descending)
    local value, pos = {}, {}
    for i, e in ipairs(list) do value[e], pos[e] = get(e), i end
    table.sort(list, function(a, b)
        local x, y = value[a], value[b]
        if x ~= y then
            if x == nil or y == nil then return y == nil end
            if descending then return x > y end
            return x < y
        end
        return pos[a] < pos[b]
    end)
end

-- Wilson score 95% lower bound of a rate seen over n tries, so a rate from few kills sorts below a well-counted one
local Z2 = 1.96 ^ 2
function CS.RateFloor(rate, n)
    if not rate or not n or n <= 0 then return nil end
    local p = math.min(math.max(rate, 0), 1)
    return math.max(0, (p + Z2 / (2 * n) - math.sqrt(Z2 * (p * (1 - p) / n + Z2 / (4 * n * n)))) / (1 + Z2 / n))
end

-- A chance as tables and tooltips show it; one too small for two decimals would read as never
function CS.ChanceText(chance)
    local text = ("%.2f%%"):format(chance)
    return chance > 0 and text == "0.00%" and "<0.01%" or text
end

-- A level text ("12" or "10-12") as lowest and highest level
function CS.LevelRange(level)
    local lo, hi = tostring(level or ""):match("^(%d+)%-?(%d*)$")
    lo = tonumber(lo)
    return lo, tonumber(hi) or lo
end

-- A creature's level as a row shows it: the known range, widened by what we or two players saw outside it, or all
-- players' levels where none is known. The answer stays with what was seen (SeenNpc), for the next redraw
function CS.SeenLevel(level, seen)
    if not level then return seen.level end
    if seen.widened ~= level then
        local lo, hi = CS.LevelRange(level)
        local low, high = math.min(lo or 0, seen.sureLo or lo or 0), math.max(hi or 0, seen.sureHi or hi or 0)
        seen.widened, seen.shown = level, lo and (low < lo or high > hi) and low .. "-" .. high or level
    end
    return seen.shown
end

-- A vendor price as a table shows it: "18s", "25c /5" for a stack of five
function CS.PriceText(p)
    return CS.Money(p.copper) .. (p.stack > 1 and (GREY .. " /" .. p.stack .. "|r") or "")
end

-- What a vendor asks besides money: "30 |T...|t /5" for a cell, "30 Merchant's Favor" for a tooltip (long)
function CS.CostText(c, long)
    local parts = {}
    for i = 1, #c, 3 do
        local id, name, icon = c[i + 1], nil, nil
        if c[i] == "c" then
            local ok, info = pcall(C_CurrencyInfo.GetCurrencyInfo, id)
            if ok and type(info) == "table" then name, icon = info.name, info.iconFileID end
            name = name or ("currency " .. id)
        else
            name, icon = CS:ItemName(id) or ("item " .. id), C_Item.GetItemIconByID(id)
        end
        parts[#parts + 1] = c[i + 2] .. " " .. ((long or not icon) and name or ("|T" .. icon .. ":0|t"))
    end
    return table.concat(parts, long and ", " or " ") .. (c.stack > 1 and (GREY .. " /" .. c.stack .. "|r") or "")
end

-- Sorted "key: value" lines for a source bucket
local function TopEntries(bucket, limit, fmt)
    local list = {}
    for k, v in pairs(bucket) do list[#list + 1] = { k, v } end
    table.sort(list, function(a, b) return a[2] > b[2] end)
    local out = {}
    for i = 1, math.min(limit, #list) do
        out[#out + 1] = fmt(list[i][1], list[i][2])
    end
    return out
end

local GATHER_WORDS = { Skinning = true, Mining = true, Herbalism = true, Cultivation = true, Fishing = true }
-- True for a gather record that names no object: a corpse's ("Skinning Young Wolf (Westfall)"), or one with no name known
function CS.IsPlainGather(text)
    local name = text:match("^(.-) %(") or text
    return name == "Node/object" or GATHER_WORDS[name:match("^(%a+) ") or ""] == true
end

-- Names of herb and ore nodes, built in and as players' gathering records name them, read again when ours change:
-- what a gather record says it came from
local nodeNames, nodeNamesFor
function CS:IsChestRecord(text)
    if not nodeNames or nodeNamesFor ~= self.ownVersion then
        nodeNames, nodeNamesFor = {}, self.ownVersion
        for id in pairs(self.BUILTIN_NODES or {}) do
            local name = self:ObjectName(id)
            if name then nodeNames[name] = true end
        end
        for id, e in pairs(self.data.gather.g or {}) do
            -- its known name too: source texts have that one where its own is wrong (CleanOwnNames, ShownGather)
            if e.p and e.p ~= "Chest" then
                local known = self:ObjectName(id)
                if e.n then nodeNames[e.n] = true end
                if known then nodeNames[known] = true end
            end
        end
    end
    if self.IsPlainGather(text) then return false end
    return not nodeNames[text:match("^(.-) %(") or text]
end

-- Source texts with each "NPC #id" named where it can be, and those alike then as one: saved before any name was known,
-- or in another language (ReadNamesAgain). keep: of two alike the one saved with its name, not their sum
local function Named(self, texts, keep)
    local out = {}
    for text, n in pairs(texts) do
        local before, id, rest = text:match("^(.-)NPC #(%d+)(.*)$")
        id = tonumber(id)
        local name = id and (self:NpcName(id) or self:SeenNpcName(id) or self:GameNpcName(id))
        local now = name and before .. name .. rest or text
        if not keep then
            out[now] = (out[now] or 0) + n
        elseif now == text or texts[now] == nil then
            out[now] = n
        end
    end
    return out
end

-- { label, text } pairs for where an item has come from
function CS:SourceLines(itemID, limit)
    local lines = {}
    local s = self.data.sources[itemID]
    if s then
        if s.vendor then
            local at = Named(self, s.vendorAt or {}, true)
            local function Priced(k, v)
                local label = CS.PriceLabelAt(at[k])
                return k .. "  " .. CS.Money(v) .. (label and (GREY .. " " .. label .. "|r") or "")
            end
            for _, t in ipairs(TopEntries(Named(self, s.vendor, true), limit, Priced)) do
                -- recorded on opening the shop, not on buying
                lines[#lines + 1] = { "Sold here", t }
            end
        end
        if s.gather then
            -- objects share one record with herbs and ore: a chest's is looted, a node's gathered
            for _, t in ipairs(TopEntries(Named(self, self:ShownGather(itemID)), limit, function(k) return k end)) do
                lines[#lines + 1] = { self:IsChestRecord(t) and "Looted" or "Gathered", t }
            end
        end
        if s.loot then
            for _, t in ipairs(TopEntries(Named(self, s.loot), limit, function(k, v) return k .. GREY .. " (" .. v .. "x)|r" end)) do
                lines[#lines + 1] = { "Looted", t }
            end
        end
        if s.container then
            -- records before the container's name was kept say only "Container"
            for _, t in ipairs(TopEntries(s.container, limit, function(k, v)
                return (k == "Container" and "A container" or k) .. GREY .. " (" .. v .. "x)|r"
            end)) do
                lines[#lines + 1] = { "Opened", t }
            end
        end
    end
    return lines
end
