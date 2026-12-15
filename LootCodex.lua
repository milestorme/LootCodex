-- LootCodex: Display loot tables for targeted mobs
-- Author: Coldnova

-- ============================================================
-- API compatibility (newer clients such as WoW Forever moved these into C_ namespaces)
-- ============================================================

local GetItemInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
local GetItemInfoInstant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant

local GetNumQuestLogEntries = GetNumQuestLogEntries
if type(GetNumQuestLogEntries) ~= "function" then
    GetNumQuestLogEntries = function()
        local n = C_QuestLog and C_QuestLog.GetNumQuestLogEntries and C_QuestLog.GetNumQuestLogEntries()
        return n or 0
    end
end

local GetQuestLogTitle = GetQuestLogTitle
if type(GetQuestLogTitle) ~= "function" then
    -- only the 4th return (isHeader) is used here
    GetQuestLogTitle = function(index)
        local info = C_QuestLog and C_QuestLog.GetInfo and C_QuestLog.GetInfo(index)
        if not info then return nil, nil, nil, true end
        return info.title, info.level, info.suggestedGroup, info.isHeader
    end
end

local function QuestObjectivesAt(index)
    local info = C_QuestLog and C_QuestLog.GetInfo and C_QuestLog.GetInfo(index)
    if not info or not info.questID or not C_QuestLog.GetQuestObjectives then return nil end
    return C_QuestLog.GetQuestObjectives(info.questID)
end

local GetNumQuestLeaderBoards = GetNumQuestLeaderBoards
if type(GetNumQuestLeaderBoards) ~= "function" then
    GetNumQuestLeaderBoards = function(index)
        local objectives = QuestObjectivesAt(index)
        return objectives and #objectives or 0
    end
end

local GetQuestLogLeaderBoard = GetQuestLogLeaderBoard
if type(GetQuestLogLeaderBoard) ~= "function" then
    GetQuestLogLeaderBoard = function(objIndex, index)
        local objectives = QuestObjectivesAt(index)
        local o = objectives and objectives[objIndex]
        if not o then return nil end
        return o.text, o.type, o.finished
    end
end

-- Keybinding localization
BINDING_HEADER_LOOTCODEX = "Loot Codex"
BINDING_NAME_LOOTCODEX_TOGGLE = "Toggle Loot Table"

-- Quality colors (fallback if ITEM_QUALITY_COLORS unavailable)
local QUALITY_COLORS = {
    [0] = {r = 0.62, g = 0.62, b = 0.62}, -- Poor (gray)
    [1] = {r = 1.00, g = 1.00, b = 1.00}, -- Common (white)
    [2] = {r = 0.12, g = 1.00, b = 0.00}, -- Uncommon (green)
    [3] = {r = 0.00, g = 0.44, b = 0.87}, -- Rare (blue)
    [4] = {r = 0.64, g = 0.21, b = 0.93}, -- Epic (purple)
    [5] = {r = 1.00, g = 0.50, b = 0.00}, -- Legendary (orange)
}

local QUALITY_NAMES = {
    [0] = "Poor",
    [1] = "Common",
    [2] = "Uncommon",
    [3] = "Rare",
    [4] = "Epic",
    [5] = "Legendary",
}

local ROW_HEIGHT = 26
local FRAME_WIDTH = 440
local FRAME_HEIGHT = 420
local ICON_SIZE = 22

local PREFIX = "|cff33ff99LootCodex:|r "

-- Helpers for item sources / waypoints (one table: the main chunk is close to Lua's 200 locals limit)
local Src = {awaiting={}}

-- Retain the native scroll bar and content height. Each physical row covers
-- one index modulo an even pool size, so scrolling preserves alternating stripes.
function Src.DisplayRows(scroll, child, pool, create, height, count, bind)
    local view = scroll.lcView
    if not view then
        view = {}
        scroll.lcView = view
        local function draw(offset, force)
            if view.reset then return end
            local visible = math.ceil(math.max(scroll:GetHeight() or 0, 360) / height)
            local size = 2 * math.ceil((visible + 4) / 2)
            local first = math.max(1, math.min(math.floor(offset / height) - 1, view.count - size + 1))
            if not force and first == view.first and size == view.size then return end
            view.first, view.size = first, size
            for i = first, math.min(view.count, first + size - 1) do
                local slot = (i - 1) % size + 1
                local row = pool[slot] or create(slot)
                if force or row.lcIndex ~= i then
                    row.lcIndex = i
                    row:ClearAllPoints()
                    row:SetPoint("TOPLEFT", child, "TOPLEFT", 0, -(i - 1) * height)
                    view.bind(row, i)
                end
            end
            for k = math.min(view.count, size) + 1, #pool do
                pool[k].lcIndex = nil
                pool[k]:Hide()
            end
        end
        view.draw = draw
        scroll:HookScript("OnVerticalScroll", function(_, offset) draw(offset) end)
    end
    view.reset = true
    view.count, view.bind = count, bind
    child:SetHeight(math.max(1, count * height))
    scroll:SetVerticalScroll(0)
    view.reset = false
    view.draw(0, true)
end

-- Item class is fixed for an item ID. Retry uncached or unavailable results.
do
    local classes = {}
    function Src.ItemClass(id)
        local c = classes[id]
        if c then return c end
        if not GetItemInfoInstant then return end
        local ok, _, _, _, _, _, value = pcall(GetItemInfoInstant, id)
        if ok and type(value) == "number" then classes[id] = value; return value end
    end
end

-- ============================================================
-- Settings Defaults
-- ============================================================

local DEFAULTS = {
    minQuality = 2,    -- Uncommon (green) and above
    alwaysShowQuestItems = true, -- Show quest items regardless of minQuality
    minDropRate = 0,   -- Show all drop rates
    maxItems = 0,      -- Unlimited
    showTooltip = true, -- Show loot sources in item tooltips
    showWorldDrops = false, -- Include reference/world-drop items
    showTooltipDrops = true, -- Show top drops by drop rate in NPC tooltip
    tooltipDropsQuestOnly = true, -- Hide completed/finished quest items from NPC tooltip
    tooltipPinQuestItems = true, -- Always list items needed for active quests in the NPC tooltip (first)
    showTooltipValue = true, -- Show most valuable drop in NPC tooltip (requires AH addon)
    tooltipValueItems = 3, -- Number of most valuable items to show in NPC tooltip
    tooltipSourceItems = 5, -- Number of source mobs to show in item tooltip
    showMoney = false, -- Show average money drop
    showTooltipProfit = false, -- Show profit probability thresholds in NPC tooltip
    profitThresholds = {99, 50, 1}, -- Which profit thresholds to display
    showMinimapButton = true, -- Show the minimap button
    showPickpocket = true, -- Show pickpocketing loot (only for rogues)
    showSkinning = true, -- Show skinning loot (only with the Skinning profession)
    showCreatedBy = true, -- Show the profession that creates an item in item tooltips
    showVendors = true, -- Show the vendors that sell an item in item tooltips
    showQuestRewards = true, -- Show the quests that reward an item in item tooltips
    showCurrency = true, -- Show currency dropped by NPCs (loot window, NPC tooltip)
    rateShowPercent = true, -- Drop chance as a percentage (12%)
    rateShowOneIn = false,  -- Drop chance as "1 in N" (1/8)
    rateShowKills = false,  -- Kills needed for the item to drop with rateKillsConfidence chance (37x)
    rateKillsConfidence = 90, -- Confidence (%) for rateShowKills, 50-99.9
}

local ALL_PROFIT_THRESHOLDS = {99, 75, 66, 50, 33, 25, 1}
local SETTINGS_VERSION = 8  -- bump when defaults change

local function CopyDefault(v)
    if type(v) == "table" then
        local t = {}
        for i, e in ipairs(v) do t[i] = e end
        return t
    end
    return v
end

local function InitSettings()
    if type(LootCodexSettings) ~= "table" then
        LootCodexSettings = {}
    end
    for k, v in pairs(DEFAULTS) do
        if type(LootCodexSettings[k]) ~= type(v) then
            LootCodexSettings[k] = CopyDefault(v)
        end
    end
    local s = LootCodexSettings
    for _, threshold in ipairs(s.profitThresholds) do
        if type(threshold) ~= "number" or threshold < 0 or threshold > 100 then
            s.profitThresholds = CopyDefault(DEFAULTS.profitThresholds)
            break
        end
    end
    if s.minQuality % 1 ~= 0 or not QUALITY_NAMES[s.minQuality] then s.minQuality = DEFAULTS.minQuality end
    s.minDropRate = math.max(0, math.min(100, s.minDropRate))
    for _, key in ipairs({"tooltipSourceItems","tooltipValueItems"}) do
        s[key] = math.max(1, math.min(10, math.floor(s[key])))
    end
    LootCodexSettings._settingsVersion = SETTINGS_VERSION
end

local function IsAHAddonAvailable()
    if Auctionator and Auctionator.API and Auctionator.API.v1 then return true end
    if AucAdvanced and AucAdvanced.API and AucAdvanced.API.GetMarketValue then return true end
    return false
end

local function GetAHAddonName()
    local names = {}
    if Auctionator and Auctionator.API and Auctionator.API.v1 then names[#names + 1] = "Auctionator" end
    if AucAdvanced and AucAdvanced.API and AucAdvanced.API.GetMarketValue then names[#names + 1] = "Auctioneer" end
    if #names > 0 then return table.concat(names, " + ") end
    return nil
end

-- ============================================================
-- Instance Difficulty Detection
-- ============================================================

-- Map WoW difficultyID -> list of loot mode IDs to check (in priority order)
-- WoW difficulty IDs: 1=Normal, 2=Heroic, 3=10P, 4=25P, 9=40P
--   148=20P(ZG/AQ20), 173=Normal(Classic), 174=Heroic(Classic)
--   175=10P(Classic), 176=25P(Classic), 193=10P Heroic(Classic), 194=25P Heroic(Classic)
-- Wowhead loot modes in DB: 1=Normal, 2=Heroic, 3=10-man, 4=25-man, 9=40-man,
--   14=Anniv Heroic (Classic), 148=20-player (ZG/AQ20), 174=Anniv Heroic (TBC)
local DIFFICULTY_TO_LOOT_MODES = {
    [1]   = {1},                  -- Normal Dungeon
    [2]   = {2, 14, 174},        -- Heroic Dungeon
    [3]   = {3, 9, 1},           -- 10-player Raid
    [4]   = {4, 9, 1},           -- 25-player Raid
    [9]   = {9},                  -- 40-player Raid
    [148] = {148, 14, 174},      -- 20-player Raid (ZG/AQ20 Anniversary)
    [173] = {1},                  -- Normal Dungeon (Classic Anniversary)
    [174] = {2, 14, 174},        -- Heroic Dungeon (Classic Anniversary)
    [175] = {3, 9, 1},           -- 10-player Raid (Classic Anniversary)
    [176] = {4, 9, 1},           -- 25-player Raid (Classic Anniversary)
    [193] = {2, 14, 174, 3, 9},  -- 10-player Heroic Raid (Classic Anniversary)
    [194] = {2, 14, 174, 4, 9},  -- 25-player Heroic Raid (Classic Anniversary)
}

local function GetCurrentLootModes()
    local _, _, difficultyID = GetInstanceInfo()
    if not difficultyID or difficultyID == 0 then
        return false  -- not in an instance, show overall rates
    end
    -- Wowhead loot modes are the game's difficulty IDs, so an unknown difficulty
    -- (e.g. WoW Forever's 185 / 186 / 207) maps to itself
    return DIFFICULTY_TO_LOOT_MODES[difficultyID] or {difficultyID}
end

local function IsWorldDrop(entry)
    return entry[6] == 1
end

local function GetItemModeRate(entry, whModes)
    local modes = entry[5]
    if not modes or modes == 0 or type(modes) ~= "table" then
        return entry[3], true  -- no mode data, use overall rate, always visible
    end

    if whModes == nil then whModes = GetCurrentLootModes() end
    if not whModes then
        return entry[3], true  -- outside instance, show overall rate
    end

    -- Check if item has a rate for any of the current difficulty's mode IDs
    for _, modeID in ipairs(whModes) do
        local modeRate = modes[modeID]
        if modeRate then
            return modeRate, true
        end
    end

    -- Item has mode data but not for current difficulty — check if it drops at all
    -- If it only has modes we're not in, hide it
    local hasAnyMode = false
    for _ in pairs(modes) do
        hasAnyMode = true
        break
    end
    if hasAnyMode then
        return entry[3], false  -- has modes but none match: don't show in instance
    end

    return entry[3], true  -- shouldn't reach here
end

-- ============================================================
-- NPC ID Extraction
-- ============================================================

-- Newer clients can return "secret" values (e.g. GUIDs in combat) that must not be
-- parsed or compared; treat them as unavailable.
local function IsSecret(v)
    return issecretvalue and issecretvalue(v) or false
end

-- Kills needed so that an item with `rate` % drop chance drops at least once
-- with `confidence` % probability
local function KillsForChance(rate, confidence)
    local p = rate / 100
    if p >= 1 then return 1 end
    local c = math.min(math.max(confidence, 1), 99.9) / 100
    return math.max(1, math.ceil(math.log(1 - c) / math.log(1 - p) - 1e-9))
end

local function FormatPercent(rate)
    if rate > 0 and rate < 0.01 then return "<0.01%" end
    local text = string.format("%.2f", rate):gsub("0+$", ""):gsub("%.$", "")
    return text .. "%"
end

-- Number of drop chance formats enabled in the settings (at least 1)
local function RateFormatCount()
    local s = LootCodexSettings
    if not s then return 1 end
    local n = (s.rateShowPercent and 1 or 0) + (s.rateShowOneIn and 1 or 0) + (s.rateShowKills and 1 or 0)
    return math.max(n, 1)
end

-- Drop rate text; a negative rate means "drops, but rate unknown" (Forever-only data).
-- Shows the formats chosen in the settings: 12%, 1/8, 37x (kills for the chosen chance).
local function FormatRate(rate)
    if rate < 0 then return "?" end
    local s = LootCodexSettings
    if not s or rate == 0 then return FormatPercent(rate) end
    local parts = {}
    if s.rateShowPercent then parts[#parts + 1] = FormatPercent(rate) end
    if s.rateShowOneIn then
        parts[#parts + 1] = "1/" .. math.max(1, math.floor(100 / rate + 0.5))
    end
    if s.rateShowKills then
        local k = KillsForChance(rate, s.rateKillsConfidence or 90)
        parts[#parts + 1] = (k > 9999 and ">9999" or tostring(k)) .. "x"
    end
    if #parts == 0 then return FormatPercent(rate) end
    return table.concat(parts, " \194\183 ")
end

local function GetTargetNpcID()
    local guid = UnitGUID("target")
    if IsSecret(guid) or not guid then return nil end

    local unitType = strsplit("-", guid)
    if unitType ~= "Creature" and unitType ~= "Vehicle" then
        return nil
    end

    local _, _, _, _, _, npcID = strsplit("-", guid)
    return tonumber(npcID)
end

-- ============================================================
-- Quality Color Helper
-- ============================================================

local function GetQualityColor(quality)
    if ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality] then
        local c = ITEM_QUALITY_COLORS[quality]
        return c.r, c.g, c.b
    end
    local c = QUALITY_COLORS[quality] or QUALITY_COLORS[1]
    return c.r, c.g, c.b
end

-- ============================================================
-- Main Frame Creation
-- ============================================================

local frame = CreateFrame("Frame", "LootCodexFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate")
frame:SetSize(FRAME_WIDTH, FRAME_HEIGHT)
frame:SetPoint("CENTER")
frame:SetMovable(true)
frame:EnableMouse(true)
frame:RegisterForDrag("LeftButton")
frame:SetScript("OnDragStart", frame.StartMoving)
frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
frame:SetClampedToScreen(true)
frame:SetFrameStrata("DIALOG")
frame:Hide()

-- Backdrop
frame:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
    tile = true, tileSize = 32, edgeSize = 32,
    insets = {left = 11, right = 12, top = 12, bottom = 11},
})
frame:SetBackdropColor(0, 0, 0, 0.9)

-- Title text
local titleText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
titleText:SetPoint("TOP", 0, -18)
titleText:SetText("Loot Codex")

-- Subtitle (mob name)
local subtitleText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
subtitleText:SetPoint("TOP", titleText, "BOTTOM", 0, -4)
subtitleText:SetText("")

-- Filter info text
local filterText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
filterText:SetPoint("TOP", subtitleText, "BOTTOM", 0, -2)
filterText:SetTextColor(0.6, 0.6, 0.6)
filterText:SetText("")

-- Close button
local closeBtn = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
closeBtn:SetPoint("TOPRIGHT", -5, -5)

-- Make it closeable with Escape
tinsert(UISpecialFrames, "LootCodexFrame")

-- ============================================================
-- Scroll Frame
-- ============================================================

local scrollFrame = CreateFrame("ScrollFrame", "LootCodexScrollFrame", frame, "UIPanelScrollFrameTemplate")
scrollFrame:SetPoint("TOPLEFT", 16, -72)
scrollFrame:SetPoint("BOTTOMRIGHT", -34, 16)

local scrollChild = CreateFrame("Frame", nil, scrollFrame)
scrollChild:SetSize(FRAME_WIDTH - 50, 1) -- height set dynamically
scrollFrame:SetScrollChild(scrollChild)

-- ============================================================
-- Item Row Pool
-- ============================================================

local rows = {}

local function CreateRow(index)
    local row = CreateFrame("Button", nil, scrollChild)
    row:SetSize(FRAME_WIDTH - 55, ROW_HEIGHT)
    row:SetPoint("TOPLEFT", 0, -(index - 1) * ROW_HEIGHT)

    -- Highlight texture
    local highlight = row:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints()
    highlight:SetColorTexture(1, 1, 1, 0.1)

    -- Item icon
    local icon = row:CreateTexture(nil, "ARTWORK")
    icon:SetSize(ICON_SIZE, ICON_SIZE)
    icon:SetPoint("LEFT", 4, 0)
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    row.icon = icon

    -- Item name
    local nameText = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    nameText:SetPoint("LEFT", icon, "RIGHT", 6, 0)
    nameText:SetPoint("RIGHT", row, "RIGHT", -110, 0)
    nameText:SetJustifyH("LEFT")
    nameText:SetWordWrap(false)
    row.nameText = nameText

    -- Drop rate
    local rateText = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    rateText:SetPoint("RIGHT", -4, 0)
    rateText:SetJustifyH("RIGHT")
    rateText:SetWidth(60)
    row.rateText = rateText

    -- Loot count
    local countText = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    countText:SetPoint("RIGHT", rateText, "LEFT", -2, 0)
    countText:SetJustifyH("RIGHT")
    countText:SetTextColor(0.6, 0.8, 0.6)
    row.countText = countText

    -- Tooltip on enter
    row:SetScript("OnEnter", function(self)
        if self.itemID then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetHyperlink("item:" .. self.itemID)
            GameTooltip:Show()
        elseif self.currencyID then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            if not pcall(GameTooltip.SetHyperlink, GameTooltip, "currency:" .. self.currencyID) then
                local info = LootCodexDB_CurrencyInfo and LootCodexDB_CurrencyInfo[self.currencyID]
                GameTooltip:AddLine(info and info[1] or "Currency")
            end
            GameTooltip:Show()
        end
    end)
    row:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)

    -- Click handler (shift-click to link in chat)
    row:SetScript("OnClick", function(self)
        if self.itemID and IsModifiedClick("CHATLINK") then
            local _, link = GetItemInfo(self.itemID)
            if link then
                ChatEdit_InsertLink(link)
            end
        end
    end)

    rows[index] = row
    return row
end

-- ============================================================
-- Quest Item Detection
-- ============================================================

local lcScanTip = CreateFrame("GameTooltip", "LootCodexScanTip", nil, "GameTooltipTemplate")
lcScanTip:SetOwner(WorldFrame, "ANCHOR_NONE")
local lcQuestStartCache = {}

local function IsQuestStartItem(itemID)
    if lcQuestStartCache[itemID] ~= nil then return lcQuestStartCache[itemID] end
    lcScanTip:ClearLines()
    lcScanTip:SetHyperlink("item:" .. itemID)
    for i = 1, lcScanTip:NumLines() do
        local font = _G["LootCodexScanTipTextLeft" .. i]
        if not font then return false end
        local text = font:GetText()
        if IsSecret(text) then return false end
        if text and ITEM_STARTS_QUEST and text == ITEM_STARTS_QUEST then
            lcQuestStartCache[itemID] = true
            return true
        end
    end
    if lcScanTip:NumLines() > 0 then lcQuestStartCache[itemID] = false end
    return false
end

-- Item name and count of a quest objective text. Older clients write "Name: 2/8",
-- C_QuestLog.GetQuestObjectives may write "2/8 Name".
function Src.ParseObjective(desc)
    local name, have, need = desc:match("^(.-):%s*(%d+)%s*/%s*(%d+)%s*$")
    if not name then
        have, need, name = desc:match("^%s*(%d+)%s*/%s*(%d+)%s+(.-)%s*$")
    end
    if name and name ~= "" then return name, tonumber(have), tonumber(need) end
end

-- Build a lookup table of quest item objectives from the quest log (once),
-- so a whole loot table can check quest status per item without re-iterating the log.
-- Returns {[itemName] = {"needed", numHave, numNeeded} or {"done"}}
local function BuildQuestItemLookup()
    local lookup = {}
    if not GetNumQuestLogEntries then return lookup end
    local numEntries = GetNumQuestLogEntries()
    for qi = 1, numEntries do
        local _, _, _, isHeader = GetQuestLogTitle(qi)
        if not isHeader then
            local numObj = GetNumQuestLeaderBoards(qi) or 0
            for oi = 1, numObj do
                local desc, _, isCompleted = GetQuestLogLeaderBoard(oi, qi)
                local objName, numHave, numNeeded
                if not IsSecret(desc) and not IsSecret(isCompleted) and desc then objName, numHave, numNeeded = Src.ParseObjective(desc) end
                if objName then
                    local done = isCompleted or (numHave and numNeeded and numHave >= numNeeded)
                    local prev = lookup[objName]
                    -- the same item for two quests: "needed" wins over "done"
                    if not prev or (prev[1] == "done" and not done) then
                        lookup[objName] = done and {"done"} or {"needed", numHave, numNeeded}
                    end
                end
            end
        end
    end
    return lookup
end

-- Returns nil if not a quest item (or a quest item that drops regardless of quests).
-- Returns "needed", have, needed  if the player is on a quest needing this item.
-- Returns "done" if quest objective is completed.
-- Returns "available" if bound quest item but quest is not in the log (startable/repeatable/not picked up).
local function GetQuestItemStatusFast(itemID, questLookup)
    if Src.ItemClass(itemID) ~= 12 then return nil end  -- not a quest item
    if questLookup then
        if not questLookup.byName then questLookup.byName = BuildQuestItemLookup() end
        questLookup = questLookup.byName
    else
        questLookup = BuildQuestItemLookup()
    end

    local itemName, _, _, _, _, _, _, _, _, _, _, _, _, bindType = GetItemInfo(itemID)
    if not itemName then
        -- not in the client cache yet: take the name from the loot data
        local idx = LootCodexDB_ItemIndex and LootCodexDB_ItemIndex[itemID]
        itemName = idx and idx[1]
    end

    local entry = itemName and questLookup[itemName]
    if entry then
        return entry[1], entry[2], entry[3]
    end

    -- bound (or unknown, not cached yet) quest item whose quest is not in the log: won't drop
    if bindType == nil or bindType > 0 then
        if bindType and IsQuestStartItem(itemID) then return nil end  -- quest-starting items should always show
        return "available"
    end
    return nil  -- unbound/tradeable quest item: drops regardless of quest status
end

local function GetQuestItemStatus(itemID)
    return GetQuestItemStatusFast(itemID, nil)
end

-- Quality filter: quality >= minQ, or a quest item when alwaysShowQuestItems is on
function Src.PassesQuality(itemID, quality, minQ)
    if quality >= minQ then return true end
    if not LootCodexSettings.alwaysShowQuestItems or not GetItemInfoInstant then return false end
    return Src.ItemClass(itemID) == 12
end

local function GetProfessionTag(itemID)
    if Src.ItemClass(itemID) ~= 9 then return "" end
    local ok, _, _, itemSubType, _, _, classID = pcall(GetItemInfoInstant, itemID)
    if not ok or classID ~= 9 then return "" end
    if not itemSubType or itemSubType == "" then return "" end
    local _, _, _, _, _, _, _, _, _, _, _, _, _, bindType = GetItemInfo(itemID)
    if bindType and bindType ~= 1 then return "" end
    return " |cffbbbbbb(requires " .. itemSubType .. ")|r"
end

-- ============================================================
-- Populate Loot List (with filtering)
-- ============================================================

local GOLD_ICON = "|TInterface\\MoneyFrame\\UI-GoldIcon:14:14:2:0|t"
local SILVER_ICON = "|TInterface\\MoneyFrame\\UI-SilverIcon:14:14:2:0|t"
local COPPER_ICON = "|TInterface\\MoneyFrame\\UI-CopperIcon:14:14:2:0|t"

local function FormatPrice(copper)
    if copper <= 0 then return "-" end
    local gold = math.floor(copper / 10000)
    local silver = math.floor((copper % 10000) / 100)
    local cop = math.floor(copper % 100)
    local parts = ""
    if gold > 0 then
        parts = gold .. GOLD_ICON .. " "
        parts = parts .. string.format("%02d", silver) .. SILVER_ICON .. " "
    elseif silver > 0 then
        parts = silver .. SILVER_ICON .. " "
    end
    return parts .. string.format("%02d", cop) .. COPPER_ICON
end

local function FormatStack(entry)
    local stack = entry[7]
    if not stack then return "" end
    local mn, mx = stack[1], stack[2]
    if mn == mx and mn > 1 then return mn .. "x " end
    if mn ~= mx then return mn .. "-" .. mx .. "x " end
    return ""
end

-- Pickpocketing (rogues) / skinning (skinners) loot; the tables exist only in the Forever data
local SKINNING_SKILL_LINE = 393
local SKINNING_SPELLS = {8613, 8617, 8618, 10768}   -- Apprentice .. Artisan Skinning

local function IsRogue()
    local _, playerClass = UnitClass("player")
    return playerClass == "ROGUE"
end

local function DetectSkinning()
    if GetProfessions and GetProfessionInfo then           -- newer clients
        local ok, p1, p2 = pcall(GetProfessions)
        if ok then
            for _, idx in pairs({p1, p2}) do               -- nil = no profession in that slot
                local _, _, _, _, _, _, skillLine = GetProfessionInfo(idx)
                if skillLine == SKINNING_SKILL_LINE then return true end
            end
        end
    end
    if GetNumSkillLines and GetSkillLineInfo then          -- classic skill list
        local skinName = GetSpellInfo and GetSpellInfo(SKINNING_SPELLS[1])
        if C_Spell and C_Spell.GetSpellName then skinName = C_Spell.GetSpellName(SKINNING_SPELLS[1]) or skinName end
        for i = 1, GetNumSkillLines() do
            local name, isHeader = GetSkillLineInfo(i)
            if not isHeader and name and (name == skinName or name == "Skinning") then return true end
        end
    end
    local known = IsPlayerSpell or IsSpellKnown
    if known then
        for _, id in ipairs(SKINNING_SPELLS) do
            if known(id) then return true end
        end
    end
    return false
end

local skinningCache, skinningCheckedAt = false, -100
local function IsSkinner()
    local now = GetTime()
    if now - skinningCheckedAt > 5 then                    -- professions rarely change
        skinningCheckedAt = now
        local ok, result = pcall(DetectSkinning)
        skinningCache = ok and result or false
    end
    return skinningCache
end

local EXTRA_LOOT = {
    {db = "LootCodexDB_Pickpocket", setting = "showPickpocket", label = "Pickpocketing",
     source = "Pickpocketed from:", tag = "|cff9999ff[pickpocket]|r", available = IsRogue},
    {db = "LootCodexDB_Skinning", setting = "showSkinning", label = "Skinning",
     source = "Skinned from:", tag = "|cffcc9966[skinning]|r", available = IsSkinner},
    {db = "LootCodexDB_Currency", setting = "showCurrency", label = "Currency",
     tag = "|cff66ccff[currency]|r", available = function() return true end, currency = true},
}

function Src.CurrencyIcon(currencyID)
    local info = LootCodexDB_CurrencyInfo and LootCodexDB_CurrencyInfo[currencyID]
    if info and info[2] ~= "" then return "Interface\\Icons\\" .. info[2] end
    return "Interface\\Icons\\INV_Misc_Coin_01"
end

local function ExtraLootEnabled(kind)
    return LootCodexSettings[kind.setting] and kind.available()
end

local function GetExtraLoot(kind, npcID)
    if not ExtraLootEnabled(kind) then return nil end
    local t = _G[kind.db]
    return t and t[npcID]
end

-- LootCodexDB_ItemIndex sources: flat {npc1, rate1, npc2, rate2, ...} in the Forever data
-- (one table per item instead of one per source: much less memory), {{npc, rate}, ...} otherwise
function Src.IndexSources(list, limit)
    if not list or type(list[1]) ~= "number" then return list or {} end
    local out = {}
    for i = 1, math.min(#list, limit and limit * 2 or #list) - 1, 2 do out[#out + 1] = {list[i], list[i + 1]} end
    return out
end

function Src.IndexSourceCount(list)
    if not list then return 0 end
    return type(list[1]) == "number" and math.floor(#list / 2) or #list
end

-- Item sources: crafting professions and vendors (Forever data)
Src.SKILL_NAMES = {
    [171] = "Alchemy", [164] = "Blacksmithing", [333] = "Enchanting", [202] = "Engineering",
    [165] = "Leatherworking", [197] = "Tailoring", [186] = "Mining", [182] = "Herbalism",
    [393] = "Skinning", [185] = "Cooking", [129] = "First Aid", [356] = "Fishing",
}

local function ItemNameByID(itemID)
    local name = GetItemInfo(itemID)
    if name then return name end
    local ii = (LootCodexDB_ItemIndex and LootCodexDB_ItemIndex[itemID])
        or (LootCodexDB_ObjectItemIndex and LootCodexDB_ObjectItemIndex[itemID])
    return ii and ii[1] or ("item " .. itemID)
end

-- "1g 20s", "15 Necrotic Rune", "1g + 2 Arcanite Bar", ...
local function FormatVendorCost(offer, formatPrice)
    local parts = {}
    if offer[2] > 0 then parts[#parts + 1] = formatPrice(offer[2]) end
    if type(offer[5]) == "table" then
        for _, it in ipairs(offer[5]) do parts[#parts + 1] = it[2] .. " " .. ItemNameByID(it[1]) end
    end
    if type(offer[6]) == "table" then
        for _, cur in ipairs(offer[6]) do
            local info = C_CurrencyInfo and C_CurrencyInfo.GetCurrencyInfo and C_CurrencyInfo.GetCurrencyInfo(cur[1])
            parts[#parts + 1] = cur[2] .. " " .. (info and info.name or ("currency " .. cur[1]))
        end
    end
    return #parts > 0 and table.concat(parts, " + ") or "?"
end

-- Vendor offers of an item the player can use: own faction only, vendors in the current
-- zone first, then cheapest. Offer: {npcID, copper, count, limited, items, currencies, side,
-- standing, factionID}
Src.STANDING_NAMES = {[0] = "Hated", "Hostile", "Unfriendly", "Neutral", "Friendly", "Honored", "Revered", "Exalted"}

function Src.NpcZone(npcID)
    local info = LootCodexDB_Names and LootCodexDB_Names[npcID]
    return info and info[2] or ""
end

function Src.NpcName(npcID)
    local info = LootCodexDB_Names and LootCodexDB_Names[npcID]
    return info and info[1] or ("NPC " .. npcID)
end

function Src.PlayerSide()
    local faction = UnitFactionGroup and UnitFactionGroup("player")
    return faction == "Alliance" and 1 or faction == "Horde" and 2 or 3
end

function Src.VisibleVendorOffers(itemID)
    local offers = LootCodexDB_Vendors and LootCodexDB_Vendors[itemID]
    if not offers then return nil end
    local side = Src.PlayerSide()
    local hidden = side == 1 and 2 or side == 2 and 1 or -1
    local zone = GetRealZoneText and GetRealZoneText() or ""
    local list = {}
    for _, o in ipairs(offers) do
        if o[7] ~= hidden then list[#list + 1] = o end
    end
    table.sort(list, function(a, b)
        local az, bz = Src.NpcZone(a[1]) == zone, Src.NpcZone(b[1]) == zone
        if az ~= bz then return az end
        if a[2] ~= b[2] then return a[2] < b[2] end
        return a[1] < b[1]
    end)
    return list
end

-- Player's standing with a faction, game scale (1 Hated .. 8 Exalted), or nil
function Src.PlayerStanding(factionID)
    if C_Reputation and C_Reputation.GetFactionDataByID then
        local ok, data = pcall(C_Reputation.GetFactionDataByID, factionID)
        if ok and type(data) == "table" and type(data.reaction) == "number" then return data.reaction end
    end
    if GetFactionInfoByID then
        local ok, _, _, standingID = pcall(GetFactionInfoByID, factionID)
        if ok and type(standingID) == "number" then return standingID end
    end
    return nil
end

-- "Vendor (Zone) limited Honored Timbermaw Hold", "5x 1g 20s"
function Src.VendorOfferText(o)
    local left = Src.NpcName(o[1])
    local zone = Src.NpcZone(o[1])
    if zone ~= "" then left = left .. " (" .. zone .. ")" end
    if o[4] == 1 then left = left .. " |cff888888limited|r" end
    if o[8] and o[8] > 0 then
        local need = Src.STANDING_NAMES[o[8]] or ("standing " .. o[8])
        local faction = o[9] and LootCodexDB_Factions and LootCodexDB_Factions[o[9]]
        local color = "|cffaaaaaa"                      -- unknown standing
        local have = o[9] and o[9] > 0 and Src.PlayerStanding(o[9])
        if have then color = (have >= o[8] + 1) and "|cff33ff33" or "|cffff5555" end
        left = left .. " " .. color .. need .. (faction and (" " .. faction) or "") .. "|r"
    end
    local right = FormatVendorCost(o, FormatPrice)
    if o[3] > 1 then right = o[3] .. "x " .. right end
    return left, right
end

-- Quest rewards of an item for the player's faction and class, closest to the player's level
-- first. Reward: {questID, choice, count, side, reqclass}. Wowhead's quest lists carry no race
-- requirement, so race-only quests of the own faction are shown too.
function Src.VisibleQuestRewards(itemID)
    local rewards = LootCodexDB_QuestRewards and LootCodexDB_QuestRewards[itemID]
    if not rewards then return nil end
    local side = Src.PlayerSide()
    local _, _, classID = UnitClass("player")
    local classBit = classID and 2 ^ (classID - 1) or 0
    local playerLevel = UnitLevel and UnitLevel("player") or 0
    local list = {}
    for _, r in ipairs(rewards) do
        local sideOK = r[4] == 3 or r[4] == 0 or side == 3 or r[4] == side
        local classOK = r[5] == 0 or classBit == 0 or (math.floor(r[5] / classBit) % 2 == 1)
        if sideOK and classOK then list[#list + 1] = r end
    end
    local function lvl(r)
        local q = LootCodexDB_Quests and LootCodexDB_Quests[r[1]]
        return q and q[3] or 0
    end
    table.sort(list, function(a, b)
        local da, db = math.abs(lvl(a) - playerLevel), math.abs(lvl(b) - playerLevel)
        if da ~= db then return da < db end
        return a[1] < b[1]
    end)
    return list
end

-- Quest giver of a quest: npcID (number), object name (string) or nil
function Src.QuestGiver(questID)
    local q = LootCodexDB_Quests and LootCodexDB_Quests[questID]
    local g = q and q[4]
    if g == 0 then return nil end
    return g
end

-- "In Dreams (Highlord Taelan Fordring, Western Plaguelands)", "level 60 (choice)"
function Src.QuestRewardText(r)
    local q = LootCodexDB_Quests and LootCodexDB_Quests[r[1]]
    local left = (r[3] > 1 and (r[3] .. "x ") or "") .. (q and q[1] or ("Quest " .. r[1]))
    local where = {}
    local giver = Src.QuestGiver(r[1])
    if type(giver) == "number" then
        where[#where + 1] = Src.NpcName(giver)
    elseif type(giver) == "string" then
        where[#where + 1] = giver
    end
    if q and q[2] ~= "" then where[#where + 1] = q[2] end
    if #where > 0 then left = left .. " |cff999999(" .. table.concat(where, ", ") .. ")|r" end
    local right = (q and q[3] > 0) and ("level " .. q[3]) or ""
    if r[2] == 1 then right = right .. " (choice)" end
    return left, right
end

-- ============================================================
-- Waypoints (TomTom, else the built-in map pin)
-- ============================================================

function Src.PlayerMapPosition()
    if not (C_Map and C_Map.GetBestMapForUnit) then return nil end
    local map = C_Map.GetBestMapForUnit("player")
    if not map then return nil end
    local pos = C_Map.GetPlayerMapPosition and C_Map.GetPlayerMapPosition(map, "player")
    if not pos then return map end
    local x, y = pos:GetXY()
    return map, x * 100, y * 100
end

-- Nearest known spawn point of an NPC: on the player's map if possible, else the map with most points
function Src.NearestSpawn(npcID)
    local spawns = LootCodexDB_Spawns and LootCodexDB_Spawns[npcID]
    if not spawns then return nil end
    local pmap, px, py = Src.PlayerMapPosition()
    local best, bm, bx, by
    for mi, m in ipairs(spawns) do
        for i = 2, #m - 1, 2 do
            local d
            if m[1] == pmap and px then
                d = (m[i] - px) ^ 2 + (m[i + 1] - py) ^ 2
            elseif m[1] == pmap then
                d = 1e6 + i
            else
                d = 1e8 + mi * 1000 + i
            end
            if not best or d < best then best, bm, bx, by = d, m[1], m[i], m[i + 1] end
        end
    end
    return bm, bx, by
end

function Src.SetWaypoint(npcID)
    local name = Src.NpcName(npcID)
    local map, x, y = Src.NearestSpawn(npcID)
    if not map then
        print(PREFIX .. "No known location for " .. name .. ".")
        return false
    end
    return Src.SetWaypointAt(map, x, y, name)
end

-- Waypoint at map coordinates (0-100): TomTom arrow, else the game's map pin
function Src.SetWaypointAt(map, x, y, name)
    local mapInfo = C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(map)
    local where = string.format("%s %.1f, %.1f", mapInfo and mapInfo.name or ("map " .. map), x, y)
    if TomTom and TomTom.AddWaypoint then
        TomTom:AddWaypoint(map, x / 100, y / 100, {title = name, persistent = false, minimap = true, world = true})
    elseif C_Map and C_Map.SetUserWaypoint and UiMapPoint and UiMapPoint.CreateFromCoordinates
        and (not C_Map.CanSetUserWaypointOnMap or C_Map.CanSetUserWaypointOnMap(map)) then
        C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(map, x / 100, y / 100))
        if C_SuperTrack and C_SuperTrack.SetSuperTrackedUserWaypoint then
            C_SuperTrack.SetSuperTrackedUserWaypoint(true)
        end
    else
        print(PREFIX .. name .. ": " .. where .. " (no waypoint support, install TomTom)")
        return true
    end
    print(PREFIX .. "Waypoint: " .. name .. " (" .. where .. ")")
    return true
end

-- /lc way <name>: NPC by exact name, else the first name containing the text (with a known location)
function Src.FindNpcByName(text)
    if not LootCodexDB_Names then return nil end
    local lower = strlower(text)
    local partial
    for npcID, info in pairs(LootCodexDB_Names) do
        local n = strlower(info[1])
        if LootCodexDB_Spawns and LootCodexDB_Spawns[npcID] then
            if n == lower then return npcID end
            if not partial and string.find(n, lower, 1, true) then partial = npcID end
        end
    end
    return partial
end

local function HasExtraLoot(npcID)
    for _, kind in ipairs(EXTRA_LOOT) do
        if GetExtraLoot(kind, npcID) then return true end
    end
    return false
end

function Src.DrawLootRows(filtered, questProgress)
    Src.DisplayRows(scrollFrame, scrollChild, rows, CreateRow, ROW_HEIGHT, #filtered, function(row, i)
        local entry = filtered[i]
        local itemID, itemName, dropRate, quality = entry[1], entry[2], entry[3], entry[4]

        row.itemID = itemID

        -- Set name and color
        local r, g, b = GetQualityColor(quality)
        row.nameText:SetText(FormatStack(entry) .. itemName .. GetProfessionTag(itemID)
            .. (entry.tag and (" " .. entry.tag) or ""))
        row.nameText:SetTextColor(r, g, b)

        -- Set drop rate text (wider column when several formats are shown)
        local rateW = 20 + 40 * RateFormatCount()
        row.rateText:SetWidth(rateW)
        row.nameText:SetPoint("RIGHT", row, "RIGHT", -(rateW + 50), 0)
        row.rateText:SetText(FormatRate(dropRate))

        -- Set quest progress
        local qp = questProgress[itemID]
        if qp then
            row.countText:SetText(qp[1] .. "/" .. qp[2])
            row.countText:SetTextColor(1, 0.82, 0)  -- quest yellow
        else
            row.countText:SetText("")
        end

        -- Set icon (try sync API first, then async GetItemInfo)
        local texture
        if entry.currencyID then
            texture = Src.CurrencyIcon(entry.currencyID)
        elseif C_Item and C_Item.GetItemIconByID then
            texture = C_Item.GetItemIconByID(itemID)
        end
        if not texture then
            local _, _, _, _, _, _, _, _, _, tex = GetItemInfo(itemID)
            texture = tex
        end
        row.icon:SetTexture(texture or "Interface\\Icons\\INV_Misc_QuestionMark")
        row.currencyID = entry.currencyID
        if entry.currencyID then row.itemID = nil end

        row:Show()
    end)

end

local function PopulateLoot(npcID, mobName)
    local lootData = LootCodexDB[npcID]
    if not lootData and not HasExtraLoot(npcID) then
        return false
    end
    lootData = lootData or {}

    local s = LootCodexSettings
    local minQ = s.minQuality
    local minDR = s.minDropRate


    -- Collect all items: direct drops + merged reference table items
    -- Use a map to dedup (keep highest drop rate per itemID)
    local itemSeen = {}
    local allItems = {}
    local questProgress = {}  -- [itemID] = {have, needed} for active quest items
    local questLookup = {}  -- fill on the first quest item

    local function AddItem(itemID, itemName, dropRate, quality, stack)
        if not Src.PassesQuality(itemID, quality, minQ) or (dropRate >= 0 and dropRate < minDR) then return end

        -- Filter quest items based on player's quest state
        local qStatus, qHave, qNeeded = GetQuestItemStatusFast(itemID, questLookup)
        if qStatus == "done" or qStatus == "available" then return end  -- won't drop: quest not in log (completed or not yet accepted)
        if qStatus == "needed" then
            questProgress[itemID] = {qHave, qNeeded}
        end

        if itemSeen[itemID] and itemSeen[itemID] >= dropRate then return end
        if not itemSeen[itemID] then
            allItems[#allItems + 1] = {itemID, itemName, dropRate, quality, nil, nil, stack}
            itemSeen[itemID] = dropRate
        else
            -- Update existing entry with higher rate
            for _, e in ipairs(allItems) do
                if e[1] == itemID then
                    e[3] = dropRate
                    break
                end
            end
            itemSeen[itemID] = dropRate
        end
    end

    -- Add drops, using mode-specific rates when in an instance
    -- Skip world/zone drops unless showWorldDrops is enabled
    local modes = GetCurrentLootModes()
    for _, entry in ipairs(lootData) do
        if IsWorldDrop(entry) and not s.showWorldDrops then
            -- skip world drops when setting is off
        else
            local rate, visible = GetItemModeRate(entry, modes)
            if visible then
                AddItem(entry[1], entry[2], rate, entry[4], entry[7])
            end
        end
    end

    -- Sort by drop rate descending
    table.sort(allItems, function(a, b) return a[3] > b[3] end)

    -- Pickpocketing / skinning items below the drops (no quality filter: leather and
    -- pickpocket loot are mostly common/poor items)
    for _, kind in ipairs(EXTRA_LOOT) do
        local list = GetExtraLoot(kind, npcID)
        if list then
            local section = {}
            for _, e in ipairs(list) do
                if e[3] < 0 or e[3] >= minDR then
                    section[#section + 1] = {e[1], e[2], e[3], e[4], nil, nil, e[7], tag = kind.tag,
                        currencyID = kind.currency and e[1] or nil}
                end
            end
            table.sort(section, function(a, b) return a[3] > b[3] end)
            for _, e in ipairs(section) do allItems[#allItems + 1] = e end
        end
    end

    local totalFiltered = #allItems
    local filtered = allItems

    if #filtered == 0 then
        return false, #lootData > 0   -- second: the NPC has loot, but all of it is filtered out
    end

    -- Set subtitle
    subtitleText:SetText(mobName or "Unknown")

    -- Set filter info
    local qName = QUALITY_NAMES[minQ] or "?"
    local info = qName .. "+"
    if s.alwaysShowQuestItems and minQ > 0 then info = info .. " & quest" end
    if minDR > 0 then
        info = info .. string.format(", >%.1f%%", minDR)
    end
    if totalFiltered > #filtered then
        info = info .. string.format(" (showing %d/%d)", #filtered, totalFiltered)
    else
        info = info .. string.format(" (%d items)", #filtered)
    end
    if s.showMoney and LootCodexDB_Names and LootCodexDB_Names[npcID] then
        local avgMoney = LootCodexDB_Names[npcID][3]
        if avgMoney and avgMoney > 0 then
            info = info .. " \226\128\148 Avg: " .. FormatPrice(avgMoney)
        end
    end
    filterText:SetText(info)

    Src.DrawLootRows(filtered, questProgress)
    return true
end

-- ============================================================
-- Show / Hide / Toggle
-- ============================================================

local function ShowLootTable()
    local npcID = GetTargetNpcID()
    if not npcID then
        print(PREFIX .. "No creature targeted.")
        return
    end

    local mobName = UnitName("target")
    if IsSecret(mobName) or not mobName then mobName = Src.NpcName(npcID) end

    if not LootCodexDB then
        print(PREFIX .. "Loot database not loaded.")
        return
    end

    local shown, hasFiltered = PopulateLoot(npcID, mobName)
    if not shown then
        if hasFiltered then
            local q = QUALITY_NAMES[LootCodexSettings.minQuality] or "?"
            print(PREFIX .. mobName .. " drops only items below your filter (" .. q .. "+ quality, "
                .. LootCodexSettings.minDropRate .. "% min drop rate). Change it with /lc quality 0 or in /lc options.")
        else
            print(PREFIX .. "No loot data for " .. mobName .. " (NPC ID: " .. npcID .. ").")
        end
        return
    end

    -- Show difficulty in title when inside an instance
    local _, _, difficultyID, difficultyName = GetInstanceInfo()
    if difficultyID and difficultyID > 0 and difficultyName and difficultyName ~= "" then
        titleText:SetText("Loot Table |cff888888(" .. difficultyName .. ")|r")
    else
        titleText:SetText("Loot Table")
    end
    frame:Show()
end

local function HideLootTable()
    frame:Hide()
end

-- Loot table of any NPC by ID (farm finder rows)
function Src.ShowLootFor(npcID)
    local name = Src.NpcName(npcID)
    local shown, hasFiltered = PopulateLoot(npcID, name)
    if not shown then
        if hasFiltered then
            print(PREFIX .. name .. " drops only items below your quality / drop rate filter (/lc options).")
        else
            print(PREFIX .. "No loot data for " .. name .. ".")
        end
        return
    end
    titleText:SetText("Loot Table")
    frame:Show()
end

function LootCodex_Toggle()
    if frame:IsShown() then
        HideLootTable()
    else
        ShowLootTable()
    end
end

local optionsPanel -- forward declaration, defined after initialization section
local optionsCategory -- forward declaration for Settings API category
local MinimapButton_ApplyVisibility -- forward declaration, defined in minimap button section

-- ============================================================
-- Slash Commands
-- ============================================================

local function PrintSettings()
    local s = LootCodexSettings
    print(PREFIX .. "Current settings:")
    print("  |cffffd100minquality|r = " .. s.minQuality .. " (" .. (QUALITY_NAMES[s.minQuality] or "?") .. ")")
    print("  |cffffd100alwaysshowquestitems|r = " .. (s.alwaysShowQuestItems and "on" or "off"))
    print("  |cffffd100mindroprate|r = " .. s.minDropRate .. "%")
    print("  |cffffd100tooltip|r = " .. (s.showTooltip and "on" or "off"))
    print("  |cffffd100tooltipdrops|r = " .. (s.showTooltipDrops and "on" or "off"))
    print("  |cffffd100tooltipdropsquestonly|r = " .. (s.tooltipDropsQuestOnly and "on" or "off"))
    print("  |cffffd100tooltippinquestitems|r = " .. (s.tooltipPinQuestItems and "on" or "off"))
    print("  |cffffd100tooltipvalue|r = " .. (s.showTooltipValue and "on" or "off"))
    print("  |cffffd100tooltipvalueitems|r = " .. s.tooltipValueItems)
    print("  |cffffd100pickpocket|r = " .. (s.showPickpocket and "on" or "off") .. " (rogues only)")
    print("  |cffffd100skinning|r = " .. (s.showSkinning and "on" or "off") .. " (skinners only)")
    print("  |cffffd100minimap|r = " .. (s.showMinimapButton and "on" or "off"))
    local fmts = {}
    if s.rateShowPercent then fmts[#fmts + 1] = "percent" end
    if s.rateShowOneIn then fmts[#fmts + 1] = "onein" end
    if s.rateShowKills then fmts[#fmts + 1] = "kills" end
    print("  |cffffd100rate|r = " .. (#fmts > 0 and table.concat(fmts, ", ") or "percent"))
    print("  |cffffd100confidence|r = " .. string.format("%g", s.rateKillsConfidence) .. "%")
end

local function PrintHelp()
    print(PREFIX .. "Commands:")
    print("  |cffffd100/lc|r - Toggle loot table for target")
    print("  |cffffd100/lc more|r - Reopen the last truncated drop list, or tap Alt while hovering")
    print("  |cffffd100/lc browse|r - Open item browser (reverse lookup)")
    print("  |cffffd100/lc farm|r - Farm finder: NPCs with the most valuable loot")
    print("  |cffffd100/lc farmicon|r - Toggle the Farm Finder minimap button")
    print("  |cffffd100/lc tooltip|r - Toggle loot info in item tooltips")
    print("  |cffffd100/lc pickpocket|r - Toggle pickpocketing loot (rogues only)")
    print("  |cffffd100/lc skinning|r - Toggle skinning loot (skinners only)")
    print("  |cffffd100/lc way [name]|r - Waypoint to the nearest spawn of the target / an NPC (TomTom or map pin)")
    print("  |cffffd100/lc minimap|r - Toggle the minimap button")
    print("  |cffffd100/lc settings|r - Show current filter settings")
    print("  |cffffd100/lc quality <0-5>|r - Min quality (0=Poor .. 5=Legendary)")
    print("  |cffffd100/lc droprate <number>|r - Min drop rate %")
    print("  |cffffd100/lc rate <percent||onein||kills>|r - Toggle a drop chance format (12% / 1/8 / 37x)")
    print("  |cffffd100/lc confidence <50-99.9>|r - Chance used for the kills format")
    print("  |cffffd100/lc options|r - Open settings panel")
    print("  |cffffd100/lc reset|r - Reset to default settings")
end

SLASH_LOOTCODEX1 = "/lc"
SlashCmdList["LOOTCODEX"] = function(msg)
    local cmd, arg = strsplit(" ", strtrim(msg), 2)
    cmd = strlower(cmd or "")

    if cmd == "" then
        LootCodex_Toggle()
    elseif cmd == "more" then
        Src.OpenMoreDrops()
    elseif cmd == "browse" or cmd == "search" or cmd == "items" then
        LootCodex_OpenBrowser()
    elseif cmd == "farmicon" then
        if LootCodex_ToggleFarmMinimapButton then
            local shown = LootCodex_ToggleFarmMinimapButton()
            print(PREFIX .. "Farm Finder minimap button " .. (shown and "shown" or "hidden") .. ".")
        end
    elseif cmd == "farm" or cmd == "profit" or cmd == "gold" then
        if LootCodex_ToggleFarm then
            LootCodex_ToggleFarm()
        else
            local ns = Src.ns or {}
            if ns.farmError then
                print(PREFIX .. "The farm finder failed to load: " .. ns.farmError)
            else
                print(PREFIX .. "The farm finder is not loaded (LootCodex_Farm.lua missing from the .toc"
                    .. " or the game was not restarted after it was added).")
            end
        end
    elseif cmd == "options" or cmd == "opt" then
        Settings.OpenToCategory(optionsCategory:GetID())
    elseif cmd == "settings" or cmd == "config" then
        PrintSettings()
    elseif cmd == "help" then
        PrintHelp()
    elseif cmd == "quality" or cmd == "minquality" then
        local val = tonumber(arg)
        if val and val >= 0 and val <= 5 and val % 1 == 0 then
            LootCodexSettings.minQuality = val
            print(PREFIX .. "Min quality set to " .. val .. " (" .. (QUALITY_NAMES[val] or "?") .. ")")
        else
            print(PREFIX .. "Usage: /lc quality <0-5>  (0=Poor, 1=Common, 2=Uncommon, 3=Rare, 4=Epic, 5=Legendary)")
        end
    elseif cmd == "droprate" or cmd == "mindroprate" then
        local val = tonumber(arg)
        if val and val >= 0 and val <= 100 then
            LootCodexSettings.minDropRate = val
            print(PREFIX .. "Min drop rate set to " .. val .. "%")
        else
            print(PREFIX .. "Usage: /lc droprate <number>  (e.g. 1 for 1%)")
        end
    elseif cmd == "rate" or cmd == "chance" then
        local keys = {percent = "rateShowPercent", ["%"] = "rateShowPercent",
            onein = "rateShowOneIn", ["1/n"] = "rateShowOneIn",
            kills = "rateShowKills", kill = "rateShowKills"}
        local key = keys[strlower(arg or "")]
        if key then
            LootCodexSettings[key] = not LootCodexSettings[key]
            print(PREFIX .. "Drop chance example: 2% -> " .. FormatRate(2)
                .. ", 0.5% -> " .. FormatRate(0.5))
        else
            print(PREFIX .. "Usage: /lc rate <percent||onein||kills>  (toggles a format; several can be on)")
        end
    elseif cmd == "confidence" or cmd == "conf" then
        local val = tonumber(arg)
        if val and val >= 50 and val <= 99.9 then
            LootCodexSettings.rateKillsConfidence = val
            print(PREFIX .. "Kills format now shows kills for a " .. string.format("%g", val)
                .. "% chance (2% drop -> " .. KillsForChance(2, val) .. " kills).")
        else
            print(PREFIX .. "Usage: /lc confidence <50-99.9>  (e.g. 99 = kills for a 99% chance to get the item)")
        end
    elseif cmd == "tooltip" then
        LootCodexSettings.showTooltip = not LootCodexSettings.showTooltip
        print(PREFIX .. "Tooltip loot info " .. (LootCodexSettings.showTooltip and "enabled" or "disabled") .. ".")
    elseif cmd == "pickpocket" or cmd == "pickpocketing" then
        LootCodexSettings.showPickpocket = not LootCodexSettings.showPickpocket
        print(PREFIX .. "Pickpocketing loot " .. (LootCodexSettings.showPickpocket and "shown (rogues only)" or "hidden") .. ".")
    elseif cmd == "way" or cmd == "waypoint" then
        -- /lc way = target, /lc way <name> = NPC by name
        local npcID
        if arg and arg ~= "" then
            npcID = tonumber(arg) or Src.FindNpcByName(arg)
        else
            npcID = GetTargetNpcID()
        end
        if not npcID then
            print(PREFIX .. (arg and arg ~= "" and ("No NPC with a known location matches \"" .. arg .. "\".")
                or "Target an NPC or use /lc way <name>."))
        else
            Src.SetWaypoint(npcID)
        end
    elseif cmd == "skinning" then
        LootCodexSettings.showSkinning = not LootCodexSettings.showSkinning
        print(PREFIX .. "Skinning loot " .. (LootCodexSettings.showSkinning and "shown (skinners only)" or "hidden") .. ".")
    elseif cmd == "minimap" then
        LootCodexSettings.showMinimapButton = not LootCodexSettings.showMinimapButton
        MinimapButton_ApplyVisibility()
        print(PREFIX .. "Minimap button " .. (LootCodexSettings.showMinimapButton and "shown" or "hidden") .. ".")
    elseif cmd == "debug" then
        -- Debug: test tooltip logic on mouseover unit
        print(PREFIX .. "showTooltip = " .. tostring(LootCodexSettings.showTooltip))
        print(PREFIX .. "LootCodexDB loaded = " .. tostring(LootCodexDB ~= nil))
        local unit = "mouseover"
        if not UnitExists(unit) then unit = "target" end
        if not UnitExists(unit) then
            print(PREFIX .. "No mouseover or target unit.")
        else
            local name = UnitName(unit)
            local guid = UnitGUID(unit)
            if IsSecret(name) or IsSecret(guid) then
                print(PREFIX .. "Unit details restricted by client.")
                return
            end
            print(PREFIX .. "Unit: " .. tostring(name) .. " guid: " .. tostring(guid))
            if guid then
                local unitType, _, _, _, _, npcID = strsplit("-", guid)
                print(PREFIX .. "Type: " .. tostring(unitType) .. " npcID: " .. tostring(npcID))
                npcID = tonumber(npcID)
                if npcID then
                    local lootData = LootCodexDB[npcID]
                    print(PREFIX .. "Loot entries: " .. (lootData and #lootData or "nil"))
                end
            end
        end
    elseif cmd == "reset" then
        for k, v in pairs(DEFAULTS) do
            LootCodexSettings[k] = CopyDefault(v)
        end
        MinimapButton_ApplyVisibility()
        print(PREFIX .. "Settings reset to defaults.")
        PrintSettings()
    else
        PrintHelp()
    end
end

-- ============================================================
-- Initialization
-- ============================================================

-- ============================================================
-- Minimap Button
-- ============================================================

local minimapBtn = CreateFrame("Button", "LootCodexMinimapButton", Minimap)
minimapBtn:SetSize(32, 32)
minimapBtn:SetFrameStrata("MEDIUM")
minimapBtn:SetFrameLevel(8)
minimapBtn:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
minimapBtn:SetMovable(true)

local overlay = minimapBtn:CreateTexture(nil, "OVERLAY")
overlay:SetSize(56, 56)
overlay:SetPoint("TOPLEFT")
overlay:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

local icon = minimapBtn:CreateTexture(nil, "BACKGROUND")
icon:SetSize(20, 20)
icon:SetPoint("CENTER", 0, 1)
icon:SetTexture("Interface\\Icons\\INV_Misc_Bag_10_Blue")

minimapBtn:Hide() -- shown on load if enabled in settings

function MinimapButton_ApplyVisibility()
    if LootCodexSettings and LootCodexSettings.showMinimapButton then
        minimapBtn:Show()
    else
        minimapBtn:Hide()
    end
end

-- Offset of a minimap button from the minimap center: just outside the edge, from the
-- minimap's real size (it is larger than 140 px on some clients / with minimap addons)
function LootCodex_MinimapOffset(angle)
    local rad = math.rad(angle)
    local x, y = math.cos(rad), math.sin(rad)
    local w = (Minimap:GetWidth() or 140) / 2 + 10
    local h = (Minimap:GetHeight() or 140) / 2 + 10
    local shape = GetMinimapShape and GetMinimapShape() or "ROUND"
    if shape == "SQUARE" then
        -- square minimap: push the button out to the edge of the square
        local m = math.max(math.abs(x), math.abs(y))
        x, y = x / m, y / m
    end
    return x * w, y * h
end

local LootCodexMinimapPos
local function MinimapButton_UpdatePosition(angle)
    minimapBtn:ClearAllPoints()
    minimapBtn:SetPoint("CENTER", Minimap, "CENTER", LootCodex_MinimapOffset(angle))
end
Minimap:HookScript("OnSizeChanged", function()
    if LootCodexMinimapPos then MinimapButton_UpdatePosition(LootCodexMinimapPos) end
end)

-- Drag to reposition around minimap
minimapBtn:RegisterForDrag("LeftButton")
do
    local function drag(self)
        local mx, my = Minimap:GetCenter()
        if not mx or not my then return end
        local cx, cy = GetCursorPosition()
        local scale = UIParent:GetEffectiveScale()
        cx, cy = cx / scale, cy / scale
        local angle = math.deg(math.atan2(cy - my, cx - mx))
        LootCodexMinimapPos = angle
        LootCodexSettings.minimapAngle = angle
        MinimapButton_UpdatePosition(angle)
    end
    local function stop(self) self:SetScript("OnUpdate", nil) end
    minimapBtn:SetScript("OnDragStart", function(self) self:SetScript("OnUpdate", drag) end)
    minimapBtn:SetScript("OnDragStop", stop)
    minimapBtn:SetScript("OnHide", stop)
end

-- Click: left opens browser, right opens loot table for target, middle opens settings
minimapBtn:SetScript("OnClick", function(self, button)
    if button == "MiddleButton" then
        Settings.OpenToCategory(optionsCategory:GetID())
    elseif button == "RightButton" then
        LootCodex_Toggle()
    elseif IsShiftKeyDown() and LootCodex_ToggleFarm then
        LootCodex_ToggleFarm()
    else
        LootCodex_OpenBrowser()
    end
end)
minimapBtn:RegisterForClicks("LeftButtonUp", "RightButtonUp", "MiddleButtonUp")

-- Tooltip
minimapBtn:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("Loot Codex")
    GameTooltip:AddLine("|cffffffffLeft-click:|r Item Browser", 0.8, 0.8, 0.8)
    GameTooltip:AddLine("|cffffffffRight-click:|r Target Loot Table", 0.8, 0.8, 0.8)
    if LootCodex_ToggleFarm then
        GameTooltip:AddLine("|cffffffffShift-click:|r Farm Finder", 0.8, 0.8, 0.8)
    end
    GameTooltip:AddLine("|cffffffffMiddle-click:|r Settings", 0.8, 0.8, 0.8)
    GameTooltip:Show()
end)
minimapBtn:SetScript("OnLeave", function()
    GameTooltip:Hide()
end)

-- ============================================================
-- Initialization
-- ============================================================

local OnTooltipSetItem  -- forward declaration (defined after options panel)

local browserRows, browserState, selectedItemID, bItemIcon, browser
local initFrame = CreateFrame("Frame")
initFrame:RegisterEvent("ADDON_LOADED")
initFrame:RegisterEvent("GET_ITEM_INFO_RECEIVED")
initFrame:SetScript("OnEvent", function(self, event, arg1, success)
    if event == "ADDON_LOADED" then
        if arg1 == "LootCodex" then
            InitSettings()
            optionsCategory = Settings.RegisterCanvasLayoutCategory(optionsPanel, "Loot Codex")
            Settings.RegisterAddOnCategory(optionsCategory)
            LootCodexMinimapPos = tonumber(LootCodexSettings.minimapAngle) or 220
            MinimapButton_UpdatePosition(LootCodexMinimapPos)
            MinimapButton_ApplyVisibility()
            -- Newer clients (e.g. WoW Forever) removed the OnTooltipSetItem script;
            -- use TooltipDataProcessor there, the old script hook everywhere else.
            if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall
                and Enum and Enum.TooltipDataType and Enum.TooltipDataType.Item then
                TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
                    if tooltip == GameTooltip or tooltip == ItemRefTooltip then
                        OnTooltipSetItem(tooltip, data)
                    end
                end)
            else
                for _, tip in ipairs({GameTooltip, ItemRefTooltip}) do
                    if tip.HasScript and tip:HasScript("OnTooltipSetItem") then
                        tip:HookScript("OnTooltipSetItem", OnTooltipSetItem)
                    end
                end
            end
            print("|cff33ff99LootCodex|r loaded. Use |cffffd100/lc|r or |cffffd100/lc browse|r. |cffffd100/lc help|r for commands.")
            self:UnregisterEvent("ADDON_LOADED")
        end
    elseif event == "GET_ITEM_INFO_RECEIVED" then
        local itemID = arg1
        if success == false or IsSecret(itemID) or not itemID then return end
        if Src.awaiting[itemID] then
            Src.awaiting[itemID], Src.lastFilter = nil, nil
        end
        if not frame:IsShown() and not browser:IsShown() then return end
        local texture
        if frame:IsShown() then
            for _, row in ipairs(rows) do
                if row:IsShown() and row.itemID == itemID then
                    texture = select(10, GetItemInfo(itemID))
                    if texture then row.icon:SetTexture(texture) end
                    break
                end
            end
        end
        if not browser:IsShown() then return end
        if browserState == "items" then
            for _, row in ipairs(browserRows) do
                if row:IsShown() and row.itemID == itemID and row.isItemRow then
                    texture = texture or select(10, GetItemInfo(itemID))
                    if texture then row.icon:SetTexture(texture) end
                    break
                end
            end
        elseif selectedItemID == itemID and bItemIcon:IsShown() then
            texture = texture or select(10, GetItemInfo(itemID))
            if texture then bItemIcon:SetTexture(texture) end
        end
    end
end)

-- ============================================================
-- Interface Options Panel
-- ============================================================

optionsPanel = CreateFrame("Frame", "LootCodexOptionsPanel")
optionsPanel:Hide()

local optTitle = optionsPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
optTitle:SetPoint("TOPLEFT", 16, -16)
optTitle:SetText("Loot Codex")

local optDesc = optionsPanel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
optDesc:SetPoint("TOPLEFT", optTitle, "BOTTOMLEFT", 0, -8)
optDesc:SetText("Configure loot table display and filtering settings.")

-- Checkbox: Show minimap button
local minimapCheck = CreateFrame("CheckButton", "LootCodexOptMinimap", optionsPanel, "UICheckButtonTemplate")
minimapCheck:SetSize(24, 24)
minimapCheck:SetPoint("TOPLEFT", optDesc, "BOTTOMLEFT", 0, -12)

local minimapCheckText = minimapCheck:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
minimapCheckText:SetPoint("LEFT", minimapCheck, "RIGHT", 4, 0)
minimapCheckText:SetText("Show minimap button")

minimapCheck:SetScript("OnClick", function(self)
    LootCodexSettings.showMinimapButton = self:GetChecked() and true or false
    MinimapButton_ApplyVisibility()
end)

-- Checkbox: Farm Finder minimap button (setting lives in LootCodex_Farm.lua)
Src.farmIconCheck = CreateFrame("CheckButton", "LootCodexOptFarmMinimap", optionsPanel, "UICheckButtonTemplate")
Src.farmIconCheck:SetSize(24, 24)
Src.farmIconCheck:SetPoint("TOPLEFT", minimapCheck, "BOTTOMLEFT", 0, -4)
do
    local text = Src.farmIconCheck:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    text:SetPoint("LEFT", Src.farmIconCheck, "RIGHT", 4, 0)
    text:SetText("Show Farm Finder minimap button")
end
Src.farmIconCheck:SetScript("OnClick", function(self)
    if LootCodex_SetFarmMinimapButton then
        LootCodex_SetFarmMinimapButton(self:GetChecked() and true or false)
    end
end)

-- Checkbox: Show loot sources in item tooltips
local tooltipCheck = CreateFrame("CheckButton", "LootCodexOptTooltip", optionsPanel, "UICheckButtonTemplate")
tooltipCheck:SetSize(24, 24)
tooltipCheck:SetPoint("TOPLEFT", Src.farmIconCheck, "BOTTOMLEFT", 0, -4)

local tooltipCheckText = tooltipCheck:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
tooltipCheckText:SetPoint("LEFT", tooltipCheck, "RIGHT", 4, 0)
tooltipCheckText:SetText("Show loot sources in item tooltips")

tooltipCheck:SetScript("OnClick", function(self)
    LootCodexSettings.showTooltip = self:GetChecked() and true or false
end)

-- Checkbox: Show world drops
local worldDropCheck = CreateFrame("CheckButton", "LootCodexOptWorldDrops", optionsPanel, "UICheckButtonTemplate")
worldDropCheck:SetSize(24, 24)
worldDropCheck:SetPoint("TOPLEFT", tooltipCheck, "BOTTOMLEFT", 0, -4)

local worldDropCheckText = worldDropCheck:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
worldDropCheckText:SetPoint("LEFT", worldDropCheck, "RIGHT", 4, 0)
worldDropCheckText:SetText("Show world drops in loot tables")

worldDropCheck:SetScript("OnClick", function(self)
    LootCodexSettings.showWorldDrops = self:GetChecked() and true or false
end)

-- Checkboxes: pickpocketing / skinning loot
local function CreateExtraLootCheck(name, anchor, text, setting)
    local cb = CreateFrame("CheckButton", name, optionsPanel, "UICheckButtonTemplate")
    cb:SetSize(24, 24)
    cb:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -4)
    local label = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    label:SetPoint("LEFT", cb, "RIGHT", 4, 0)
    label:SetText(text)
    cb:SetScript("OnClick", function(self)
        LootCodexSettings[setting] = self:GetChecked() and true or false
    end)
    return cb
end
local pickpocketCheck = CreateExtraLootCheck("LootCodexOptPickpocket", worldDropCheck,
    "Show pickpocketing loot (rogues only)", "showPickpocket")
local skinningCheck = CreateExtraLootCheck("LootCodexOptSkinning", pickpocketCheck,
    "Show skinning loot (skinners only)", "showSkinning")
local createdByCheck = CreateExtraLootCheck("LootCodexOptCreatedBy", skinningCheck,
    "Show crafting professions in item tooltips", "showCreatedBy")
local vendorsCheck = CreateExtraLootCheck("LootCodexOptVendors", createdByCheck,
    "Show vendors in item tooltips", "showVendors")
local questRewardsCheck = CreateExtraLootCheck("LootCodexOptQuestRewards", vendorsCheck,
    "Show quest rewards in item tooltips", "showQuestRewards")
local currencyCheck = CreateExtraLootCheck("LootCodexOptCurrency", questRewardsCheck,
    "Show currency drops", "showCurrency")

-- Checkbox: Show top drops by drop rate in NPC tooltip
local tooltipDropsCheck = CreateFrame("CheckButton", "LootCodexOptTooltipDrops", optionsPanel, "UICheckButtonTemplate")
tooltipDropsCheck:SetSize(24, 24)
tooltipDropsCheck:SetPoint("TOPLEFT", currencyCheck, "BOTTOMLEFT", 0, -4)

local tooltipDropsCheckText = tooltipDropsCheck:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
tooltipDropsCheckText:SetPoint("LEFT", tooltipDropsCheck, "RIGHT", 4, 0)
tooltipDropsCheckText:SetText("Show top drops in NPC tooltip")

tooltipDropsCheck:SetScript("OnClick", function(self)
    LootCodexSettings.showTooltipDrops = self:GetChecked() and true or false
end)

-- Checkbox: Only show drops when quest active
local tooltipDropsQuestCheck = CreateFrame("CheckButton", "LootCodexOptDropsQuest", optionsPanel, "UICheckButtonTemplate")
tooltipDropsQuestCheck:SetSize(24, 24)
tooltipDropsQuestCheck:SetPoint("TOPLEFT", tooltipDropsCheck, "BOTTOMLEFT", 20, -4)

local tooltipDropsQuestCheckText = tooltipDropsQuestCheck:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
tooltipDropsQuestCheckText:SetPoint("LEFT", tooltipDropsQuestCheck, "RIGHT", 4, 0)
tooltipDropsQuestCheckText:SetText("Hide unavailable quest items")

tooltipDropsQuestCheck:SetScript("OnClick", function(self)
    LootCodexSettings.tooltipDropsQuestOnly = self:GetChecked() and true or false
end)

-- Checkbox: Always list items needed for active quests in the NPC tooltip
Src.pinQuestCheck = CreateFrame("CheckButton", "LootCodexOptPinQuest", optionsPanel, "UICheckButtonTemplate")
Src.pinQuestCheck:SetSize(24, 24)
Src.pinQuestCheck:SetPoint("TOPLEFT", tooltipDropsQuestCheck, "BOTTOMLEFT", 0, -4)
do
    local label = Src.pinQuestCheck:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    label:SetPoint("LEFT", Src.pinQuestCheck, "RIGHT", 4, 0)
    label:SetText("Always list quest items you need")
end
Src.pinQuestCheck:SetScript("OnClick", function(self)
    LootCodexSettings.tooltipPinQuestItems = self:GetChecked() and true or false
end)

-- Checkbox: Show most valuable drop in NPC tooltip
local tooltipValueCheck = CreateFrame("CheckButton", "LootCodexOptTooltipValue", optionsPanel, "UICheckButtonTemplate")
tooltipValueCheck:SetSize(24, 24)
tooltipValueCheck:SetPoint("TOPLEFT", Src.pinQuestCheck, "BOTTOMLEFT", -20, -4)

local tooltipValueCheckText = tooltipValueCheck:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
tooltipValueCheckText:SetPoint("LEFT", tooltipValueCheck, "RIGHT", 4, 0)
tooltipValueCheckText:SetText("Show most valuable drop in NPC tooltip")

local tooltipValueAHNote = optionsPanel:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
tooltipValueAHNote:SetPoint("LEFT", tooltipValueCheckText, "RIGHT", 6, 0)
if IsAHAddonAvailable() then
    tooltipValueAHNote:SetText("|cff33cc33(" .. GetAHAddonName() .. " detected)|r")
else
    tooltipValueAHNote:SetText("|cffff8033(requires Auctionator or Auctioneer)|r")
end

tooltipValueCheck:SetScript("OnClick", function(self)
    LootCodexSettings.showTooltipValue = self:GetChecked() and true or false
end)

-- Checkbox: Show average money drop
local moneyCheck = CreateFrame("CheckButton", "LootCodexOptMoney", optionsPanel, "UICheckButtonTemplate")
moneyCheck:SetSize(24, 24)
moneyCheck:SetPoint("TOPLEFT", tooltipValueCheck, "BOTTOMLEFT", 0, -4)

local moneyCheckText = moneyCheck:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
moneyCheckText:SetPoint("LEFT", moneyCheck, "RIGHT", 4, 0)
moneyCheckText:SetText("Show average money drop")

moneyCheck:SetScript("OnClick", function(self)
    LootCodexSettings.showMoney = self:GetChecked() and true or false
end)

-- Checkbox: Show profit probability thresholds
local profitCheck = CreateFrame("CheckButton", "LootCodexOptProfit", optionsPanel, "UICheckButtonTemplate")
profitCheck:SetSize(24, 24)
profitCheck:SetPoint("TOPLEFT", moneyCheck, "BOTTOMLEFT", 0, -4)

local profitCheckText = profitCheck:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
profitCheckText:SetPoint("LEFT", profitCheck, "RIGHT", 4, 0)
profitCheckText:SetText("Show profit chance in NPC tooltip")

profitCheck:SetScript("OnClick", function(self)
    LootCodexSettings.showTooltipProfit = self:GetChecked() and true or false
end)

-- Threshold checkboxes (indented under profitCheck)
local THRESH_LABELS = {[99]="99%", [75]="75%", [66]="66%", [50]="50%", [33]="33%", [25]="25%", [1]="<=1%"}
local threshChecks = {}

local function IsThresholdEnabled(val)
    for _, v in ipairs(LootCodexSettings.profitThresholds) do
        if v == val then return true end
    end
    return false
end

local function RebuildThresholds()
    local t = {}
    for _, val in ipairs(ALL_PROFIT_THRESHOLDS) do
        if threshChecks[val]:GetChecked() then
            t[#t + 1] = val
        end
    end
    LootCodexSettings.profitThresholds = t
end

local prevAnchor = profitCheck
for i, val in ipairs(ALL_PROFIT_THRESHOLDS) do
    local cb = CreateFrame("CheckButton", "LootCodexOptThresh"..val, optionsPanel, "UICheckButtonTemplate")
    cb:SetSize(24, 24)
    if i == 1 then
        cb:SetPoint("TOPLEFT", profitCheck, "BOTTOMLEFT", 20, -2)
    else
        cb:SetPoint("LEFT", prevAnchor, "RIGHT", 40, 0)
    end
    local label = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetPoint("LEFT", cb, "RIGHT", 2, 0)
    label:SetText(THRESH_LABELS[val])
    cb:SetScript("OnClick", RebuildThresholds)
    threshChecks[val] = cb
    prevAnchor = cb
end

-- Dropdown: Minimum Quality
local optQualityLabel = optionsPanel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
-- Right column (dropdown, sliders, reset) next to the checkboxes, so the panel needs no scrolling
optQualityLabel:SetPoint("TOPLEFT", minimapCheck, "TOPLEFT", 390, 0)
optQualityLabel:SetText("Minimum Quality")

local optQualityDropdown = CreateFrame("Frame", "LootCodexOptQuality", optionsPanel, "UIDropDownMenuTemplate")
optQualityDropdown:SetPoint("TOPLEFT", optQualityLabel, "BOTTOMLEFT", -16, -2)
UIDropDownMenu_SetWidth(optQualityDropdown, 150)

local function OptQualityDropdown_Initialize(self, level)
    for q = 0, 5 do
        local info = UIDropDownMenu_CreateInfo()
        local r, g, b = GetQualityColor(q)
        info.text = QUALITY_NAMES[q]
        info.value = q
        info.colorCode = string.format("|cff%02x%02x%02x", r * 255, g * 255, b * 255)
        info.checked = (LootCodexSettings and LootCodexSettings.minQuality == q)
        info.func = function(btn)
            LootCodexSettings.minQuality = btn.value
            UIDropDownMenu_SetText(optQualityDropdown, QUALITY_NAMES[btn.value])
        end
        UIDropDownMenu_AddButton(info, level)
    end
end

UIDropDownMenu_Initialize(optQualityDropdown, OptQualityDropdown_Initialize)

-- Checkbox: Always show quest items (independent of Minimum Quality)
Src.questItemsCheck = CreateFrame("CheckButton", "LootCodexOptQuestItems", optionsPanel, "UICheckButtonTemplate")
Src.questItemsCheck:SetSize(24, 24)
Src.questItemsCheck:SetPoint("TOPLEFT", optQualityDropdown, "BOTTOMLEFT", 16, -2)
do
    local label = Src.questItemsCheck:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    label:SetPoint("LEFT", Src.questItemsCheck, "RIGHT", 4, 0)
    label:SetText("Always show quest items")
end
Src.questItemsCheck:SetScript("OnClick", function(self)
    LootCodexSettings.alwaysShowQuestItems = self:GetChecked() and true or false
end)

-- Helper: create a slider with proper backdrop (OptionsSliderTemplate doesn't render in Classic Anniversary)
local sliderBackdrop = {
    bgFile = "Interface\\Buttons\\UI-SliderBar-Background",
    edgeFile = "Interface\\Buttons\\UI-SliderBar-Border",
    tile = true, tileSize = 8, edgeSize = 8,
    insets = { left = 3, right = 3, top = 6, bottom = 6 }
}

local function CreateLCSlider(parent, labelText, lowLabel, highLabel, minVal, maxVal, step)
    local frame = CreateFrame("Frame", nil, parent)
    frame:SetSize(200, 44)

    local label = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    label:SetPoint("TOPLEFT")
    label:SetPoint("TOPRIGHT")
    label:SetJustifyH("CENTER")
    label:SetHeight(15)
    label:SetText(labelText)

    local slider = CreateFrame("Slider", nil, frame, "BackdropTemplate")
    slider:SetOrientation("HORIZONTAL")
    slider:SetHeight(15)
    slider:SetPoint("TOP", label, "BOTTOM", 0, -1)
    slider:SetPoint("LEFT", 3, 0)
    slider:SetPoint("RIGHT", -3, 0)
    slider:SetHitRectInsets(0, 0, -10, 0)
    slider:SetBackdrop(sliderBackdrop)
    slider:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
    slider:SetMinMaxValues(minVal, maxVal)
    slider:SetValueStep(step)
    slider:SetObeyStepOnDrag(true)

    local lowtext = slider:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    lowtext:SetPoint("TOPLEFT", slider, "BOTTOMLEFT", 2, 3)
    lowtext:SetText(lowLabel)

    local hightext = slider:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    hightext:SetPoint("TOPRIGHT", slider, "BOTTOMRIGHT", -2, 3)
    hightext:SetText(highLabel)

    local valuetext = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    valuetext:SetPoint("TOP", slider, "BOTTOM", 0, -2)

    frame.slider = slider
    frame.label = label
    frame.lowtext = lowtext
    frame.hightext = hightext
    frame.valuetext = valuetext

    -- Proxy SetValue/GetValue/Enable/Disable to the inner slider
    function frame:SetValue(val) self.slider:SetValue(val) end
    function frame:GetValue() return self.slider:GetValue() end
    function frame:Enable()
        self.slider:EnableMouse(true)
        self.label:SetTextColor(1, 0.82, 0)
    end
    function frame:Disable()
        self.slider:EnableMouse(false)
        self.label:SetTextColor(0.5, 0.5, 0.5)
    end

    return frame
end

-- Slider: Minimum Drop Rate
local optDropRateFrame = CreateLCSlider(optionsPanel, "Minimum Drop Rate", "0%", "100%", 0, 100, 1)
optDropRateFrame:SetPoint("TOPLEFT", Src.questItemsCheck, "BOTTOMLEFT", 0, -10)
local optDropRateSlider = optDropRateFrame.slider
local optDropRateValue = optDropRateFrame.valuetext

optDropRateSlider:SetScript("OnValueChanged", function(self, value)
    value = math.floor(value + 0.5)
    optDropRateValue:SetText(value .. "%")
    if LootCodexSettings and not self.lcRefreshing then
        LootCodexSettings.minDropRate = value
    end
end)

-- Slider: NPC Tooltip Value Items
local optValueItemsFrame = CreateLCSlider(optionsPanel, "NPC Tooltip Value Items", "1", "10", 1, 10, 1)
optValueItemsFrame:SetPoint("TOPLEFT", optDropRateFrame, "BOTTOMLEFT", 0, -10)
local optValueItemsSlider = optValueItemsFrame.slider
local optValueItemsValue = optValueItemsFrame.valuetext

optValueItemsSlider:SetScript("OnValueChanged", function(self, value)
    value = math.floor(value + 0.5)
    optValueItemsValue:SetText(tostring(value))
    if LootCodexSettings then
        LootCodexSettings.tooltipValueItems = value
    end
end)

-- Slider: Item Tooltip Sources
local optSourceItemsFrame = CreateLCSlider(optionsPanel, "Item Tooltip Sources", "1", "10", 1, 10, 1)
optSourceItemsFrame:SetPoint("TOPLEFT", optValueItemsFrame, "BOTTOMLEFT", 0, -10)
local optSourceItemsSlider = optSourceItemsFrame.slider
local optSourceItemsValue = optSourceItemsFrame.valuetext

optSourceItemsSlider:SetScript("OnValueChanged", function(self, value)
    value = math.floor(value + 0.5)
    optSourceItemsValue:SetText(tostring(value))
    if LootCodexSettings then
        LootCodexSettings.tooltipSourceItems = value
    end
end)

-- Drop chance display: any combination of percent / 1 in N / kills for a chosen chance
-- (in a do-block: the main chunk is close to Lua's 200 locals limit)
local optConfFrame
do
    local optRateLabel = optionsPanel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    optRateLabel:SetPoint("TOPLEFT", optSourceItemsFrame, "BOTTOMLEFT", 0, -16)
    optRateLabel:SetText("Drop chance display")

    local optRateExample = optionsPanel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    optRateExample:SetPoint("LEFT", optRateLabel, "RIGHT", 8, 0)
    optRateExample:SetTextColor(0.6, 0.6, 0.6)

    local function UpdateRateExample()
        optRateExample:SetText("2% drop: " .. FormatRate(2))
    end

    local function CreateRateCheck(name, anchor, text, setting, dx)
        local cb = CreateFrame("CheckButton", name, optionsPanel, "UICheckButtonTemplate")
        cb:SetSize(24, 24)
        cb:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", dx or 0, -4)
        local label = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        label:SetPoint("LEFT", cb, "RIGHT", 4, 0)
        label:SetText(text)
        cb:SetScript("OnClick", function(self)
            LootCodexSettings[setting] = self:GetChecked() and true or false
            UpdateRateExample()
        end)
        return cb
    end
    local ratePercentCheck = CreateRateCheck("LootCodexOptRatePercent", optRateLabel,
        "Percent (12%)", "rateShowPercent", -2)
    local rateOneInCheck = CreateRateCheck("LootCodexOptRateOneIn", ratePercentCheck,
        "One in N kills (1/8)", "rateShowOneIn")
    local rateKillsCheck = CreateRateCheck("LootCodexOptRateKills", rateOneInCheck,
        "Kills for the chance below (37x)", "rateShowKills")

    -- Slider: chance used by the kills format (set exact values like 99.9 with /lc confidence)
    optConfFrame = CreateLCSlider(optionsPanel, "Chance to get the item", "50%", "99%", 50, 99, 1)
    optConfFrame:SetPoint("TOPLEFT", rateKillsCheck, "BOTTOMLEFT", 2, -6)
    local optConfSlider = optConfFrame.slider
    local optConfValue = optConfFrame.valuetext
    local optConfRefreshing = false

    optConfSlider:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("Chance to get the item")
        GameTooltip:AddLine("The kills format shows how many kills it takes to get the item"
            .. " at least once with this chance.", 1, 1, 1, true)
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("50% = half of the players get it sooner (typical)", 0.8, 0.8, 0.8, true)
        GameTooltip:AddLine("90% = 9 of 10 players get it sooner (recommended)", 0.8, 0.8, 0.8, true)
        GameTooltip:AddLine("99% = almost nobody needs more (worst case)", 0.8, 0.8, 0.8, true)
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Higher values need many more kills: a 1% drop takes 230 kills at 90%,"
            .. " 459 at 99%.", 0.6, 0.6, 0.6, true)
        GameTooltip:AddLine("Exact values up to 99.9: /lc confidence <number>", 0.6, 0.6, 0.6, true)
        GameTooltip:Show()
    end)
    optConfSlider:SetScript("OnLeave", function() GameTooltip:Hide() end)

    optConfSlider:SetScript("OnValueChanged", function(self, value)
        if optConfRefreshing or not LootCodexSettings then return end
        value = math.floor(value + 0.5)
        LootCodexSettings.rateKillsConfidence = value
        optConfValue:SetText(string.format("%g%%", value))
        UpdateRateExample()
    end)

    function Src.RefreshRateControls()
        local s = LootCodexSettings
        ratePercentCheck:SetChecked(s.rateShowPercent)
        rateOneInCheck:SetChecked(s.rateShowOneIn)
        rateKillsCheck:SetChecked(s.rateShowKills)
        optConfRefreshing = true
        optConfSlider:SetValue(math.min(math.max(s.rateKillsConfidence, 50), 99))
        optConfRefreshing = false
        optConfValue:SetText(string.format("%g%%", s.rateKillsConfidence))
        UpdateRateExample()
    end
end

-- Button: Reset to Defaults
local optResetBtn = CreateFrame("Button", nil, optionsPanel, "UIPanelButtonTemplate")
optResetBtn:SetSize(140, 22)
optResetBtn:SetPoint("TOPLEFT", optConfFrame, "BOTTOMLEFT", 0, -20)
optResetBtn:SetText("Reset to Defaults")

-- Refresh all controls from current settings
local function RefreshOptionsPanel()
    local s = LootCodexSettings
    minimapCheck:SetChecked(s.showMinimapButton)
    if LootCodex_IsFarmMinimapButtonShown then
        Src.farmIconCheck:SetChecked(LootCodex_IsFarmMinimapButtonShown())
        Src.farmIconCheck:Enable()
    else
        Src.farmIconCheck:SetChecked(false)
        Src.farmIconCheck:Disable()
    end
    tooltipCheck:SetChecked(s.showTooltip)
    worldDropCheck:SetChecked(s.showWorldDrops)
    pickpocketCheck:SetChecked(s.showPickpocket)
    skinningCheck:SetChecked(s.showSkinning)
    createdByCheck:SetChecked(s.showCreatedBy)
    vendorsCheck:SetChecked(s.showVendors)
    questRewardsCheck:SetChecked(s.showQuestRewards)
    currencyCheck:SetChecked(s.showCurrency)
    tooltipDropsCheck:SetChecked(s.showTooltipDrops)
    tooltipDropsQuestCheck:SetChecked(s.tooltipDropsQuestOnly)
    Src.pinQuestCheck:SetChecked(s.tooltipPinQuestItems)
    tooltipValueCheck:SetChecked(s.showTooltipValue)
    moneyCheck:SetChecked(s.showMoney)
    profitCheck:SetChecked(s.showTooltipProfit)
    for _, val in ipairs(ALL_PROFIT_THRESHOLDS) do
        local enabled = false
        for _, v in ipairs(s.profitThresholds) do
            if v == val then enabled = true; break end
        end
        threshChecks[val]:SetChecked(enabled)
    end
    optValueItemsSlider:SetValue(s.tooltipValueItems)
    optSourceItemsSlider:SetValue(s.tooltipSourceItems)
    UIDropDownMenu_SetText(optQualityDropdown, QUALITY_NAMES[s.minQuality])
    Src.questItemsCheck:SetChecked(s.alwaysShowQuestItems)
    optDropRateSlider.lcRefreshing = true
    optDropRateSlider:SetValue(s.minDropRate)
    optDropRateSlider.lcRefreshing = nil
    optDropRateValue:SetText(s.minDropRate .. "%")
    Src.RefreshRateControls()

    -- Enable/disable AH-dependent controls
    local ahAvailable = IsAHAddonAvailable()
    if ahAvailable then
        tooltipValueCheck:Enable()
        tooltipValueCheckText:SetTextColor(1, 1, 1)
        tooltipValueAHNote:SetText("|cff33cc33(" .. GetAHAddonName() .. " detected)|r")
        optValueItemsFrame:Enable()
    else
        tooltipValueCheck:Disable()
        tooltipValueCheck:SetChecked(false)
        tooltipValueCheckText:SetTextColor(0.5, 0.5, 0.5)
        tooltipValueAHNote:SetText("|cffff8033(requires Auctionator or Auctioneer)|r")
        optValueItemsFrame:Disable()
    end
end

optResetBtn:SetScript("OnClick", function()
    for k, v in pairs(DEFAULTS) do
        LootCodexSettings[k] = CopyDefault(v)
    end
    MinimapButton_ApplyVisibility()
    if LootCodex_SetFarmMinimapButton then LootCodex_SetFarmMinimapButton(true) end
    RefreshOptionsPanel()
end)

optionsPanel:SetScript("OnShow", RefreshOptionsPanel)

-- ============================================================
-- Tooltip Hook: Show loot sources on item tooltips
-- ============================================================

OnTooltipSetItem = function(tooltip, data)
    if not LootCodexSettings or not LootCodexSettings.showTooltip then return end

    local itemID
    local link
    if tooltip.GetItem then link = select(2, tooltip:GetItem()) end
    if IsSecret(link) then return end
    if type(link) == "string" then
        itemID = tonumber(link:match("item:(%d+)"))
    elseif not IsSecret(data) and data and not IsSecret(data.id) and type(data.id) == "number" then
        itemID = data.id
    end
    if not itemID then return end

    local hasInfo = false

    -- Quest progress
    local qStatus, qHave, qNeeded = GetQuestItemStatus(itemID)
    if qStatus == "needed" then
        tooltip:AddLine(" ")
        tooltip:AddLine("Quest: " .. qHave .. "/" .. qNeeded, 1, 0.82, 0)
        hasInfo = true
    elseif qStatus == "done" then
        tooltip:AddLine(" ")
        tooltip:AddLine("Quest: Complete", 0.5, 0.5, 0.5)
        hasInfo = true
    end

    -- Dropped by (mob sources)
    if LootCodexDB_ItemIndex then
        local data = LootCodexDB_ItemIndex[itemID]
        if data then
            -- The shipped flat source index is already in descending rate order.
            local total = Src.IndexSourceCount(data[3])
            if total > 0 then
                local sorted = Src.IndexSources(data[3], LootCodexSettings.tooltipSourceItems)
                if not hasInfo then tooltip:AddLine(" ") end
                tooltip:AddLine("Dropped by:", 0.2, 1.0, 0.4)

                local show = math.min(total, LootCodexSettings.tooltipSourceItems)
                for i = 1, show do
                    local npcID, dropRate = sorted[i][1], sorted[i][2]
                    local npcInfo = LootCodexDB_Names and LootCodexDB_Names[npcID]
                    local npcName = npcInfo and npcInfo[1] or ("NPC " .. npcID)
                    local npcZone = npcInfo and npcInfo[2] or nil

                    local rateStr = FormatRate(dropRate)

                    local left
                    if npcZone and npcZone ~= "" then
                        left = "  " .. npcName .. " (" .. npcZone .. ")"
                    else
                        left = "  " .. npcName
                    end
                    tooltip:AddDoubleLine(left, rateStr, 0.8, 0.8, 0.8, 0.8, 0.8, 0.8)
                end

                if total > LootCodexSettings.tooltipSourceItems then
                    tooltip:AddLine("  ...and " .. (total - LootCodexSettings.tooltipSourceItems) .. " more", 0.5, 0.5, 0.5)
                end

                hasInfo = true
            end
        end
    end

    -- Found in (object sources)
    if LootCodexDB_ObjectItemIndex then
        local data = LootCodexDB_ObjectItemIndex[itemID]
        if data then
            local objects = data[3]
            if objects and #objects > 0 then
                local sorted = objects  -- verified descending in this database
                if not hasInfo then tooltip:AddLine(" ") end
                tooltip:AddLine("Found in:", 0.2, 0.8, 1.0)

                local show = math.min(#sorted, LootCodexSettings.tooltipSourceItems)
                for i = 1, show do
                    local objName, dropRate = sorted[i][1], sorted[i][2]

                    local rateStr = FormatRate(dropRate)

                    -- Look up zone from object loot data
                    local zone = ""
                    if LootCodexDB_Objects and LootCodexDB_Objects[objName] then
                        zone = LootCodexDB_Objects[objName].z or ""
                    end

                    local left
                    if zone ~= "" then
                        left = "  " .. objName .. " (" .. zone .. ")"
                    else
                        left = "  " .. objName
                    end
                    tooltip:AddDoubleLine(left, rateStr, 0.8, 0.8, 0.8, 0.8, 0.8, 0.8)
                end

                if #sorted > LootCodexSettings.tooltipSourceItems then
                    tooltip:AddLine("  ...and " .. (#sorted - LootCodexSettings.tooltipSourceItems) .. " more", 0.5, 0.5, 0.5)
                end

                hasInfo = true
            end
        end
    end

    -- Created by (profession recipes)
    local craft = LootCodexSettings.showCreatedBy and LootCodexDB_CreatedBy and LootCodexDB_CreatedBy[itemID]
    if craft then
        if not hasInfo then tooltip:AddLine(" ") end
        tooltip:AddLine("Created by:", 1.0, 0.6, 0.2)
        for _, c in ipairs(craft) do
            local left = "  " .. (Src.SKILL_NAMES[c[1]] or ("Skill " .. c[1]))
            if c[3] ~= 1 or c[4] ~= 1 then
                left = left .. (c[3] == c[4] and (" (" .. c[3] .. "x)") or (" (" .. c[3] .. "-" .. c[4] .. "x)"))
            end
            local right = c[2] > 0 and tostring(c[2]) or ""
            if c[5] == 1 then
                right = right .. " (trainer)"
            elseif c[5] == 2 then
                right = right .. " (recipe)"
            end
            tooltip:AddDoubleLine(left, right, 0.8, 0.8, 0.8, 0.8, 0.8, 0.8)
        end
        hasInfo = true
    end

    -- Bought from (vendors): own faction only, vendors in the current zone first, then cheapest
    local offers = LootCodexSettings.showVendors and Src.VisibleVendorOffers(itemID)
    if offers and #offers > 0 then
        if not hasInfo then tooltip:AddLine(" ") end
        tooltip:AddLine("Bought from:", 1.0, 0.82, 0)
        local show = math.min(#offers, LootCodexSettings.tooltipSourceItems)
        for i = 1, show do
            local left, right = Src.VendorOfferText(offers[i])
            tooltip:AddDoubleLine("  " .. left, right, 0.8, 0.8, 0.8, 1, 1, 1)
        end
        if #offers > show then
            tooltip:AddLine("  ...and " .. (#offers - show) .. " more", 0.5, 0.5, 0.5)
        end
        hasInfo = true
    end

    -- Reward from (quests): own faction and class only, closest to the player's level first
    local rewards = LootCodexSettings.showQuestRewards and Src.VisibleQuestRewards(itemID)
    if rewards and #rewards > 0 then
        if not hasInfo then tooltip:AddLine(" ") end
        tooltip:AddLine("Reward from:", 1.0, 0.82, 0)
        local show = math.min(#rewards, LootCodexSettings.tooltipSourceItems)
        for i = 1, show do
            local left, right = Src.QuestRewardText(rewards[i])
            tooltip:AddDoubleLine("  " .. left, right, 0.8, 0.8, 0.8, 0.8, 0.8, 0.8)
        end
        if #rewards > show then
            tooltip:AddLine("  ...and " .. (#rewards - show) .. " more", 0.5, 0.5, 0.5)
        end
        hasInfo = true
    end

    -- Pickpocketed from / Skinned from
    for _, kind in ipairs(EXTRA_LOOT) do
        local index = ExtraLootEnabled(kind) and _G[kind.db .. "Index"]
        local data = index and index[itemID]
        local mobs = data and data[3]
        if mobs and #mobs > 0 then
            local sorted = mobs  -- verified descending in this database
            if not hasInfo then tooltip:AddLine(" ") end
            tooltip:AddLine(kind.source, 0.6, 0.6, 1.0)
            local show = math.min(#sorted, LootCodexSettings.tooltipSourceItems)
            for i = 1, show do
                local npcID, rate = sorted[i][1], sorted[i][2]
                local npcInfo = LootCodexDB_Names and LootCodexDB_Names[npcID]
                local npcName = npcInfo and npcInfo[1] or ("NPC " .. npcID)
                local npcZone = npcInfo and npcInfo[2] or ""
                local left = "  " .. npcName .. (npcZone ~= "" and (" (" .. npcZone .. ")") or "")
                tooltip:AddDoubleLine(left, FormatRate(rate), 0.8, 0.8, 0.8, 0.8, 0.8, 0.8)
            end
            if #sorted > LootCodexSettings.tooltipSourceItems then
                tooltip:AddLine("  ...and " .. (#sorted - LootCodexSettings.tooltipSourceItems) .. " more", 0.5, 0.5, 0.5)
            end
            hasInfo = true
        end
    end

    if hasInfo then
        tooltip:Show()
    end
end

-- ============================================================
-- Item Browser: Reverse Lookup (Item -> Mobs)
-- ============================================================

local BROWSER_WIDTH = 500
local BROWSER_HEIGHT = 420
local BROWSER_ROW_HEIGHT = 26
local BROWSER_ICON_SIZE = 22
local BROWSER_MAX_DISPLAY = 500

-- Item index: uses pre-built LootCodexDB_ItemIndex from generated DB
-- Format: [itemID] = { "name", quality, { {npcID, dropRate}, ... } }

browserState = "items"  -- "items" or "mobs"
local browserSearchText = ""
local browserQualityFilter = { [0]=false, [1]=false, [2]=true, [3]=true, [4]=true, [5]=false }
local filteredItems = {}
selectedItemID = nil

local browserSortMode = "value"  -- "mobs", "name", "quality", "value"
local SORT_MODES = {"mobs", "name", "quality", "value"}
local SORT_LABELS = {mobs="Sources", name="Name", quality="Quality", value="AH Price"}

local QUALITY_NAMES = {[0]="Poor", [1]="Common", [2]="Uncommon", [3]="Rare", [4]="Epic", [5]="Legendary"}

local function GetAuctionPrice(itemID)
    if Auctionator and Auctionator.API and Auctionator.API.v1 then
        local ok, price = pcall(Auctionator.API.v1.GetAuctionPriceByItemID, "LootCodex", itemID)
        if ok and type(price) == "number" and price > 0 then return price end
    end
    if AucAdvanced and AucAdvanced.API and AucAdvanced.API.GetMarketValue then
        local ok, price = pcall(AucAdvanced.API.GetMarketValue, itemID)
        if ok and type(price) == "number" and price > 0 then return price end
    end
    return 0
end


-- ============================================================
-- Filter Items
-- ============================================================

-- Source filter of the browser: all / drop / object / vendor / craft / quest
Src.sourceFilter = "all"
Src.SOURCE_MODES = {"all", "drop", "object", "vendor", "craft", "quest"}
Src.SOURCE_LABELS = {all = "All sources", drop = "Drops", object = "Objects", vendor = "Vendors",
                     craft = "Crafted", quest = "Quests"}

-- Name / quality of an item from whichever table knows it
function Src.ItemNameQuality(itemID)
    local t = (LootCodexDB_ItemIndex and LootCodexDB_ItemIndex[itemID])
        or (LootCodexDB_ObjectItemIndex and LootCodexDB_ObjectItemIndex[itemID])
        or (LootCodexDB_ItemNames and LootCodexDB_ItemNames[itemID])
    if t then return t[1], t[2] end
    local name, _, quality = GetItemInfo(itemID)
    return name, quality
end

-- Number of sources of each kind for an item
function Src.SourceCounts(itemID)
    local d = LootCodexDB_ItemIndex and LootCodexDB_ItemIndex[itemID]
    local o = LootCodexDB_ObjectItemIndex and LootCodexDB_ObjectItemIndex[itemID]
    local v = LootCodexDB_Vendors and LootCodexDB_Vendors[itemID]
    local c = LootCodexDB_CreatedBy and LootCodexDB_CreatedBy[itemID]
    local q = LootCodexDB_QuestRewards and LootCodexDB_QuestRewards[itemID]
    return {drop = d and Src.IndexSourceCount(d[3]) or 0, object = o and o[3] and #o[3] or 0,
            vendor = v and #v or 0, craft = c and #c or 0, quest = q and #q or 0}
end

-- "12 mobs, 2 obj, 3 vendors, crafted, 1 quest"
function Src.SourcesLabel(counts)
    local parts = {}
    if counts.drop > 0 then parts[#parts + 1] = counts.drop .. " mobs" end
    if counts.object > 0 then parts[#parts + 1] = counts.object .. " obj" end
    if counts.vendor > 0 then parts[#parts + 1] = counts.vendor .. " vend" end
    if counts.craft > 0 then parts[#parts + 1] = "craft" end
    if counts.quest > 0 then parts[#parts + 1] = counts.quest .. " quest" end
    return table.concat(parts, ", ")
end

-- Only retain the displayable prefix. The source-ranked catalog is sorted at build time.
local function FilterItems(searchText)
    local mode, sort = Src.sourceFilter, browserSortMode
    local search = strlower(searchText or "")
    local key = sort .. ":" .. mode .. ":"
    for q = 0, 5 do key = key .. (browserQualityFilter[q] and "1" or "0") end
    key = key .. search
    -- Share quotes across short browser searches. No timers or saved prices.
    if sort == "value" then
        local now, provider = GetTime(), GetAHAddonName()
        if not Src.quotes or now >= Src.quoteExpiry or provider ~= Src.quoteProvider then
            Src.quotes, Src.quoteExpiry, Src.quoteProvider = {}, now + 10, provider
            Src.lastFilter = nil
        end
    end
    if key == Src.lastFilter then return end
    Src.lastFilter = nil
    local data = Src.ns
    local result, total = {}, 0
    local source = ({drop=LootCodexDB_ItemIndex, object=LootCodexDB_ObjectItemIndex,
        vendor=LootCodexDB_Vendors, craft=LootCodexDB_CreatedBy, quest=LootCodexDB_QuestRewards})[mode]
    local function add(id, dynamic)
        if source and not source[id] then return end
        local name, quality = Src.ItemNameQuality(id)
        if not name or not quality then
            Src.awaiting[id] = true
            return
        end
        if not browserQualityFilter[quality] then return end
        if search ~= "" and not string.find(strlower(name), search, 1, true) then return end
        total = total + 1
        if not dynamic and sort == "mobs" and #result >= BROWSER_MAX_DISPLAY then return end
        local item = {itemID=id, name=name, quality=quality}
        if sort == "value" then
            local value = Src.quotes[id]
            if value == nil then
                value = GetAuctionPrice(id)
                Src.quotes[id] = value
            end
            item.value = value
        end
        if sort == "mobs" then
            local c = Src.SourceCounts(id)
            item.sourceCount = c.drop+c.object+c.vendor+c.craft+c.quest
        end
        result[#result+1] = item
    end
    if data.catalog then
        for _, id in ipairs(data.catalog) do add(id, false) end
        for _, id in ipairs(data.dynamicIDs) do add(id, true) end
    else
        -- An unmodified database has no precomputed catalog.
        local seen = {}
        for _, db in ipairs({LootCodexDB_ItemIndex,LootCodexDB_ObjectItemIndex,LootCodexDB_Vendors,
                               LootCodexDB_CreatedBy,LootCodexDB_QuestRewards}) do
            for id in pairs(db) do
                if not seen[id] then seen[id] = true; add(id,true) end
            end
        end
    end
    local field = ({quality="quality",value="value",mobs="sourceCount"})[sort]
    table.sort(result,function(a,b)
        if field and a[field] ~= b[field] then return a[field] > b[field] end
        if a.name ~= b.name then return a.name < b.name end
        return a.itemID < b.itemID
    end)
    filteredItems = {}
    for i = 1, math.min(#result,BROWSER_MAX_DISPLAY) do filteredItems[i] = result[i] end
    Src.totalFiltered = total
    Src.lastFilter = key
end

-- ============================================================
-- Browser Frame
-- ============================================================

browser = CreateFrame("Frame", "LootCodexBrowserFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate")
browser:SetSize(BROWSER_WIDTH, BROWSER_HEIGHT)
browser:SetPoint("CENTER")
browser:SetMovable(true)
browser:EnableMouse(true)
browser:RegisterForDrag("LeftButton")
browser:SetScript("OnDragStart", browser.StartMoving)
browser:SetScript("OnDragStop", browser.StopMovingOrSizing)
browser:SetClampedToScreen(true)
browser:SetFrameStrata("DIALOG")
browser:Hide()

browser:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
    tile = true, tileSize = 32, edgeSize = 32,
    insets = {left = 11, right = 12, top = 12, bottom = 11},
})
browser:SetBackdropColor(0, 0, 0, 0.9)

-- Title
local bTitleText = browser:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
bTitleText:SetPoint("TOP", 0, -18)
bTitleText:SetText("Item Browser")

-- Close button
local bCloseBtn = CreateFrame("Button", nil, browser, "UIPanelCloseButton")
bCloseBtn:SetPoint("TOPRIGHT", -5, -5)

-- Settings gear button
local bSettingsBtn = CreateFrame("Button", nil, browser)
bSettingsBtn:SetSize(20, 20)
bSettingsBtn:SetPoint("RIGHT", bCloseBtn, "LEFT", -2, 0)
local bSettingsIcon = bSettingsBtn:CreateTexture(nil, "ARTWORK")
bSettingsIcon:SetAllPoints()
bSettingsIcon:SetTexture("Interface\\Buttons\\UI-OptionsButton")
bSettingsBtn:SetScript("OnClick", function()
    Settings.OpenToCategory(optionsCategory:GetID())
end)
bSettingsBtn:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Settings")
    GameTooltip:Show()
end)
bSettingsBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

-- Farm Finder button (top left; shown only when LootCodex_Farm.lua is loaded)
Src.farmBtn = CreateFrame("Button", nil, browser, "UIPanelButtonTemplate")
Src.farmBtn:SetSize(96, 20)
Src.farmBtn:SetPoint("TOPLEFT", 18, -16)
Src.farmBtn:SetText("Farm Finder")
Src.farmBtn:SetScript("OnClick", function()
    if LootCodex_ToggleFarm then LootCodex_ToggleFarm() end
end)
Src.farmBtn:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Farm Finder")
    GameTooltip:AddLine("NPCs with the most valuable loot: average per kill, gold per hour, valuable drops.", 1, 1, 1, true)
    GameTooltip:AddLine("/lc farm", 0.6, 0.6, 0.6)
    GameTooltip:Show()
end)
Src.farmBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
browser:HookScript("OnShow", function() Src.farmBtn:SetShown(LootCodex_ToggleFarm ~= nil) end)

tinsert(UISpecialFrames, "LootCodexBrowserFrame")

-- Subtitle / filter info
local bSubtitleText = browser:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
bSubtitleText:SetPoint("TOP", bTitleText, "BOTTOM", 0, -2)
bSubtitleText:SetText("")

-- ============================================================
-- Back Button (mob-list state only)
-- ============================================================

local backBtn = CreateFrame("Button", nil, browser)
backBtn:SetSize(200, 20)
backBtn:SetPoint("TOP", bTitleText, "BOTTOM", 0, -2)

local backBtnText = backBtn:CreateFontString(nil, "OVERLAY", "GameFontNormal")
backBtnText:SetPoint("LEFT")
backBtnText:SetText("|cff33ff99< Back to items|r")
backBtn:SetScript("OnEnter", function(self)
    backBtnText:SetText("|cffffffff< Back to items|r")
end)
backBtn:SetScript("OnLeave", function(self)
    backBtnText:SetText("|cff33ff99< Back to items|r")
end)
backBtn:Hide()

-- ============================================================
-- Item Detail Header (mob-list state only)
-- ============================================================

bItemIcon = browser:CreateTexture(nil, "ARTWORK")
bItemIcon:SetSize(28, 28)
bItemIcon:SetPoint("TOPLEFT", 20, -58)
bItemIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
bItemIcon:Hide()

local bItemName = browser:CreateFontString(nil, "OVERLAY", "GameFontNormal")
bItemName:SetPoint("LEFT", bItemIcon, "RIGHT", 6, 0)
bItemName:SetJustifyH("LEFT")
bItemName:Hide()

local bMobCountText = browser:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
bMobCountText:SetPoint("TOPLEFT", bItemIcon, "BOTTOMLEFT", 0, -2)
bMobCountText:Hide()

-- ============================================================
-- Search Box (item-list state only)
-- ============================================================

local searchBox = CreateFrame("EditBox", "LootCodexBrowserSearch", browser, "InputBoxTemplate")
searchBox:SetSize(BROWSER_WIDTH - 80, 20)
searchBox:SetPoint("TOP", bTitleText, "BOTTOM", 20, -18)
searchBox:SetAutoFocus(false)
searchBox:SetMaxLetters(60)

local searchLabel = browser:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
searchLabel:SetPoint("RIGHT", searchBox, "LEFT", -4, 0)
searchLabel:SetText("Search:")

-- Debounce timer
local searchTimer = nil

searchBox:SetScript("OnTextChanged", function(self, userInput)
    if not userInput then return end
    if searchTimer then searchTimer:Cancel() end
    searchTimer = C_Timer.NewTimer(0.2, function()
        browserSearchText = self:GetText()
        if browserState == "items" then
            FilterItems(browserSearchText)
            PopulateBrowserItems()
        end
    end)
end)

searchBox:SetScript("OnEscapePressed", function(self)
    self:ClearFocus()
end)

searchBox:SetScript("OnEnterPressed", function(self)
    self:ClearFocus()
end)

-- ============================================================
-- Quality Selector — toggle buttons (item-list state only)
-- ============================================================

local qualityFrame = CreateFrame("Frame", nil, browser)
qualityFrame:SetSize(BROWSER_WIDTH - 40, 20)
qualityFrame:SetPoint("TOP", searchBox, "BOTTOM", 0, -4)

local qualityButtons = {}

local function UpdateQualityButtons()
    for q = 0, 5 do
        local btn = qualityButtons[q]
        if browserQualityFilter[q] then
            local r, g, b = GetQualityColor(q)
            btn.label:SetTextColor(r, g, b)
            btn.bg:SetColorTexture(r, g, b, 0.15)
            btn.bg:Show()
        else
            btn.label:SetTextColor(0.35, 0.35, 0.35)
            btn.bg:Hide()
        end
    end
end

local SHORT_QUALITY = { [0]="Poor", [1]="Com", [2]="Unc", [3]="Rare", [4]="Epic", [5]="Leg" }
local prevBtn = nil

for q = 0, 5 do
    local btn = CreateFrame("Button", nil, qualityFrame)
    btn:SetSize(56, 18)
    if prevBtn then
        btn:SetPoint("LEFT", prevBtn, "RIGHT", 4, 0)
    else
        btn:SetPoint("LEFT", 0, 0)
    end

    local bg = btn:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(1, 1, 1, 0.15)
    btn.bg = bg

    local label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    label:SetPoint("CENTER")
    label:SetText(SHORT_QUALITY[q])
    btn.label = label

    btn:SetScript("OnClick", function()
        browserQualityFilter[q] = not browserQualityFilter[q]
        UpdateQualityButtons()
        FilterItems(browserSearchText)
        PopulateBrowserItems()
    end)

    qualityButtons[q] = btn
    prevBtn = btn
end

-- ============================================================
-- Sort Selector — inline text button (right side of quality row)
-- ============================================================

local sortBtn = CreateFrame("Button", nil, browser)
sortBtn:SetHeight(18)
sortBtn:SetPoint("RIGHT", browser, "RIGHT", -20, 0)
sortBtn:SetPoint("TOP", qualityFrame, "BOTTOM", 0, -2)

local sortLabel = sortBtn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
sortLabel:SetPoint("LEFT")
sortLabel:SetText("Sort:")
sortLabel:SetTextColor(0.8, 0.8, 0.8)

local sortValue = sortBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
sortValue:SetPoint("LEFT", sortLabel, "RIGHT", 3, 0)

sortBtn:SetScript("OnEnter", function(self)
    sortValue:SetTextColor(1, 1, 1)
end)
sortBtn:SetScript("OnLeave", function(self)
    sortValue:SetTextColor(0.62, 0.62, 0.62)
end)

local sortMenuFrame = CreateFrame("Frame", "LootCodexSortMenu", UIParent, "UIDropDownMenuTemplate")

local function UpdateSortText()
    sortValue:SetText(SORT_LABELS[browserSortMode] .. " \124cff888888v\124r")
    sortValue:SetTextColor(0.62, 0.62, 0.62)
end
sortBtn:SetWidth(90)

UIDropDownMenu_Initialize(sortMenuFrame, function(self, level)
    for _, mode in ipairs(SORT_MODES) do
        local info = UIDropDownMenu_CreateInfo()
        info.text = SORT_LABELS[mode]
        info.value = mode
        info.checked = (browserSortMode == mode)
        if mode == "value" and not IsAHAddonAvailable() then
            info.text = SORT_LABELS[mode] .. " (no AH addon)"
            info.disabled = true
            info.tooltipTitle = "Requires AH Addon"
            info.tooltipText = "Install Auctionator or Auctioneer to sort by auction house prices."
        else
            info.func = function(btn)
                browserSortMode = btn.value
                UpdateSortText()
                FilterItems(browserSearchText)
                PopulateBrowserItems()
            end
        end
        UIDropDownMenu_AddButton(info, level)
    end
end, "MENU")

sortBtn:SetScript("OnClick", function(self)
    ToggleDropDownMenu(1, nil, sortMenuFrame, self, 0, 0)
end)

UpdateSortText()

-- Source filter selector (left side, same line as Sort)
Src.sourceBtn = CreateFrame("Button", nil, browser)
Src.sourceBtn:SetHeight(18)
Src.sourceBtn:SetWidth(160)
Src.sourceBtn:SetPoint("LEFT", browser, "LEFT", 22, 0)
Src.sourceBtn:SetPoint("TOP", qualityFrame, "BOTTOM", 0, -2)
do
    local label = Src.sourceBtn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    label:SetPoint("LEFT")
    label:SetText("Source:")
    label:SetTextColor(0.8, 0.8, 0.8)
    local value = Src.sourceBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    value:SetPoint("LEFT", label, "RIGHT", 3, 0)
    Src.sourceValue = value
    Src.sourceBtn:SetScript("OnEnter", function() value:SetTextColor(1, 1, 1) end)
    Src.sourceBtn:SetScript("OnLeave", function() value:SetTextColor(0.62, 0.62, 0.62) end)
    local menu = CreateFrame("Frame", "LootCodexSourceMenu", UIParent, "UIDropDownMenuTemplate")
    function Src.UpdateSourceText()
        value:SetText(Src.SOURCE_LABELS[Src.sourceFilter] .. " \124cff888888v\124r")
        value:SetTextColor(0.62, 0.62, 0.62)
    end
    UIDropDownMenu_Initialize(menu, function(self, level)
        for _, mode in ipairs(Src.SOURCE_MODES) do
            local info = UIDropDownMenu_CreateInfo()
            info.text = Src.SOURCE_LABELS[mode]
            info.value = mode
            info.checked = (Src.sourceFilter == mode)
            info.func = function(btn)
                Src.sourceFilter = btn.value
                Src.UpdateSourceText()
                FilterItems(browserSearchText)
                PopulateBrowserItems()
            end
            UIDropDownMenu_AddButton(info, level)
        end
    end, "MENU")
    Src.sourceBtn:SetScript("OnClick", function(self) ToggleDropDownMenu(1, nil, menu, self, 0, 0) end)
    Src.UpdateSourceText()
end

-- ============================================================
-- Browser Scroll Frame
-- ============================================================

local bScrollFrame = CreateFrame("ScrollFrame", "LootCodexBrowserScrollFrame", browser, "UIPanelScrollFrameTemplate")
bScrollFrame:SetPoint("TOPLEFT", 16, -122)
bScrollFrame:SetPoint("BOTTOMRIGHT", -34, 16)

local bScrollChild = CreateFrame("Frame", nil, bScrollFrame)
bScrollChild:SetSize(BROWSER_WIDTH - 50, 1)
bScrollFrame:SetScrollChild(bScrollChild)

-- ============================================================
-- Browser Row Pool
-- ============================================================

browserRows = {}

local function CreateBrowserRow(index)
    local row = CreateFrame("Button", nil, bScrollChild)
    row:SetSize(BROWSER_WIDTH - 55, BROWSER_ROW_HEIGHT)
    row:SetPoint("TOPLEFT", 0, -(index - 1) * BROWSER_ROW_HEIGHT)

    local highlight = row:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints()
    highlight:SetColorTexture(1, 1, 1, 0.1)

    local icon = row:CreateTexture(nil, "ARTWORK")
    icon:SetSize(BROWSER_ICON_SIZE, BROWSER_ICON_SIZE)
    icon:SetPoint("LEFT", 4, 0)
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    row.icon = icon

    local nameText = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    nameText:SetPoint("LEFT", icon, "RIGHT", 6, 4)
    nameText:SetPoint("RIGHT", row, "RIGHT", -70, 0)
    nameText:SetJustifyH("LEFT")
    nameText:SetWordWrap(false)
    row.nameText = nameText

    local zoneText = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    zoneText:SetPoint("TOPLEFT", nameText, "BOTTOMLEFT", 0, -1)
    zoneText:SetPoint("RIGHT", row, "RIGHT", -70, 0)
    zoneText:SetJustifyH("LEFT")
    zoneText:SetWordWrap(false)
    zoneText:SetTextColor(0.5, 0.5, 0.5)
    zoneText:Hide()
    row.zoneText = zoneText

    local rateText = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    rateText:SetPoint("RIGHT", -4, 0)
    rateText:SetJustifyH("RIGHT")
    rateText:SetWidth(190)
    row.rateText = rateText

    -- Tooltip
    row:SetScript("OnEnter", function(self)
        if self.itemID then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetHyperlink("item:" .. self.itemID)
            GameTooltip:Show()
        end
    end)
    row:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)

    browserRows[index] = row
    return row
end

-- ============================================================
-- Populate Browser: Item List
-- ============================================================

function PopulateBrowserItems()
    browserState = "items"

    -- Show item-list controls
    searchBox:Show()
    searchLabel:Show()
    qualityFrame:Show()
    sortBtn:Show()
    Src.sourceBtn:Show()
    bSubtitleText:Show()
    backBtn:Hide()
    bItemIcon:Hide()
    bItemName:Hide()
    bMobCountText:Hide()

    -- Adjust scroll top for search/quality/sort controls
    bScrollFrame:SetPoint("TOPLEFT", 16, -118)

    local count = Src.totalFiltered or #filteredItems
    local capped = count > BROWSER_MAX_DISPLAY

    if capped then
        bSubtitleText:SetText("Showing " .. BROWSER_MAX_DISPLAY .. " of " .. count .. " items — refine search")
    else
        bSubtitleText:SetText(count .. " items")
    end

    local displayCount = capped and BROWSER_MAX_DISPLAY or count

    Src.DisplayRows(bScrollFrame, bScrollChild, browserRows, CreateBrowserRow, BROWSER_ROW_HEIGHT, displayCount, function(row, i)
        local item = filteredItems[i]

        row.itemID = item.itemID
        row.isItemRow = true

        local r, g, b = GetQualityColor(item.quality)
        row.nameText:ClearAllPoints()
        row.nameText:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
        row.nameText:SetPoint("RIGHT", row, "RIGHT", browserSortMode == "mobs" and -195 or -100, 0)
        row.nameText:SetText(item.name .. GetProfessionTag(item.itemID))
        row.nameText:SetTextColor(r, g, b)

        row.zoneText:Hide()

        if browserSortMode == "quality" then
            local qr, qg, qb = GetQualityColor(item.quality)
            row.rateText:SetText(QUALITY_NAMES[item.quality] or "")
            row.rateText:SetTextColor(qr, qg, qb)
        elseif browserSortMode == "value" then
            row.rateText:SetText(FormatPrice(item.value))
            row.rateText:SetTextColor(1, 0.82, 0)
        else
            row.rateText:SetText(Src.SourcesLabel(Src.SourceCounts(item.itemID)))
            row.rateText:SetTextColor(0.6, 0.6, 0.6)
        end

        local texture
        if C_Item and C_Item.GetItemIconByID then
            texture = C_Item.GetItemIconByID(item.itemID)
        end
        if not texture then
            local _, _, _, _, _, _, _, _, _, tex = GetItemInfo(item.itemID)
            texture = tex
        end
        row.icon:SetTexture(texture or "Interface\\Icons\\INV_Misc_QuestionMark")
        row.icon:Show()

        -- Click: open mob list for this item
        row:SetScript("OnClick", function(self, button)
            if self.itemID and IsModifiedClick("CHATLINK") then
                local _, link = GetItemInfo(self.itemID)
                if link then
                    ChatEdit_InsertLink(link)
                end
                return
            end
            if self.itemID then
                selectedItemID = self.itemID
                PopulateBrowserMobs(self.itemID)
            end
        end)

        row:Show()
    end)
end

-- ============================================================
-- Populate Browser: Mob List (for a specific item)
-- ============================================================

function PopulateBrowserMobs(itemID)
    browserState = "mobs"
    local data = LootCodexDB_ItemIndex and LootCodexDB_ItemIndex[itemID]
    local objData = LootCodexDB_ObjectItemIndex and LootCodexDB_ObjectItemIndex[itemID]

    local itemName, quality = Src.ItemNameQuality(itemID)
    if not itemName then return end

    local mobCount = data and Src.IndexSourceCount(data[3]) or 0
    local sources = data and data[3] or {}
    local objects = objData and objData[3] or {}
    local offers = Src.VisibleVendorOffers(itemID) or {}
    local crafts = LootCodexDB_CreatedBy and LootCodexDB_CreatedBy[itemID] or {}
    local rewards = Src.VisibleQuestRewards(itemID) or {}

    -- Hide item-list controls
    searchBox:Hide()
    searchLabel:Hide()
    qualityFrame:Hide()
    sortBtn:Hide()
    Src.sourceBtn:Hide()
    bSubtitleText:Hide()

    -- Show mob-list controls
    backBtn:Show()
    bItemIcon:Show()
    bItemName:Show()
    bMobCountText:Show()

    -- Item header
    local r, g, b = GetQualityColor(quality or 1)
    bItemName:SetText(itemName)
    bItemName:SetTextColor(r, g, b)

    local texture
    if C_Item and C_Item.GetItemIconByID then
        texture = C_Item.GetItemIconByID(itemID)
    end
    if not texture then
        local _, _, _, _, _, _, _, _, _, tex = GetItemInfo(itemID)
        texture = tex
    end
    bItemIcon:SetTexture(texture or "Interface\\Icons\\INV_Misc_QuestionMark")

    -- Summary text
    local parts = {}
    if mobCount > 0 then parts[#parts + 1] = mobCount .. " mobs" end
    if #objects > 0 then parts[#parts + 1] = #objects .. " objects" end
    if #offers > 0 then parts[#parts + 1] = #offers .. " vendors" end
    if #crafts > 0 then parts[#parts + 1] = "crafted" end
    if #rewards > 0 then parts[#parts + 1] = #rewards .. " quests" end
    bMobCountText:SetText("Sources: " .. table.concat(parts, ", ")
        .. ((mobCount > 0 or #offers > 0 or #rewards > 0) and "  |cff888888(click an NPC: waypoint)|r" or ""))

    -- Adjust scroll top below item header
    bScrollFrame:SetPoint("TOPLEFT", 16, -108)

    local dropCount = math.min(mobCount, BROWSER_MAX_DISPLAY)
    local rowIndex, entries = dropCount, {}
    local function AddRow(name, zone, right, nr, ng, nb, rr, rg, rb, npcID)
        if rowIndex >= BROWSER_MAX_DISPLAY then return end
        rowIndex = rowIndex + 1
        entries[rowIndex] = {name, zone, right, nr, ng, nb, rr, rg, rb, npcID}
    end
    local function AddHeader(text, hr, hg, hb)
        if rowIndex > 0 then AddRow(" ", nil, "", 1, 1, 1) end
        AddRow(text, nil, "", hr, hg, hb)
    end

    -- Found in
    if #objects > 0 then
        AddHeader("Found in:", 0.2, 0.8, 1.0)
        for i = 1, #objects do
            local objName, dropRate = objects[i][1], objects[i][2]
            local objZone = LootCodexDB_Objects and LootCodexDB_Objects[objName] and LootCodexDB_Objects[objName].z or ""
            AddRow(objName, objZone, FormatRate(dropRate), 0.7, 0.9, 1.0)
        end
    end

    -- Bought from
    if #offers > 0 then
        AddHeader("Bought from:", 1.0, 0.82, 0)
        for _, o in ipairs(offers) do
            local left, right = Src.VendorOfferText(o)
            AddRow(left, nil, right, 1, 1, 1, 1, 1, 1, o[1])
        end
    end

    -- Created by
    if #crafts > 0 then
        AddHeader("Created by:", 1.0, 0.6, 0.2)
        for _, c in ipairs(crafts) do
            local left = Src.SKILL_NAMES[c[1]] or ("Skill " .. c[1])
            if c[3] ~= 1 or c[4] ~= 1 then
                left = left .. (c[3] == c[4] and (" (" .. c[3] .. "x)") or (" (" .. c[3] .. "-" .. c[4] .. "x)"))
            end
            local right = (c[2] > 0 and tostring(c[2]) or "") .. (c[5] == 1 and " (trainer)" or c[5] == 2 and " (recipe)" or "")
            AddRow(left, nil, right, 1, 1, 1, 0.8, 0.8, 0.8)
        end
    end

    -- Reward from
    if #rewards > 0 then
        AddHeader("Reward from:", 1.0, 0.82, 0)
        for _, rw in ipairs(rewards) do
            local left, right = Src.QuestRewardText(rw)
            local giver = Src.QuestGiver(rw[1])
            AddRow(left, nil, right, 1, 1, 1, 0.8, 0.8, 0.8, type(giver) == "number" and giver or nil)
        end
    end

    Src.DisplayRows(bScrollFrame, bScrollChild, browserRows, CreateBrowserRow, BROWSER_ROW_HEIGHT, rowIndex, function(row, i)
        local name, zone, right, nr, ng, nb, rr, rg, rb, npcID
        if i <= dropCount then
            local rate
            if type(sources[1]) == "number" then
                npcID, rate = sources[2*i-1], sources[2*i]
            else
                npcID, rate = sources[i][1], sources[i][2]
            end
            name, zone, right = Src.NpcName(npcID), Src.NpcZone(npcID), FormatRate(rate)
            nr, ng, nb, rr, rg, rb = 1, 1, 1, 1, 0.82, 0
        else
            local v = entries[i]
            name, zone, right, nr, ng, nb, rr, rg, rb, npcID =
                v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8], v[9], v[10]
        end
        row.itemID = itemID
        row.isItemRow = false
        row.nameText:ClearAllPoints()
        row.nameText:SetPoint("LEFT", row.icon, "RIGHT", 6, zone and zone ~= "" and 4 or 0)
        row.nameText:SetPoint("RIGHT", row, "RIGHT", -100, 0)
        row.nameText:SetText(name)
        row.nameText:SetTextColor(nr, ng, nb)
        if zone and zone ~= "" then
            row.zoneText:SetText(zone)
            row.zoneText:Show()
        else
            row.zoneText:Hide()
        end
        row.rateText:SetText(right or "")
        row.rateText:SetTextColor(rr or 1, rg or 0.82, rb or 0)
        row.icon:SetTexture(nil)
        row.icon:Hide()
        row:SetScript("OnClick", function(self, button)
            if self.itemID and IsModifiedClick("CHATLINK") then
                local _, link = GetItemInfo(self.itemID)
                if link then ChatEdit_InsertLink(link) end
            elseif npcID then
                Src.SetWaypoint(npcID)
            end
        end)
        row:Show()
    end)
end

-- ============================================================
-- Back Button Handler
-- ============================================================

backBtn:SetScript("OnClick", function()
    PopulateBrowserItems()
end)

-- ============================================================
-- Open Browser
-- ============================================================

function LootCodex_OpenBrowser()
    if not LootCodexDB_ItemIndex then
        print(PREFIX .. "Loot database not loaded.")
        return
    end

    -- Fall back from value sort if AH addon is not available
    if browserSortMode == "value" and not IsAHAddonAvailable() then
        browserSortMode = "mobs"
        UpdateSortText()
    end

    browserSearchText = ""
    searchBox:SetText("")

    UpdateQualityButtons()
    FilterItems(browserSearchText)
    PopulateBrowserItems()

    bTitleText:SetText("Item Browser")
    browser:Show()
end

-- ============================================================
-- NPC/Object Tooltip: Append unit drops during tooltip construction
-- ============================================================

local lcTooltipFrame = CreateFrame("Frame", nil, GameTooltip)
local lcCachedNpc = nil
local lcCachedLines = nil

-- Build cached tooltip lines from a loot data table (shared by NPC and object paths)
-- ============================================================
-- Profit chance: distribution of the loot value of one kill
-- ============================================================
-- Model:
--   value of an item  = max(AH price - 5% AH cut, vendor price) * average stack size
--   kill loot         = independent drops, except "k of N" groups: epic (and separately
--                       rare) items whose rates add up to >= 90% are drawn as
--                       floor(S) picks + 1 more with probability frac(S), weighted by rate
--                       (a boss gives e.g. 2 of its 10 epics, not each one on its own)
--   skinning          = one pick from the skinning table (each skin gives one kind)
--   pickpocketing     = independent drops
--   cheap / minor     = items that don't fit the value grid, or beyond the
--                       PROFIT_MAX_ITEMS most valuable, count at their average value
-- The distribution is a fixed array of PROFIT_BUCKETS value steps, so the cost is
-- bounded (~items * buckets) and results are cached per NPC / difficulty for 60 s.
local PROFIT_BUCKETS = 400
local PROFIT_MAX_ITEMS = 80
local PROFIT_MAX_PICKS = 8
local PROFIT_CACHE_SECONDS = 60
local AH_CUT = 0.05
local profitCache, profitSweep = {}, 0

local function ProfitItemValue(itemID, stack, ahAvailable)
    local sellPrice = LootCodexDB_SellPrice and LootCodexDB_SellPrice[itemID]
    if not sellPrice then sellPrice = select(11, GetItemInfo(itemID)) end
    local ah = ahAvailable and GetAuctionPrice(itemID) or 0
    local value = math.max(ah * (1 - AH_CUT), sellPrice or 0)
    if stack then value = value * (stack[1] + stack[2]) / 2 end
    return value, sellPrice == nil and ah == 0    -- second: item info not loaded yet
end

-- items: {itemID, name, rate, quality, modes, worldDrop, stack, source = nil|"skin"|"pick"}
local function CalcProfitThresholds(items, avgMoney, cacheKey)
    local now = GetTime()
    if now >= profitSweep then
        for key, value in pairs(profitCache) do
            if now - value.time >= PROFIT_CACHE_SECONDS then profitCache[key] = nil end
        end
        profitSweep = now + PROFIT_CACHE_SECONDS
    end
    local cached = cacheKey and profitCache[cacheKey]
    if cached and now - cached.time < PROFIT_CACHE_SECONDS then
        return cached.result
    end

    local ahAvailable = IsAHAddonAvailable()
    local constant = (avgMoney and avgMoney > 0) and avgMoney or 0   -- average part (copper)
    local incomplete = false

    -- 1) value every item, split into independent drops and "k of N" group candidates
    local indep, groupCand = {}, {[3] = {}, [4] = {}, skin = {}}
    for i = 1, #items do
        local e = items[i]
        local p = (e[3] or 0) / 100
        if p > 0 then
            if p > 1 then p = 1 end
            local value, missing = ProfitItemValue(e[1], e[7], ahAvailable)
            if missing then incomplete = true end
            local it = {p = p, value = value}
            if e.source == "skin" then
                groupCand.skin[#groupCand.skin + 1] = it
            elseif not e.source and not e[7] and p <= 0.6 and (e[4] or 0) >= 3 then
                local tier = e[4] >= 4 and 4 or 3
                groupCand[tier][#groupCand[tier] + 1] = it
            else
                indep[#indep + 1] = it
            end
        end
    end

    local groups = {}
    for _, key in ipairs({4, 3, "skin"}) do
        local cand = groupCand[key]
        local sum = 0
        for _, it in ipairs(cand) do sum = sum + it.p end
        if #cand >= 2 and sum >= 0.9 then
            local picks = math.min(math.floor(sum), PROFIT_MAX_PICKS)
            groups[#groups + 1] = {items = cand, sum = sum, picks = picks,
                                   extra = (picks < PROFIT_MAX_PICKS) and (sum - math.floor(sum)) or 0}
        else
            for _, it in ipairs(cand) do indep[#indep + 1] = it end
        end
    end

    -- 2) only the most valuable independent drops go into the distribution
    table.sort(indep, function(a, b) return a.p * a.value > b.p * b.value end)
    for i = #indep, PROFIT_MAX_ITEMS + 1, -1 do
        constant = constant + indep[i].p * indep[i].value
        indep[i] = nil
    end

    -- 3) value grid: PROFIT_BUCKETS steps up to the largest possible total
    local maxTotal = 0
    for _, it in ipairs(indep) do maxTotal = maxTotal + it.value end
    for _, g in ipairs(groups) do
        local top = 0
        for _, it in ipairs(g.items) do if it.value > top then top = it.value end end
        maxTotal = maxTotal + top * (g.picks + (g.extra > 0 and 1 or 0))
    end
    if maxTotal <= 0 then
        if constant <= 0 then return nil end
    end
    local unit = math.max(1, maxTotal / PROFIT_BUCKETS)

    local dist, hi = {[0] = 1}, 0

    -- independent drops: in-place knapsack, top down
    for _, it in ipairs(indep) do
        local val = math.floor(it.value / unit + 0.5)
        if val == 0 then
            constant = constant + it.p * it.value      -- below one step: average value
        else
            local p, q = it.p, 1 - it.p
            for k = hi, 0, -1 do
                local d = dist[k]
                if d and d > 0 then
                    dist[k + val] = (dist[k + val] or 0) + d * p
                    dist[k] = d * q
                end
            end
            hi = hi + val
        end
    end

    -- "k of N" groups: convolve with one weighted pick per drawn item
    local function Pick(g, weight)
        local out = {}
        for k = 0, hi + g.maxVal do out[k] = 0 end
        for k = 0, hi do
            local d = dist[k] or 0
            if d > 0 then
                for _, it in ipairs(g.items) do
                    local kk = k + it.val
                    out[kk] = out[kk] + d * it.w * weight
                end
                if weight < 1 then out[k] = out[k] + d * (1 - weight) end
            end
        end
        dist, hi = out, hi + g.maxVal
    end
    for _, g in ipairs(groups) do
        g.maxVal = 0
        for _, it in ipairs(g.items) do
            it.val = math.floor(it.value / unit + 0.5)
            it.w = it.p / g.sum
            if it.val > g.maxVal then g.maxVal = it.val end
        end
        for _ = 1, g.picks do Pick(g, 1) end
        if g.extra > 0.01 then Pick(g, g.extra) end
    end

    -- 4) thresholds: total = steps * unit + constant
    local results = {}
    for _, thresh in ipairs(LootCodexSettings.profitThresholds) do
        local target = thresh / 100
        local found
        if thresh >= 50 then
            -- largest value with P(total >= value) >= target
            local cumBelow = 0
            for k = 0, hi do
                local d = dist[k] or 0
                if d > 0 then
                    if 1 - cumBelow >= target - 1e-9 then found = k end
                    cumBelow = cumBelow + d
                end
            end
        else
            -- lowest value with P(total >= value) <= target (a "lucky" kill)
            local cumAbove = 0
            for k = hi, 0, -1 do
                local d = dist[k] or 0
                if d > 0 then
                    cumAbove = cumAbove + d
                    if cumAbove <= target + 1e-9 then found = k else break end
                end
            end
        end
        if found then
            results[#results + 1] = {pct = thresh, price = math.floor(found * unit + constant), inverted = (thresh < 50)}
        end
    end
    local result = #results > 0 and results or nil
    if cacheKey and not incomplete then
        profitCache[cacheKey] = {time = now, result = result}
    end
    return result
end

-- One compact line per pickpocketing / skinning table for the NPC tooltip
local function BuildExtraLootLines(npcID)
    if not npcID then return nil end
    local out
    for _, kind in ipairs(EXTRA_LOOT) do
        local list = GetExtraLoot(kind, npcID)
        if list then
            local sorted = {}
            for i, e in ipairs(list) do sorted[i] = e end
            table.sort(sorted, function(a, b) return a[3] > b[3] end)
            local parts = {}
            for i = 1, math.min(#sorted, 3) do
                parts[i] = sorted[i][2] .. " " .. FormatRate(sorted[i][3])
            end
            local text = "|cffffd100" .. kind.label .. ":|r " .. table.concat(parts, ", ")
            if #sorted > 3 then text = text .. ", ..." end
            out = out or {}
            out[#out + 1] = text
        end
    end
    return out
end

local function BuildTooltipLines(lootData, npcID)
    local extraLoot = BuildExtraLootLines(npcID)
    if (not lootData or #lootData == 0) and not extraLoot then return nil end
    lootData = lootData or {}
    local items = {}
    local seen = {}
    local minQ = LootCodexSettings.minQuality or 0
    local hideCompleted = LootCodexSettings.tooltipDropsQuestOnly
    local pinQuest = LootCodexSettings.tooltipPinQuestItems
    local whModes = GetCurrentLootModes()  -- hoist: call once, not per-item
    local questLookup = {}
    local questNeeded = {}  -- [itemID] = true: needed for an active quest (pinned to the top)
    for i = 1, #lootData do
        local e = lootData[i]
        local modeRate, modeVisible = GetItemModeRate(e, whModes)
        if modeVisible and not seen[e[1]] then
            local qStatus = (hideCompleted or pinQuest) and GetQuestItemStatusFast(e[1], questLookup)
            local pinned = pinQuest and qStatus == "needed"
            local dominated = hideCompleted and (qStatus == "done" or qStatus == "available")
            if pinned or (not dominated and (modeRate < 0 or modeRate >= LootCodexSettings.minDropRate) and Src.PassesQuality(e[1], e[4], minQ)) then
                -- Replace overall rate with mode-specific rate for display
                seen[e[1]] = true
                items[#items + 1] = modeRate == e[3] and e or {e[1], e[2], modeRate, e[4], e[5], e[6], e[7]}
                if pinned then questNeeded[e[1]] = true end
            end
        end
    end
    if #items == 0 and not extraLoot then return nil end
    local numPinned = 0
    for _ in pairs(questNeeded) do numPinned = numPinned + 1 end
    table.sort(items, function(a, b)
        local qa, qb = questNeeded[a[1]] or false, questNeeded[b[1]] or false
        if qa ~= qb then return qa end
        return a[3] > b[3]
    end)
    local lines = {}
    lines.extraLoot = extraLoot
    local show = math.min(#items, math.max(5, numPinned))
    for i = 1, show do
        local itemID, itemName, dropRate, quality = items[i][1], items[i][2], items[i][3], items[i][4]
        local r, g, b = GetQualityColor(quality)
        local rateStr = FormatRate(dropRate)
        local texture
        if C_Item and C_Item.GetItemIconByID then
            texture = C_Item.GetItemIconByID(itemID)
        end
        if not texture then
            local _, _, _, _, _, _, _, _, _, tex = GetItemInfo(itemID)
            texture = tex
        end
        local stackPrefix = FormatStack(items[i])
        local label = stackPrefix .. itemName .. GetProfessionTag(itemID)
        local qStatus = GetQuestItemStatusFast(itemID, questLookup)
        if qStatus == "needed" then
            label = label .. " (quest)"
        end
        if texture then
            label = "|T" .. texture .. ":14|t " .. label
        end
        lines[#lines + 1] = {label, rateStr, r, g, b}
    end
    if #items > show then
        lines.extra = #items - show
        lines.fullDrops = items
    end
    -- Average money drop
    if LootCodexSettings.showMoney and npcID then
        if LootCodexDB_Names and LootCodexDB_Names[npcID] then
            local avgMoney = LootCodexDB_Names[npcID][3]
            if avgMoney and avgMoney > 0 then
                lines.moneyLine = FormatPrice(avgMoney)
            end
        end
    end
    -- Find most valuable drops (requires AH addon)
    if LootCodexSettings.showTooltipValue and IsAHAddonAvailable() then
        local priced = {}
        for i = 1, #items do
            local price = GetAuctionPrice(items[i][1])
            if price > 0 then
                priced[#priced + 1] = {entry = items[i], price = price}
            end
        end
        if #priced > 0 then
            table.sort(priced, function(a, b) return a.price > b.price end)
            local maxValue = LootCodexSettings.tooltipValueItems or 3
            lines.valueLines = {}
            for i = 1, math.min(#priced, maxValue) do
                local entry = priced[i].entry
                local itemID, itemName, dropRate, quality = entry[1], entry[2], entry[3], entry[4]
                local r, g, b = GetQualityColor(quality)
                local texture
                if C_Item and C_Item.GetItemIconByID then
                    texture = C_Item.GetItemIconByID(itemID)
                end
                if not texture then
                    local _, _, _, _, _, _, _, _, _, tex = GetItemInfo(itemID)
                    texture = tex
                end
                local stackPrefix = FormatStack(entry)
                local label = stackPrefix .. itemName .. GetProfessionTag(itemID)
                if texture then
                    label = "|T" .. texture .. ":14|t " .. label
                end
                local rateStr = FormatRate(dropRate)
                lines.valueLines[#lines.valueLines + 1] = {label, FormatPrice(priced[i].price), r, g, b, rateStr}
            end
        end
    end
    -- Profit probability thresholds (use all items, unfiltered)
    if LootCodexSettings.showTooltipProfit then
        local avgMoney = 0
        if npcID and LootCodexDB_Names and LootCodexDB_Names[npcID] then
            avgMoney = LootCodexDB_Names[npcID][3] or 0
        end
        local allItems = {}
        local seenProfit = {}
        for i = 1, #lootData do
            local e = lootData[i]
            local modeRate, modeVisible = GetItemModeRate(e, whModes)
            if modeVisible and not seenProfit[e[1]] then
                seenProfit[e[1]] = true
                allItems[#allItems + 1] = modeRate == e[3] and e or {e[1], e[2], modeRate, e[4], e[5], e[6], e[7]}
            end
        end
        -- skinning (skinners) / pickpocketing (rogues) add to the value of the kill
        local extraKey = ""
        if npcID then
            for _, kind in ipairs(EXTRA_LOOT) do
                local list = not kind.currency and GetExtraLoot(kind, npcID)    -- currency has no price
                if list then
                    local source = kind.db == "LootCodexDB_Skinning" and "skin" or "pick"
                    extraKey = extraKey .. source
                    for _, e in ipairs(list) do
                        allItems[#allItems + 1] = {e[1], e[2], e[3], e[4], nil, nil, e[7], source = source}
                    end
                end
            end
        end
        local _, _, difficultyID = GetInstanceInfo()
        local cacheKey = npcID and (npcID .. ":" .. (difficultyID or 0) .. ":" .. extraKey .. ":"
            .. table.concat(LootCodexSettings.profitThresholds, ","))
        local thresholds = CalcProfitThresholds(allItems, avgMoney, cacheKey)
        if thresholds then
            lines.profitLines = thresholds
        end
    end
    return lines
end

-- Track this tooltip's lifecycle, not its line count. Other addons append lines too.
local appended = false
do
    -- Keep one snapshot so moving off the unit to type /lc more is safe.
    -- The target window normally applies different world-drop and quest filters.
    local lastKey, lastDrops
    function Src.RememberDrops(key, drops)
        lastKey, lastDrops = key, drops
    end

    function Src.OpenMoreDrops()
        if not lastDrops then
            print(PREFIX .. "Hover over a creature or object with more drops first.")
            return
        end
        local name = type(lastKey) == "number" and Src.NpcName(lastKey) or lastKey
        local progress, lookup = {}, {}
        for _, item in ipairs(lastDrops) do
            local status, have, needed = GetQuestItemStatusFast(item[1], lookup)
            if status == "needed" then progress[item[1]] = {have, needed} end
        end
        titleText:SetText("Loot Table")
        subtitleText:SetText(name)
        filterText:SetText(string.format("All %d tooltip drops", #lastDrops))
        Src.DrawLootRows(lastDrops, progress)
        frame:Show()
        frame:Raise()
    end

    lcTooltipFrame:RegisterEvent("MODIFIER_STATE_CHANGED")
    lcTooltipFrame:SetScript("OnEvent", function(_, _, key, down)
        if IsSecret(key) or IsSecret(down) then return end
        if down ~= 1 or (key ~= "LALT" and key ~= "RALT") then return end
        if appended and GameTooltip:IsShown() and lcCachedLines and lcCachedLines.fullDrops
            and lastDrops == lcCachedLines.fullDrops and LootCodexSettings.showTooltipDrops then
            Src.OpenMoreDrops()
        end
    end)
end
do
local elapsedSinceCheck, expires = 0, 0
local function ResetLootTooltip()
    appended = false
    -- Try on the first frame for tooltips that lack a unit post-call.
    elapsedSinceCheck = 0.1
    lcTooltipFrame:Show()
end
GameTooltip:HookScript("OnHide", function()
    lcCachedNpc, lcCachedLines = nil, nil
    ResetLootTooltip()
end)
GameTooltip:HookScript("OnTooltipCleared", ResetLootTooltip)

local function AppendLoot(buildingUnit, guid)
    if not LootCodexSettings or not LootCodexSettings.showTooltip then return end
    if appended then return end
    -- Skip when NPC interaction frames are open to avoid interfering with Blizzard UI setup
    if (QuestFrame and QuestFrame:IsShown())
        or (GossipFrame and GossipFrame:IsShown())
        or (MerchantFrame and MerchantFrame:IsShown())
        or (TrainerFrame and TrainerFrame:IsShown())
        or (TaxiFrame and TaxiFrame:IsShown())
        or (BankFrame and BankFrame:IsShown())
        or (GuildRegistrarFrame and GuildRegistrarFrame:IsShown())
        or (PetitionFrame and PetitionFrame:IsShown())
        or (TabardFrame and TabardFrame:IsShown()) then
        return
    end

    local cacheKey = nil
    local lootData = nil

    if not buildingUnit and GameTooltip.GetItem then
        local link = select(2, GameTooltip:GetItem())
        if IsSecret(link) or link then return end
    end
    -- Target frames can rebuild the tooltip before mouseover has been updated.
    if IsSecret(guid) then return end
    if not guid then
        local unit
        if GameTooltip.GetUnit then unit = select(2, GameTooltip:GetUnit()) end
        if IsSecret(unit) then return end
        unit = unit or "mouseover"
        local exists = UnitExists(unit)
        if IsSecret(exists) then return end
        if exists then
            local player = UnitIsPlayer(unit)
            if IsSecret(player) or player then return end
            guid = UnitGUID(unit)
            if IsSecret(guid) or not guid then return end
        elseif buildingUnit then
            return
        end
    end
    if guid then
        local unitType, _, _, _, _, idStr = strsplit("-", guid)
        local entryID = tonumber(idStr)
        if not entryID then return end

        if unitType == "Creature" or unitType == "Vehicle" then
            if not LootCodexDB then return end
            cacheKey = entryID
            lootData = LootCodexDB[entryID]
        elseif unitType == "GameObject" then
            if not LootCodexDB_ObjectIDs or not LootCodexDB_Objects then return end
            local objName = LootCodexDB_ObjectIDs[entryID]
            if not objName then return end
            cacheKey = objName
            lootData = LootCodexDB_Objects[objName]
        else
            return
        end
    -- Path B: Name-based fallback for objects (if they don't create mouseover units)
    elseif LootCodexDB_Objects then
        local ttName = GameTooltipTextLeft1 and GameTooltipTextLeft1:GetText()
        if IsSecret(ttName) or not ttName or ttName == "" then return end
        lootData = LootCodexDB_Objects[ttName]
        if not lootData then return end
        cacheKey = ttName
    else
        return
    end

    -- Cache the formatted lines to avoid re-sorting every frame
    local now = GetTime()
    if lcCachedNpc ~= cacheKey or now >= expires then
        expires = now + 0.5
        lcCachedNpc = cacheKey
        lcCachedLines = nil
        lcCachedLines = BuildTooltipLines(lootData, type(cacheKey) == "number" and cacheKey or nil)
    end

    if not lcCachedLines then return end

    local showDrops = LootCodexSettings.showTooltipDrops and #lcCachedLines > 0
    local showValue = lcCachedLines.valueLines
    local showMoney = lcCachedLines.moneyLine
    local showProfit = lcCachedLines.profitLines
    local showExtra = lcCachedLines.extraLoot

    if not showDrops and not showValue and not showMoney and not showProfit and not showExtra then return end

    appended = true
    lcTooltipFrame:Hide()
    GameTooltip:AddLine(" ")
    if showMoney then
        GameTooltip:AddDoubleLine("Avg money:", lcCachedLines.moneyLine, 1, 0.82, 0, 1, 0.82, 0)
    end
    if showDrops then
        for _, line in ipairs(lcCachedLines) do
            GameTooltip:AddDoubleLine(line[1], line[2], line[3], line[4], line[5], line[3], line[4], line[5])
        end
        if lcCachedLines.extra then
            Src.RememberDrops(lcCachedNpc, lcCachedLines.fullDrops)
            local suffix = "  |cffffd100Tap Alt to view all|r"
            GameTooltip:AddLine("  ...and " .. lcCachedLines.extra .. " more" .. suffix, 0.5, 0.5, 0.5)
        end
    end
    if showExtra then
        for _, text in ipairs(showExtra) do
            GameTooltip:AddLine(text, 0.8, 0.8, 0.8, true)
        end
    end
    if showValue then
        GameTooltip:AddLine("Best value:", 1, 0.82, 0)
        for _, vl in ipairs(lcCachedLines.valueLines) do
            GameTooltip:AddDoubleLine(vl[1] .. "  " .. vl[6], vl[2], vl[3], vl[4], vl[5], 1, 0.82, 0)
        end
    end
    if showProfit then
        GameTooltip:AddLine("Profit chance:", 1, 0.82, 0)
        for _, pl in ipairs(lcCachedLines.profitLines) do
            GameTooltip:AddDoubleLine(
                pl.pct .. "%",
                ">= " .. FormatPrice(pl.price),
                1, 1, 1,
                1, 0.82, 0
            )
        end
    end
    -- During construction the client handles layout and visibility itself.
    if not buildingUnit then GameTooltip:Show() end
end

local function UnitTooltip(tip, data)
    if IsSecret(tip) or tip ~= GameTooltip or IsSecret(data) then return end
    AppendLoot(true, data and data.guid)
end
if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall
    and Enum and Enum.TooltipDataType and Enum.TooltipDataType.Unit then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Unit, UnitTooltip)
elseif GameTooltip.HasScript and GameTooltip:HasScript("OnTooltipSetUnit") then
    GameTooltip:HookScript("OnTooltipSetUnit", function(tip) UnitTooltip(tip) end)
end

-- Objects and older clients can still need the polling path.
lcTooltipFrame:SetScript("OnUpdate", function(_, elapsed)
    elapsedSinceCheck = elapsedSinceCheck + elapsed
    if elapsedSinceCheck < 0.1 then return end
    elapsedSinceCheck = 0
    if GameTooltip:IsShown() then AppendLoot(false) end
end)
end

-- ============================================================
-- Shared with LootCodex_Farm.lua (addon namespace)
-- ============================================================
do
    local _, ns = ...
    ns.Src = Src
    Src.ns = ns
    ns.PREFIX = PREFIX
    ns.FormatRate = FormatRate
    ns.GetAuctionPrice = GetAuctionPrice
    ns.IsAHAddonAvailable = IsAHAddonAvailable
    ns.GetAHAddonName = GetAHAddonName
    ns.EXTRA_LOOT = EXTRA_LOOT
    ns.GetExtraLoot = GetExtraLoot
    ns.GetQualityColor = GetQualityColor
    ns.OpenSettings = function() Settings.OpenToCategory(optionsCategory:GetID()) end
end
