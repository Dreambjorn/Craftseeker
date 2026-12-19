-- Craftseeker: learns recipes and what each character knows from profession windows
local _, CS = ...
local Scanner = CS:NewModule("Scanner", "AceEvent-3.0", "AceBucket-3.0")

local BASIC = Enum and Enum.CraftingReagentType and Enum.CraftingReagentType.Basic or 1
-- LIST_UPDATE fires after every craft; only the first one per window opening needs a scan
local scanned = false

-- The built-in data names professions in English, the game in the player's language: skill lines tell which is which
-- (SkillLine in build 71542, each with the one Forever counts skill in)
local PROFESSIONS = { [171] = "Alchemy", [164] = "Blacksmithing", [185] = "Cooking", [333] = "Enchanting",
    [202] = "Engineering", [129] = "First Aid", [356] = "Fishing", [182] = "Herbalism", [165] = "Leatherworking",
    [186] = "Mining", [40] = "Poisons", [393] = "Skinning", [197] = "Tailoring",
    [2937] = "Alchemy", [2938] = "Blacksmithing", [2939] = "Cooking", [2940] = "Enchanting", [2941] = "Engineering",
    [2942] = "First Aid", [2943] = "Fishing", [2944] = "Herbalism", [2945] = "Leatherworking", [2946] = "Mining",
    [2988] = "Poisons", [2947] = "Skinning", [2948] = "Tailoring" }

local function ProfessionName(info)
    if not info then return nil end
    local name = PROFESSIONS[info.parentProfessionID or 0] or PROFESSIONS[info.professionID or 0]
    if name then return name end
    name = info.parentProfessionName
    return name and name ~= "" and name or info.professionName ~= "" and info.professionName or nil
end

local function ProfessionNameFor(recipeID)
    return ProfessionName(C_TradeSkillUI.GetProfessionInfoByRecipeID(recipeID))
        or ProfessionName(C_TradeSkillUI.GetBaseProfessionInfo()) or "?"
end

-- Versions to 1.11.0 saved professions as the game named them: ranks, recipes and lists of other languages get the
-- built-in names. A recipe not built in keeps one from a language the client no longer has
function CS:EnglishProfessions()
    local data, english, ours = self.data, {}, {}
    for id, name in pairs(PROFESSIONS) do
        english[name] = true
        local here = C_TradeSkillUI.GetTradeSkillDisplayName(id)
        if here and here ~= "" then ours[here] = name end
    end
    local function Rename(t)
        for was in pairs(CopyTable(t, true)) do
            local name = not english[was] and ours[was]
            if name then t[name], t[was] = t[name] or t[was], nil end
        end
    end
    for _, ranks in pairs(data.skills) do Rename(ranks) end
    Rename(data.verified)
    for id, rec in pairs(data.recipes) do
        if rec.p and not english[rec.p] then
            local built = self.BUILTIN and self.BUILTIN[id]
            rec.p = ours[rec.p] or built and built[2] or rec.p
        end
    end
end

local function ScanRecipe(recipeID)
    local info = C_TradeSkillUI.GetRecipeInfo(recipeID)
    if not info then return nil end
    local schem = C_TradeSkillUI.GetRecipeSchematic(recipeID, false)
    if not schem then return nil end

    local rec = {
        n = info.name or schem.name,
        p = ProfessionNameFor(recipeID),
        o = schem.outputItemID,
        q = schem.quantityMin,
        r = {},
    }
    for _, slot in ipairs(schem.reagentSlotSchematics or {}) do
        local optional = (slot.required == false) or (slot.reagentType ~= nil and slot.reagentType ~= BASIC)
        for _, reagent in ipairs(slot.reagents or {}) do
            if reagent.itemID then
                rec.r[#rec.r + 1] = { reagent.itemID, slot.quantityRequired or 1, optional or nil }
            end
        end
    end
    if #rec.r == 0 then return nil, info end
    return rec, info
end

-- True when a rescan changed what the reverse index points at
local function IndexChanged(old, new)
    if old.o ~= new.o or #old.r ~= #new.r then return true end
    for i = 1, #new.r do
        if old.r[i][1] ~= new.r[i][1] then return true end
    end
    return false
end

-- Nothing a rescan saves changed: the index and every answer built on it stay
local function SameRecipe(a, b)
    if a.n ~= b.n or a.p ~= b.p or a.o ~= b.o or a.q ~= b.q or #(a.r or {}) ~= #b.r then return false end
    for i, r in ipairs(b.r) do
        local o = a.r[i]
        if o[1] ~= r[1] or o[2] ~= r[2] or o[3] ~= r[3] then return false end
    end
    return true
end

local function SameSet(a, b)
    if not a then return false end
    for k in pairs(a) do if not b[k] then return false end end
    for k in pairs(b) do if not a[k] then return false end end
    return true
end

function Scanner:Scan()
    if scanned or not C_TradeSkillUI.IsTradeSkillReady() then return end
    -- Only record "known" for your own professions, not linked/guild/NPC windows
    local ownWindow = not (C_TradeSkillUI.IsTradeSkillLinked() or C_TradeSkillUI.IsTradeSkillGuild()
        or C_TradeSkillUI.IsNPCCrafting())
    local ids = C_TradeSkillUI.GetAllRecipeIDs()
    if not ids or #ids == 0 then return end
    scanned = true

    local data = CS.data
    local known = data.known[CS.CharKey()]
    local rebuild, unlearned = false, false
    local listed = {}
    for _, recipeID in ipairs(ids) do
        listed[recipeID] = true
        local rec, info = ScanRecipe(recipeID)
        if rec and CS:SameAsBuiltin(recipeID, rec) then
            -- the built-in record takes the saved one's place in the index
            if data.recipes[recipeID] then rebuild = true end
            data.recipes[recipeID] = nil
        elseif rec then
            local old, stored = CS.recipes[recipeID], data.recipes[recipeID]
            if not (stored and stored == old and SameRecipe(stored, rec)) then
                if old and IndexChanged(old, rec) then rebuild = true end
                CS:SetRecipe(recipeID, rec)
            end
        end
        -- a window lists other seasons' recipes too; one somebody has learned is proof it exists here
        if info and info.learned then CS:Prove(recipeID) end
        if ownWindow and info then
            known[recipeID] = info.learned and true or nil
            if not info.learned then unlearned = true end
        end
    end
    local prof = ProfessionName(C_TradeSkillUI.GetBaseProfessionInfo())
    -- Only a list that includes unlearned recipes is complete enough to hide built-in ones
    if ownWindow and unlearned and prof and prof ~= "" then
        if not SameSet(data.verified[prof], listed) then rebuild = true end
        data.verified[prof] = listed
    end
    -- IndexRecipe only adds, so drop entries for reagents a recipe no longer uses
    if rebuild then CS:RebuildIndex() end
    CS:KnownChanged()
    self:SendMessage("CRAFTSEEKER_RECIPES")
end

-- This character's professions and ranks, kept for the skill colours and for alts
local skillsSeen -- the ranks the spellbook was last read for
function Scanner:ReadSkills(events)
    local ranks, seen = {}, {}
    for _, index in pairs({ GetProfessions() }) do
        local name, _, rank, _, _, _, line = GetProfessionInfo(index)
        if name and not CS.IsSecret(name, rank, line) then
            name = PROFESSIONS[line or 0] or name
            ranks[name] = rank
            seen[#seen + 1] = name .. rank
        end
    end
    CS.data.skills[CS.CharKey()] = ranks
    CS.data.levels[CS.CharKey()] = UnitLevel("player")
    -- the spellbook only changes with a new recipe, a new rank or a new level (class spells)
    table.sort(seen)
    seen = table.concat(seen, ",") .. "," .. (UnitLevel("player") or 0)
    local learned = type(events) == "table" and (events.NEW_RECIPE_LEARNED or events.LEARNED_SPELL_IN_SKILL_LINE)
    if learned or seen ~= skillsSeen then
        skillsSeen = seen
        self:ReadSpellbook()
        -- skill colours and known marks changed: everything redraws
        self:SendMessage("CRAFTSEEKER_ITEMS")
    end
end

-- Recipes are spells the character knows, so no profession window is needed to mark them. Only adds: a window scan
-- stays the one place that clears a mark.
function Scanner:ReadSpellbook()
    if not (C_SpellBook and C_SpellBook.IsSpellKnown) then return end
    local me = CS.CharKey()
    local skills, known = CS.data.skills[me] or {}, CS.data.known[me]
    local class = CS.ClassName()
    local added = 0
    local level = UnitLevel("player") or 0
    for recipeID, rec in pairs(CS.recipes) do
        local rank = skills[rec.p]
        -- a recipe above the character's rank (or a class spell above its level) can't be known yet
        local reachable = rank and rank >= CS:SkillRange(recipeID)
            or rec.p == class and level >= (CS.BUILTIN_CLASS and CS.BUILTIN_CLASS[recipeID] or 0)
        if reachable and not known[recipeID] then
            local ok, has = pcall(C_SpellBook.IsSpellKnown, recipeID)
            if ok and has == true then
                known[recipeID] = true
                CS:Prove(recipeID)
                added = added + 1
            end
        end
    end
    if added > 0 then CS:KnownChanged() end
end

function Scanner:Reset()
    scanned = false
end

function Scanner:OnEnable()
    -- A new window, data source or recipe needs a fresh scan
    self:RegisterEvent("TRADE_SKILL_SHOW", "Reset")
    self:RegisterEvent("TRADE_SKILL_DATA_SOURCE_CHANGED", "Reset")
    self:RegisterEvent("NEW_RECIPE_LEARNED", "Reset")
    self:RegisterEvent("TRADE_SKILL_CLOSE", "Reset")
    -- Half a second of quiet lets the window finish loading; LIST_UPDATE covers data that was late
    self:RegisterBucketEvent({ "TRADE_SKILL_SHOW", "TRADE_SKILL_DATA_SOURCE_CHANGED", "NEW_RECIPE_LEARNED",
        "TRADE_SKILL_LIST_UPDATE" }, 0.5, "Scan")
    self:RegisterBucketEvent({ "SKILL_LINES_CHANGED", "TRADE_SKILL_SHOW", "NEW_RECIPE_LEARNED", "LEARNED_SPELL_IN_SKILL_LINE",
        "PLAYER_LEVEL_UP" }, 1, "ReadSkills")
    self:ReadSkills()
end
