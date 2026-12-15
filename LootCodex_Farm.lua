-- LootCodex Farm Finder: NPCs ranked by the value of their loot
-- Needs LootCodexDB_NpcInfo / LootCodexDB_SellPrice (Forever data); works without them, minus
-- the level / type / dungeon filters.

local _, NS = ...
if not NS.Src then NS.farmError = "LootCodex.lua did not finish loading" return end
if not LootCodexDB then NS.farmError = "no loot database" return end

-- The whole window is built inside pcall: a load error is reported by /lc farm instead of
-- silently leaving the command without a window.
local ok, err = pcall(function()

local Src = NS.Src
local GetItemInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo

local FARM_WIDTH = 800
local FARM_HEIGHT = 540
local ROW_HEIGHT = 28
local MAX_ROWS = 300
local AH_CUT = 0.05
local CACHE_SECONDS = 120            -- AH prices change: recompute after this
local ELITE_PACE = 0.4               -- an elite takes ~2.5x as long as a normal NPC


local RANK_NAMES = {[0] = "Normal", [1] = "Elite", [2] = "Rare", [3] = "Boss"}
local RANK_COLORS = {
    [0] = {1, 1, 1},
    [1] = {1, 0.82, 0},
    [2] = {0.7, 0.75, 1},
    [3] = {1, 0.5, 0.25},
}

-- Luck: a drop counts in "Avg / kill" and "Per hour" only when the chance to get it at least
-- once in an hour of farming is this high (0 = every drop, the long-run average)
local LUCK_LEVELS = {
    {0,    "All drops",  "Every drop: long-run average."},
    {0.25, "Lucky",      "Drops you get 1 hour in 4."},
    {0.63, "Balanced",   "Drops you get most hours."},
    {0.95, "Safe",       "Drops you get almost every hour."},
}

local DEFAULTS = {
    sort = "hour",        -- hour / ev / chance / best
    kph = 60,             -- kills per hour of normal NPCs (elites: x ELITE_PACE)
    price = "ah",         -- ah = max(AH - 5 %, vendor), vendor = vendor price only
    big = 1,              -- "valuable drop" threshold in gold
    luck = 0.63,          -- see LUCK_LEVELS
    rank0 = true, rank1 = true, rank2 = false, rank3 = false,
    world = true, dungeon = false,
    spawns = true,        -- hide NPCs with fewer than 3 known spawn points
    myZone = false,
    solo = false,         -- only NPCs you can kill alone (see SoloOK)
    favOnly = false,      -- only favorite NPCs
    maxAge = 7,           -- AH prices older than this (days) are not used; 0 = any age
    mode = "npcs",        -- npcs / spots
    -- de (disenchant value) defaults to "is the character an enchanter", see InitFarmSettings
}
local AGE_STEPS = {3, 7, 14, 0}
local SPOT_CELL = 12                 -- spot grid: map units (0-100) per cell

-- Disenchanting (classic): {min level, max level, {percent, min count, max count, material}, ...}
local DUST = {strange = 10940, soul = 11083, vision = 11137, dream = 11176, illusion = 16204}
local DE_UNCOMMON = {   -- armor; weapons swap the dust and essence chances
    {5, 15,  {80, 1, 2, DUST.strange}, {20, 1, 2, 10938}},
    {16, 20, {75, 2, 3, DUST.strange}, {20, 1, 2, 10939}, {5, 1, 1, 10978}},
    {21, 25, {75, 4, 6, DUST.strange}, {15, 1, 2, 10998}, {10, 1, 1, 10978}},
    {26, 30, {75, 1, 2, DUST.soul},    {20, 1, 2, 11082}, {5, 1, 1, 11084}},
    {31, 35, {75, 2, 5, DUST.soul},    {20, 1, 2, 11134}, {5, 1, 1, 11138}},
    {36, 40, {75, 1, 2, DUST.vision},  {20, 1, 2, 11135}, {5, 1, 1, 11139}},
    {41, 45, {75, 2, 5, DUST.vision},  {20, 1, 2, 11174}, {5, 1, 1, 11177}},
    {46, 50, {75, 1, 2, DUST.dream},   {20, 1, 2, 11175}, {5, 1, 1, 11178}},
    {51, 55, {75, 2, 5, DUST.dream},   {20, 1, 2, 16202}, {5, 1, 1, 14343}},
    {56, 60, {75, 1, 2, DUST.illusion},{20, 1, 2, 16203}, {5, 1, 1, 14344}},
    {61, 65, {75, 2, 5, DUST.illusion},{20, 2, 3, 16203}, {5, 1, 1, 14344}},
}
local DE_RARE = {
    {11, 25, {100, 1, 1, 10978}}, {26, 30, {100, 1, 1, 11084}}, {31, 35, {100, 1, 1, 11138}},
    {36, 40, {100, 1, 1, 11139}}, {41, 45, {100, 1, 1, 11177}}, {46, 50, {100, 1, 1, 11178}},
    {51, 55, {100, 1, 1, 14343}}, {56, 65, {99.5, 1, 1, 14344}, {0.5, 1, 1, 20725}},
}
local DE_EPIC = {
    {40, 45, {100, 2, 4, 11177}}, {46, 50, {100, 2, 4, 11178}}, {51, 55, {100, 2, 4, 14343}},
    {56, 60, {100, 1, 1, 20725}}, {61, 80, {100, 1, 2, 20725}},
}

local F           -- LootCodexSettings.farm
local searchText = ""

local function IsEnchanter()
    if GetProfessions and GetProfessionInfo then
        local first, second = GetProfessions()
        for _, index in pairs({first, second}) do
            if select(7, GetProfessionInfo(index)) == 333 then return true end
        end
    end
    local name = "Enchanting"
    if C_Spell and C_Spell.GetSpellName then
        name = C_Spell.GetSpellName(7411) or name
    elseif GetSpellInfo then
        name = GetSpellInfo(7411) or name
    end
    if GetNumSkillLines and GetSkillLineInfo then
        for i = 1, GetNumSkillLines() do
            local skill, isHeader = GetSkillLineInfo(i)
            if not isHeader and (skill == name or skill == "Enchanting") then return true end
        end
    end
    return false
end

local function InitFarmSettings()
    if type(LootCodexSettings.farm) ~= "table" then LootCodexSettings.farm = {} end
    F = LootCodexSettings.farm
    for k, v in pairs(DEFAULTS) do
        if type(F[k]) ~= type(v) then F[k] = v end
    end
    if type(F.favs) ~= "table" then F.favs = {} end
    if F.de == nil then
        local ok, ench = pcall(IsEnchanter)
        F.de = ok and ench or false
    end
    if not F.levelSet then
        local lvl = UnitLevel("player") or 1
        F.minLvl, F.maxLvl, F.levelSet = math.max(1, lvl - 5), lvl + 3, true
    end
end

-- ============================================================
-- Values
-- ============================================================

local valueCache, valueSrc, metrics, cacheSig, cacheTime = {}, {}, {}, nil, 0

local function UsesAH()
    return F.price == "ah" and NS.IsAHAddonAvailable()
end

local function VendorPrice(itemID)
    if LootCodexDB_SellPrice then return LootCodexDB_SellPrice[itemID] or 0 end
    return select(11, GetItemInfo(itemID)) or 0
end

-- Days since Auctionator last saw the item (nil: never / more than 21 days; false: no age data)
local function AuctionAge(itemID)
    local api = Auctionator and Auctionator.API and Auctionator.API.v1
    if not (api and api.GetAuctionAgeByItemID) then return false end
    local ok, age = pcall(api.GetAuctionAgeByItemID, "LootCodex", itemID)
    if not ok then return false end
    return age
end

-- AH price minus the AH cut, 0 when there is none or it is older than the age limit
local function AHValue(itemID)
    if not UsesAH() then return 0 end
    local price = NS.GetAuctionPrice(itemID) or 0
    if price <= 0 then return 0 end
    if (F.maxAge or 0) > 0 then
        local age = AuctionAge(itemID)
        if age ~= false and (age == nil or age > F.maxAge) then return 0, true end   -- too old
    end
    return price * (1 - AH_CUT)
end

local function MatValue(itemID)
    return math.max(AHValue(itemID), VendorPrice(itemID))
end

-- Value of disenchanting an item (needs its level / class from LootCodexDB_ItemLevel)
local function DEValue(itemID, quality)
    local il = LootCodexDB_ItemLevel and LootCodexDB_ItemLevel[itemID]
    if not il then return 0 end
    local level, class = il[1], il[2]
    local tbl = quality == 2 and DE_UNCOMMON or quality == 3 and DE_RARE or quality == 4 and DE_EPIC
    if not tbl then return 0 end
    for _, row in ipairs(tbl) do
        if level >= row[1] and level <= row[2] then
            local v = 0
            for i = 3, #row do
                local pct = row[i][1]
                if quality == 2 and class == 2 and i <= 4 then
                    pct = row[i == 3 and 4 or 3][1]          -- weapon: dust / essence chances swapped
                end
                v = v + pct / 100 * (row[i][2] + row[i][3]) / 2 * MatValue(row[i][4])
            end
            return v
        end
    end
    return 0
end

local function ItemQuality(itemID)
    local idx = LootCodexDB_ItemIndex and LootCodexDB_ItemIndex[itemID]
    return idx and idx[2]
end

-- Value of one item: the highest of vendor price, AH price (minus the cut, if not too old) and
-- disenchanting (when enabled); valueSrc[itemID] = "ah" / "vendor" / "de" / "old" (AH too old)
local function UnitValue(itemID)
    local v = valueCache[itemID]
    if v then return v end
    local vendor = VendorPrice(itemID)
    local ah, old = AHValue(itemID)
    local de = (F.de and UsesAH()) and DEValue(itemID, ItemQuality(itemID)) or 0
    v = math.max(ah, vendor, de)
    valueSrc[itemID] = (v <= 0 and "") or (v == ah and "ah") or (v == de and "de")
        or (old and "old") or "vendor"
    valueCache[itemID] = v
    return v
end

local function EntryValue(e)
    local unit = UnitValue(e[1])
    local st = e[7]
    return st and unit * (st[1] + st[2]) / 2 or unit
end

-- Loot lists of an NPC that count for the player: drops + pickpocketing (rogues) / skinning (skinners)
local function LootLists(npcID)
    local lists = {}
    if LootCodexDB[npcID] then lists[1] = {list = LootCodexDB[npcID]} end
    for _, kind in ipairs(NS.EXTRA_LOOT) do
        if not kind.currency then
            local list = NS.GetExtraLoot(kind, npcID)
            if list then lists[#lists + 1] = {list = list, label = kind.label} end
        end
    end
    return lists
end

-- Kills per hour for an NPC: normal = the setting, elite = slower; rares / bosses have
-- long respawns, so they get no hourly value
local function KillsPerHour(info)
    local rank = info and info[3] or 0
    if rank >= 2 then return 0 end
    return (F.kph or 0) * (rank == 1 and ELITE_PACE or 1)
end

-- Lowest drop rate (0-1) that counts at the luck setting: P(at least one in an hour) >= luck
local function MinCountedRate(info)
    local luck = F.luck or 0
    if luck <= 0 then return 0 end
    local kills = math.max(1, KillsPerHour(info))   -- rares / bosses: about one kill per hour
    return 1 - (1 - luck) ^ (1 / kills)
end

local function Compute(npcID)
    local names = LootCodexDB_Names and LootCodexDB_Names[npcID]
    local info = LootCodexDB_NpcInfo and LootCodexDB_NpcInfo[npcID]
    local m = {money = names and names[3] or 0, items = 0, extra = 0, best = 0, chance = 0, skipped = 0}
    m.pMin = MinCountedRate(info) - 1e-9
    local bigCopper = (F.big or 0) * 10000
    local none = 1
    for _, l in ipairs(LootLists(npcID)) do
        for _, e in ipairs(l.list) do
            local p = (e[3] or 0) / 100
            if p > 1 then p = 1 end
            if p > 0 then
                local v = EntryValue(e)
                if v > 0 then
                    local avg = p * v
                    if p < m.pMin then
                        m.skipped = m.skipped + avg                 -- too rare for the luck setting
                    else
                        if l.label then m.extra = m.extra + avg else m.items = m.items + avg end
                        -- top drop: the counted item that brings the most per kill
                        if avg > m.best then m.best, m.bestEntry = avg, e end
                    end
                    if v >= bigCopper then none = none * (1 - p) end
                end
            end
        end
    end
    m.chance = 1 - none
    m.ev = m.money + m.items + m.extra
    return m
end

local function GetMetrics(npcID)
    local m = metrics[npcID]
    if not m then
        m = Compute(npcID)
        metrics[npcID] = m
    end
    return m
end

local function CheckCache()
    local parts = {F.price, tostring(F.big), tostring(UsesAH()), tostring(F.luck), tostring(F.kph),
        tostring(F.de), tostring(F.maxAge)}
    for _, kind in ipairs(NS.EXTRA_LOOT) do       -- skinning / pickpocketing on or off for this character
        parts[#parts + 1] = tostring(LootCodexSettings[kind.setting] and kind.available() and true or false)
    end
    local sig = table.concat(parts, ":")
    if sig ~= cacheSig or GetTime() - cacheTime > CACHE_SECONDS then
        wipe(valueCache)
        wipe(valueSrc)
        wipe(metrics)
        cacheSig, cacheTime = sig, GetTime()
    end
end

-- ============================================================
-- Formatting
-- ============================================================

local function ShortPrice(copper)
    copper = math.floor((copper or 0) + 0.5)
    if copper <= 0 then return "|cff666666-|r" end
    local g, s, c = math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100
    if g > 0 then
        return string.format("|cffffd700%dg|r |cffc7c7cf%02ds|r", g, s)
    elseif s > 0 then
        return string.format("|cffc7c7cf%ds|r |cffeda55f%02dc|r", s, c)
    end
    return string.format("|cffeda55f%dc|r", c)
end

local function FormatChance(p)
    if p <= 0 then return "|cff666666-|r" end
    local pct = p * 100
    if pct >= 10 then return string.format("%.0f%%", pct) end
    if pct >= 0.1 then return string.format("%.1f%%", pct) end
    return "<0.1%"
end

local function BigLabel()
    local g = F.big or 0
    return (g == math.floor(g) and tostring(g) or string.format("%.2f", g):gsub("0+$", "")) .. "g"
end

local function LevelText(info)
    if not info or info[1] == 0 then return "?" end
    return info[1] == info[2] and tostring(info[1]) or (info[1] .. "-" .. info[2])
end

-- Level colored like quests: grey / green / yellow / orange / red relative to the player
local function LevelColor(level)
    if level and level > 0 and GetQuestDifficultyColor then
        local ok, c = pcall(GetQuestDifficultyColor, level)
        if ok and type(c) == "table" and c.r then return c.r, c.g, c.b end
    end
    if not level or level == 0 then return 0.6, 0.6, 0.6 end
    local d = level - (UnitLevel("player") or 1)
    if d >= 5 then return 1, 0.1, 0.1 elseif d >= 3 then return 1, 0.5, 0.25
    elseif d >= -2 then return 1, 1, 0 elseif d >= -8 then return 0.25, 0.75, 0.25 end
    return 0.5, 0.5, 0.5
end

-- ============================================================
-- Filtering
-- ============================================================

local list = {}
local playerSide

-- The player's map and its parents up to the zone (a cave / dungeon map counts with its zone);
-- never the continent
local myMaps = {}
local function PlayerMapIDs()
    local maps = {}
    local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    while map do
        local info = C_Map.GetMapInfo and C_Map.GetMapInfo(map)
        if info and info.mapType and info.mapType <= 2 then break end   -- continent / world
        maps[map] = true
        if not info or info.mapType == 3 then break end                 -- zone reached
        map = info.parentMapID ~= 0 and info.parentMapID or nil
    end
    return maps
end

-- In my zone: has known spawn points on my map; NPCs without spawn data by their zone name
local function InMyZone(npcID, zoneText, zoneName, maps)
    local spawns = LootCodexDB_Spawns and LootCodexDB_Spawns[npcID]
    if spawns and next(maps) then
        for _, s in ipairs(spawns) do
            if maps[s[1]] then return true end
        end
        return false
    end
    return zoneName ~= "" and string.find(zoneText, zoneName, 1, true) ~= nil
end

-- Solo: up to 2 levels above you; elites only 3+ levels below you; bosses only 10+ below
local function SoloOK(info, plvl)
    local rank, hi = info[3], info[2]
    if hi == 0 then return false end
    if rank == 3 then return hi <= plvl - 10 end
    if rank == 1 then return hi <= plvl - 3 end
    return hi <= plvl + 2
end

local function Passes(npcID, info, zoneName, maps, search, level, ranks)
    local names = LootCodexDB_Names and LootCodexDB_Names[npcID]
    local zone = names and names[2] or ""
    if F.favOnly and not F.favs[npcID] then return false end
    if info then
        if F.solo and not SoloOK(info, level) then return false end
        if not ranks[info[3]] then return false end
        if info[1] > 0 then
            if F.minLvl and info[2] < F.minLvl then return false end
            if F.maxLvl and info[1] > F.maxLvl then return false end
        elseif F.minLvl or F.maxLvl then
            return false
        end
        local dungeon = bit.band(info[4], 1) ~= 0
        if dungeon and not F.dungeon then return false end
        if not dungeon and not F.world then return false end
        if playerSide == 1 and bit.band(info[4], 2) ~= 0 then return false end
        if playerSide == 2 and bit.band(info[4], 4) ~= 0 then return false end
        if F.spawns and info[5] < 3 and not dungeon then return false end
    end
    if F.myZone and not InMyZone(npcID, zone, zoneName, maps) then return false end
    if search ~= "" then
        local n = names and strlower(names[1]) or ""
        if not string.find(n, search, 1, true) and not string.find(strlower(zone), search, 1, true) then
            return false
        end
    end
    return true
end

-- ============================================================
-- Gold per hour
-- ============================================================

-- Forever restricts the combat log. Keep using the saved manual KPH setting.
local SORT_KEYS = {
    hour = function(m) return m.hour end,
    ev = function(m) return m.ev end,
    chance = function(m) return m.chance end,
    best = function(m) return m.best end,
}

local function BuildList()
    CheckCache()
    wipe(list)
    local faction = UnitFactionGroup and UnitFactionGroup("player")
    playerSide = faction == "Alliance" and 1 or faction == "Horde" and 2 or 0
    local zoneName = F.myZone and (GetZoneText and GetZoneText() or "") or ""
    local maps = F.myZone and PlayerMapIDs() or {}
    myMaps = maps
    local search = strlower(strtrim(searchText or ""))
    local infoDB = LootCodexDB_NpcInfo
    local source = infoDB or LootCodexDB
    local ranks = {[0]=F.rank0, F.rank1, F.rank2, F.rank3}
    local level = UnitLevel("player") or 1
    for npcID in pairs(source) do
        local info = infoDB and infoDB[npcID]
        if Passes(npcID, info, zoneName, maps, search, level, ranks) then
            local m = GetMetrics(npcID)
            if m.ev > 0 then
                m.hour = m.ev * KillsPerHour(info)
                list[#list + 1] = npcID
            end
        end
    end
    local key = SORT_KEYS[F.sort] or SORT_KEYS.ev
    table.sort(list, function(a, b)
        local ma, mb = metrics[a], metrics[b]
        local ka, kb = key(ma), key(mb)
        if ka ~= kb then return ka > kb end
        if ma.ev ~= mb.ev then return ma.ev > mb.ev end
        return a < b
    end)
end

-- ============================================================
-- Spots: NPCs grouped by where they spawn
-- ============================================================
-- Every known spawn point of a listed NPC goes into a SPOT_CELL x SPOT_CELL cell of its map.
-- An NPC's weight in a cell = its spawns there (known spawns spread over its sampled points).
-- Spot per hour = sum(weight x avg per kill) / sum(weight x hours per kill): you kill what is there.

local spots = {}

local function BuildSpots()
    wipe(spots)
    local cells = {}
    local infoDB = LootCodexDB_NpcInfo
    for _, npcID in ipairs(list) do
        local info = infoDB and infoDB[npcID]
        local sp = LootCodexDB_Spawns and LootCodexDB_Spawns[npcID]
        local kph = KillsPerHour(info)
        if sp and kph > 0 then
            local sampled = 0
            for _, mp in ipairs(sp) do sampled = sampled + math.floor((#mp - 1) / 2) end
            if sampled > 0 then
                local w = math.max(info and info[5] or sampled, 1) / sampled
                local onlyMine = F.myZone and next(myMaps) ~= nil
                for _, mp in ipairs(sp) do
                    if not onlyMine or myMaps[mp[1]] then        -- My zone: only cells on my map
                        for i = 2, #mp - 1, 2 do
                            local x, y = mp[i], mp[i + 1]
                            local cx, cy = math.floor(x / SPOT_CELL), math.floor(y / SPOT_CELL)
                            local k = mp[1] .. ":" .. cx .. ":" .. cy
                            local c = cells[k]
                            if not c then
                                c = {map = mp[1], cx = cx, cy = cy, sx = 0, sy = 0, n = 0, w = {}}
                                cells[k] = c
                            end
                            c.sx, c.sy, c.n = c.sx + x, c.sy + y, c.n + 1
                            c.w[npcID] = (c.w[npcID] or 0) + w
                        end
                    end
                end
            end
        end
    end
    local all = {}
    for _, c in pairs(cells) do
        local sw, sev, stime, sch = 0, 0, 0, 0
        local members = {}
        local lo, hi
        for npcID, w in pairs(c.w) do
            local m = metrics[npcID]
            local info = infoDB and infoDB[npcID]
            sw = sw + w
            sev = sev + w * m.ev
            stime = stime + w / KillsPerHour(info)
            sch = sch + w * m.chance
            members[#members + 1] = {npcID = npcID, w = w}
            if info and info[1] > 0 then
                lo = math.min(lo or info[1], info[1])
                hi = math.max(hi or info[2], info[2])
            end
        end
        if sw >= (F.spawns and 3 or 1) then
            table.sort(members, function(a, b)
                return a.w * metrics[a.npcID].ev > b.w * metrics[b.npcID].ev
            end)
            local top = metrics[members[1].npcID]
            all[#all + 1] = {
                map = c.map, cx = c.cx, cy = c.cy, x = c.sx / c.n, y = c.sy / c.n,
                members = members, spawns = sw, lo = lo or 0, hi = hi or 0,
                ev = sev / sw, hour = sev / stime, chance = sch / sw,
                best = top.best, bestEntry = top.bestEntry,
            }
        end
    end
    local key = SORT_KEYS[F.sort] or SORT_KEYS.ev
    table.sort(all, function(a, b)
        local ka, kb = key(a), key(b)
        if ka ~= kb then return ka > kb end
        return a.hour > b.hour
    end)
    -- one spot per camp: skip a cell next to a better one that is already listed
    local taken = {}
    for _, sp in ipairs(all) do
        local near = false
        for dx = -1, 1 do
            for dy = -1, 1 do
                if taken[sp.map .. ":" .. (sp.cx + dx) .. ":" .. (sp.cy + dy)] then near = true end
            end
        end
        if not near then
            taken[sp.map .. ":" .. sp.cx .. ":" .. sp.cy] = true
            spots[#spots + 1] = sp
        end
    end
end

local mapNames = {}
local function MapName(map)
    if mapNames[map] == nil then
        local info = C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(map)
        mapNames[map] = info and info.name or ("Map " .. map)
    end
    return mapNames[map]
end

-- ============================================================
-- Frame
-- ============================================================

local farm = CreateFrame("Frame", "LootCodexFarmFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate")
farm:SetSize(FARM_WIDTH, FARM_HEIGHT)
farm:SetPoint("CENTER")
farm:SetMovable(true)
farm:EnableMouse(true)
farm:RegisterForDrag("LeftButton")
farm:SetScript("OnDragStart", farm.StartMoving)
farm:SetScript("OnDragStop", farm.StopMovingOrSizing)
farm:SetClampedToScreen(true)
farm:SetFrameStrata("HIGH")          -- below the loot table (DIALOG) that a row click opens
farm:Hide()
farm:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
    tile = true, tileSize = 32, edgeSize = 32,
    insets = {left = 11, right = 12, top = 12, bottom = 11},
})
farm:SetBackdropColor(0, 0, 0, 0.9)
tinsert(UISpecialFrames, "LootCodexFarmFrame")

local title = farm:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
title:SetPoint("TOP", 0, -18)
title:SetText("Farm Finder")

local closeBtn = CreateFrame("Button", nil, farm, "UIPanelCloseButton")
closeBtn:SetPoint("TOPRIGHT", -5, -5)

-- filter settings that "Reset filters" puts back (kills / hour, favorites, view and sort stay)
local FILTER_KEYS = {"price", "big", "luck", "rank0", "rank1", "rank2", "rank3", "world", "dungeon",
                     "spawns", "myZone", "solo", "favOnly", "maxAge"}
local resetBtn = CreateFrame("Button", nil, farm, "UIPanelButtonTemplate")
resetBtn:SetSize(96, 20)
resetBtn:SetPoint("RIGHT", closeBtn, "LEFT", -4, 0)
resetBtn:SetText("Reset filters")

local Refresh   -- forward

-- Mode tabs (top left): single NPCs or spots (camps of NPCs)
local modeTabs = {}
local function UpdateModeTabs()
    for _, t in ipairs(modeTabs) do
        if F.mode == t.mode then
            t.bg:SetColorTexture(1, 0.82, 0, 0.3)
            t.bar:Show()
            t.label:SetTextColor(1, 1, 1)
        else
            t.bg:SetColorTexture(1, 1, 1, 0.05)
            t.bar:Hide()
            t.label:SetTextColor(0.6, 0.6, 0.6)
        end
    end
end
for i, def in ipairs({{"npcs", "NPCs", "Every NPC on its own."},
                      {"spots", "Spots", "Farming spots: NPCs that spawn close together, ranked by the gold per "
                          .. "hour of killing whatever spawns there (weighted by how many of each spawn)."}}) do
    local t = CreateFrame("Button", nil, farm)
    t:SetSize(64, 22)
    t:SetPoint("TOPLEFT", 20 + (i - 1) * 68, -14)
    t.mode = def[1]
    t.bg = t:CreateTexture(nil, "BACKGROUND")
    t.bg:SetAllPoints()
    t.bar = t:CreateTexture(nil, "ARTWORK")
    t.bar:SetColorTexture(1, 0.82, 0, 1)
    t.bar:SetHeight(2)
    t.bar:SetPoint("BOTTOMLEFT")
    t.bar:SetPoint("BOTTOMRIGHT")
    t.label = t:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    t.label:SetPoint("CENTER", 0, 1)
    t.label:SetText(def[2])
    t:SetScript("OnClick", function(self)
        F.mode = self.mode
        UpdateModeTabs()
        Refresh()
    end)
    t:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(def[2])
        GameTooltip:AddLine(def[3], 0.8, 0.8, 0.8, true)
        GameTooltip:Show()
    end)
    t:SetScript("OnLeave", function() GameTooltip:Hide() end)
    modeTabs[i] = t
end

local function SmallLabel(text, anchor, rel, x, y)
    local fs = farm:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetPoint(anchor, rel, x, y)
    fs:SetText(text)
    return fs
end

local function NumberBox(width, onApply)
    local box = CreateFrame("EditBox", nil, farm, "InputBoxTemplate")
    box:SetSize(width, 20)
    box:SetAutoFocus(false)
    box:SetMaxLetters(6)
    box:SetJustifyH("CENTER")
    local function Apply(self)
        self:ClearFocus()
        onApply(self, tonumber(self:GetText()))
    end
    box:SetScript("OnEnterPressed", Apply)
    box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    box:SetScript("OnEditFocusLost", function(self) onApply(self, tonumber(self:GetText())) end)
    return box
end

-- Row 1: search, level range, valuable drop threshold
local searchBox = CreateFrame("EditBox", "LootCodexFarmSearch", farm, "InputBoxTemplate")
searchBox:SetSize(150, 20)
searchBox:SetPoint("TOPLEFT", 74, -44)
searchBox:SetAutoFocus(false)
searchBox:SetMaxLetters(40)
SmallLabel("Search:", "RIGHT", searchBox, "LEFT", -8, 0)
local searchTimer
searchBox:SetScript("OnTextChanged", function(self, userInput)
    if not userInput then return end
    if searchTimer then searchTimer:Cancel() end
    searchTimer = C_Timer.NewTimer(0.25, function()
        searchText = self:GetText()
        Refresh()
    end)
end)
searchBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
searchBox:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)

local levelLabel = SmallLabel("Level:", "LEFT", searchBox, "RIGHT", 16, 0)
local minBox = NumberBox(30, function(self, v)
    if F.minLvl ~= v then F.minLvl = v; Refresh() end
end)
minBox:SetPoint("LEFT", levelLabel, "RIGHT", 10, 0)
local dash = SmallLabel("-", "LEFT", minBox, "RIGHT", 2, 0)
local maxBox = NumberBox(30, function(self, v)
    if F.maxLvl ~= v then F.maxLvl = v; Refresh() end
end)
maxBox:SetPoint("LEFT", dash, "RIGHT", 8, 0)

local myLvlBtn = CreateFrame("Button", nil, farm, "UIPanelButtonTemplate")
myLvlBtn:SetSize(64, 20)
myLvlBtn:SetPoint("LEFT", maxBox, "RIGHT", 6, 0)
myLvlBtn:SetText("My level")
myLvlBtn:SetScript("OnClick", function()
    local lvl = UnitLevel("player") or 1
    F.minLvl, F.maxLvl = math.max(1, lvl - 5), lvl + 3
    Refresh()
end)
myLvlBtn:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Your level -5 .. +3")
    GameTooltip:AddLine("Empty level boxes = no limit.", 0.8, 0.8, 0.8)
    GameTooltip:Show()
end)
myLvlBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

local bigLabel = SmallLabel("Valuable drop >=", "LEFT", myLvlBtn, "RIGHT", 14, 0)
local bigBox = NumberBox(40, function(self, v)
    if v and v >= 0 and v ~= F.big then F.big = v; Refresh() else self:SetText(tostring(F.big)) end
end)
bigBox:SetPoint("LEFT", bigLabel, "RIGHT", 10, 0)
SmallLabel("g", "LEFT", bigBox, "RIGHT", 2, 0)
bigBox:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Valuable drop")
    GameTooltip:AddLine("A single drop worth at least this much gold. The \"Chance\" column is the chance "
        .. "that one kill gives at least one such drop.", 0.8, 0.8, 0.8, true)
    GameTooltip:Show()
end)
bigBox:SetScript("OnLeave", function() GameTooltip:Hide() end)

-- Row 2: toggle buttons
local toggles = {}

local function UpdateToggles()
    for _, t in ipairs(toggles) do
        if F[t.key] then
            t.label:SetTextColor(t.r, t.g, t.b)
            t.bg:SetColorTexture(t.r, t.g, t.b, 0.15)
            t.bg:Show()
        else
            t.label:SetTextColor(0.35, 0.35, 0.35)
            t.bg:Hide()
        end
    end
end

local function Toggle(text, key, color, tip, width, anchorTo, gap)
    local btn = CreateFrame("Button", nil, farm)
    btn:SetSize(width or 60, 18)
    if anchorTo then
        btn:SetPoint("LEFT", anchorTo, "RIGHT", gap or 4, 0)
    else
        btn:SetPoint("TOPLEFT", 22, -70)
    end
    btn.bg = btn:CreateTexture(nil, "BACKGROUND")
    btn.bg:SetAllPoints()
    btn.label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    btn.label:SetPoint("CENTER")
    btn.label:SetText(text)
    btn.key, btn.r, btn.g, btn.b = key, color[1], color[2], color[3]
    btn:SetScript("OnClick", function(self)
        F[key] = not F[key]
        if self.onToggle then self.onToggle(F[key]) end
        UpdateToggles()
        Refresh()
    end)
    btn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(text)
        GameTooltip:AddLine(tip, 0.8, 0.8, 0.8, true)
        GameTooltip:Show()
    end)
    btn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    toggles[#toggles + 1] = btn
    return btn
end

local WHITE, GREEN, BLUE = {1, 1, 1}, {0.4, 1, 0.4}, {0.4, 0.8, 1}
local t0 = Toggle("Normal", "rank0", RANK_COLORS[0], "Show normal NPCs.")
local t1 = Toggle("Elite", "rank1", RANK_COLORS[1], "Show elite NPCs.", nil, t0)
local t2 = Toggle("Rare", "rank2", RANK_COLORS[2], "Show rare NPCs (one spawn, long respawn).", nil, t1)
local t3 = Toggle("Boss", "rank3", RANK_COLORS[3], "Show bosses.", nil, t2)
local tw = Toggle("World", "world", GREEN, "Show NPCs in the open world.", nil, t3, 16)
local td = Toggle("Dungeons", "dungeon", GREEN, "Show NPCs in dungeons, raids and battlegrounds.", 70, tw)
local ts = Toggle("3+ spawns", "spawns", BLUE,
    "Hide open world NPCs with fewer than 3 known spawn points (named quest mobs, single spawns).", 70, td, 16)
local tz = Toggle("My zone", "myZone", BLUE, "Show only NPCs with spawn points in your current zone (in Spots: only "
    .. "spots in your zone). Turning it on clears the level filter (all levels); turning it off brings the "
    .. "previous levels back.", 64, ts)
tz.onToggle = function(on)
    if on then
        F.zoneLvl = {F.minLvl, F.maxLvl}                 -- remember the level range
        F.minLvl, F.maxLvl = nil, nil
    elseif F.zoneLvl then
        if not F.minLvl and not F.maxLvl then            -- unless changed meanwhile
            F.minLvl, F.maxLvl = F.zoneLvl[1], F.zoneLvl[2]
        end
        F.zoneLvl = nil
    end
end
local tsolo = Toggle("Solo", "solo", {1, 0.6, 0.3}, "Only NPCs you can kill alone: up to 2 levels above you, "
    .. "elites 3+ levels below you, bosses 10+ levels below you.", 44, tz, 16)
Toggle("Favorites", "favOnly", {1, 0.82, 0}, "Show only your favorite NPCs (click the star in a row).", 66, tsolo)

-- Row 3: price source, status
local priceBtn = CreateFrame("Button", nil, farm)
priceBtn:SetSize(220, 18)
priceBtn:SetPoint("TOPLEFT", 22, -92)
local priceLabel = priceBtn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
priceLabel:SetPoint("LEFT")
priceLabel:SetText("Prices:")
priceLabel:SetTextColor(0.8, 0.8, 0.8)
local priceValue = priceBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
priceValue:SetPoint("LEFT", priceLabel, "RIGHT", 3, 0)
priceBtn:SetScript("OnEnter", function() priceValue:SetTextColor(1, 1, 1) end)
priceBtn:SetScript("OnLeave", function() priceValue:SetTextColor(0.62, 0.62, 0.62) end)

local function UpdatePriceText()
    local text
    if F.price == "vendor" then
        text = "Vendor only"
    elseif NS.IsAHAddonAvailable() then
        text = "AH (" .. (NS.GetAHAddonName() or "addon") .. ") or vendor"
    else
        text = "Vendor (no AH addon)"
    end
    priceValue:SetText(text .. " \124cff888888v\124r")
    priceValue:SetTextColor(0.62, 0.62, 0.62)
end

local priceMenu = CreateFrame("Frame", "LootCodexFarmPriceMenu", UIParent, "UIDropDownMenuTemplate")
UIDropDownMenu_Initialize(priceMenu, function(self, level)
    if not F then return end                       -- some clients run this at creation, before the settings load
    local opts = {
        {"ah", "Auction house or vendor (higher, AH -5% cut)"},
        {"vendor", "Vendor only"},
    }
    for _, o in ipairs(opts) do
        local info = UIDropDownMenu_CreateInfo()
        info.text, info.value, info.checked = o[2], o[1], F.price == o[1]
        if o[1] == "ah" and not NS.IsAHAddonAvailable() then
            info.text = o[2] .. " - needs Auctionator or Auctioneer"
            info.disabled = true
        else
            info.func = function(btn)
                F.price = btn.value
                UpdatePriceText()
                Refresh()
            end
        end
        UIDropDownMenu_AddButton(info, level)
    end
end, "MENU")
priceBtn:SetScript("OnClick", function(self) ToggleDropDownMenu(1, nil, priceMenu, self, 0, 0) end)

local kphLabel = SmallLabel("Kills / hour:", "TOPLEFT", farm, 300, -94)
local kphBox = NumberBox(40, function(self, v)
    if v and v >= 0 and v ~= F.kph then F.kph = v; Refresh() else self:SetText(tostring(F.kph)) end
end)
kphBox:SetPoint("LEFT", kphLabel, "RIGHT", 10, 0)
kphBox:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Kills per hour")
    GameTooltip:AddLine("How many normal NPCs you kill in an hour, with looting and running between them. "
        .. "Elites count as " .. math.floor(ELITE_PACE * 100 + 0.5) .. "% of that; rares and bosses get no "
        .. "hourly value (long respawn).", 0.8, 0.8, 0.8, true)
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("Enter your estimated kills per hour manually. Automatic tracking is unavailable on Forever.", 0.7, 0.8, 1, true)
    GameTooltip:Show()
end)
kphBox:SetScript("OnLeave", function() GameTooltip:Hide() end)
local deToggle = Toggle("Disenchant", "de", {0.75, 0.45, 1}, "Value green / blue / purple weapons and armor "
    .. "also by their disenchanting materials (AH prices); the higher value counts. On by default for enchanters.",
    76, kphBox, 24)

local ageBtn = CreateFrame("Button", nil, farm)
ageBtn:SetSize(170, 18)
ageBtn:SetPoint("LEFT", deToggle, "RIGHT", 16, 0)
local ageLabel = ageBtn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
ageLabel:SetPoint("LEFT")
ageLabel:SetText("AH prices:")
ageLabel:SetTextColor(0.8, 0.8, 0.8)
local ageValue = ageBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
ageValue:SetPoint("LEFT", ageLabel, "RIGHT", 3, 0)

local function AgeLabel(age)
    return age > 0 and ("max " .. age .. " days old") or "any age"
end
local function UpdateAgeText()
    ageValue:SetText(AgeLabel(F.maxAge or 0) .. " \124cff888888v\124r")
    ageValue:SetTextColor(0.62, 0.62, 0.62)
end

local ageMenu = CreateFrame("Frame", "LootCodexFarmAgeMenu", UIParent, "UIDropDownMenuTemplate")
UIDropDownMenu_Initialize(ageMenu, function(self, level)
    if not F then return end                       -- some clients run this at creation, before the settings load
    for _, age in ipairs(AGE_STEPS) do
        local info = UIDropDownMenu_CreateInfo()
        info.text, info.value, info.checked = AgeLabel(age), age, (F.maxAge or 0) == age
        info.func = function(btn)
            F.maxAge = btn.value
            UpdateAgeText()
            Refresh()
        end
        UIDropDownMenu_AddButton(info, level)
    end
end, "MENU")
ageBtn:SetScript("OnClick", function(self) ToggleDropDownMenu(1, nil, ageMenu, self, 0, 0) end)
ageBtn:SetScript("OnEnter", function(self)
    ageValue:SetTextColor(1, 1, 1)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("AH price age")
    GameTooltip:AddLine("Auction prices Auctionator has not seen for longer than this are not used (the vendor "
        .. "price counts instead): an old scan or a single overpriced auction would inflate the values.", 0.8, 0.8, 0.8, true)
    GameTooltip:Show()
end)
ageBtn:SetScript("OnLeave", function()
    ageValue:SetTextColor(0.62, 0.62, 0.62)
    GameTooltip:Hide()
end)

-- Row 4: luck, a row of four buttons (the selected one lit up)
local LUCK_COLORS = {{0.75, 0.45, 1}, {0.3, 0.7, 1}, {1, 0.82, 0}, {0.35, 1, 0.35}}

local luckTitle = farm:CreateFontString(nil, "OVERLAY", "GameFontNormal")
luckTitle:SetPoint("TOPLEFT", 22, -122)
luckTitle:SetText("Luck:")

local luckDesc = farm:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
luckDesc:SetPoint("TOPLEFT", 574, -116)
luckDesc:SetWidth(200)
luckDesc:SetJustifyH("LEFT")
luckDesc:SetTextColor(0.7, 0.7, 0.7)

local function LuckLevel()
    for _, l in ipairs(LUCK_LEVELS) do
        if math.abs(l[1] - (F.luck or 0)) < 0.001 then return l end
    end
    return LUCK_LEVELS[1]
end

-- Lowest counted drop rate (%) for a normal NPC at a luck level
local function LuckMinRate(l)
    if l[1] <= 0 then return nil end
    return (1 - (1 - l[1]) ^ (1 / math.max(1, F.kph or 1))) * 100
end

local luckButtons = {}

local function UpdateLuckText()
    local cur = LuckLevel()
    for i, btn in ipairs(luckButtons) do
        local c = LUCK_COLORS[i]
        if btn.level == cur then
            btn.bg:SetColorTexture(c[1], c[2], c[3], 0.35)
            btn.bar:Show()
            btn.label:SetTextColor(1, 1, 1)
        else
            btn.bg:SetColorTexture(1, 1, 1, 0.05)
            btn.bar:Hide()
            btn.label:SetTextColor(c[1] * 0.6, c[2] * 0.6, c[3] * 0.6)
        end
    end
    local min = LuckMinRate(cur)
    luckDesc:SetText(cur[3] .. (min and string.format(" |cff888888(drops %.1f%%+)|r", min) or ""))
end

for i, l in ipairs(LUCK_LEVELS) do
    local btn = CreateFrame("Button", nil, farm)
    btn:SetSize(118, 24)
    btn:SetPoint("TOPLEFT", 70 + (i - 1) * 124, -117)
    btn.level = l
    btn.bg = btn:CreateTexture(nil, "BACKGROUND")
    btn.bg:SetAllPoints()
    local c = LUCK_COLORS[i]
    btn.bar = btn:CreateTexture(nil, "ARTWORK")
    btn.bar:SetColorTexture(c[1], c[2], c[3], 1)
    btn.bar:SetHeight(2)
    btn.bar:SetPoint("BOTTOMLEFT")
    btn.bar:SetPoint("BOTTOMRIGHT")
    local hl = btn:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(c[1], c[2], c[3], 0.15)
    btn.label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    btn.label:SetPoint("CENTER", 0, 1)
    btn.label:SetText(l[2])
    btn:SetScript("OnClick", function(self)
        F.luck = self.level[1]
        UpdateLuckText()
        Refresh()
    end)
    btn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(l[2], c[1], c[2], c[3])
        GameTooltip:AddLine(l[3], 1, 1, 1, true)
        local min = LuckMinRate(l)
        if min then
            GameTooltip:AddLine(string.format("At %d kills / hour: drops with %.1f%%+ count (elites: %.1f%%+).",
                F.kph or 0, min, (1 - (1 - l[1]) ^ (1 / math.max(1, (F.kph or 1) * ELITE_PACE))) * 100),
                0.8, 0.8, 0.8, true)
        end
        GameTooltip:AddLine("Luck decides which drops count in \"Avg / kill\", \"Per hour\" and \"Top drop\". "
            .. "Coin always counts; rarer drops stay in the row tooltip as jackpots.", 0.6, 0.6, 0.6, true)
        GameTooltip:Show()
    end)
    btn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    luckButtons[i] = btn
end

local statusText = farm:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
statusText:SetPoint("TOPRIGHT", -24, -48)
statusText:SetJustifyH("RIGHT")
statusText:SetTextColor(0.6, 0.6, 0.6)

-- Column headers (click to sort)
local COLS = {
    {key = nil,      text = "NPC",           x = 4,   w = 250, justify = "LEFT"},
    {key = nil,      text = "Level",         x = 256, w = 50,  justify = "CENTER"},
    {key = "ev",     text = "Avg / kill",    x = 308, w = 80,  justify = "RIGHT",
     tip = "Average value of one kill: coin + every drop x its drop rate (+ skinning / pickpocketing when you can)."},
    {key = "hour",   text = "Per hour",      x = 392, w = 86,  justify = "RIGHT",
     tip = "Average per kill x your kills per hour (see \"Kills / hour\"; elites are slower, rares and bosses have none)."},
    {key = "chance", text = "Chance",        x = 482, w = 60,  justify = "RIGHT",
     tip = "Chance that one kill gives at least one valuable drop (see \"Valuable drop >=\")."},
    {key = "best",   text = "Top drop",      x = 546, w = 150, justify = "RIGHT",
     tip = "The drop that brings the most per kill (drop rate x value), among the drops your Luck setting counts."},
    {key = nil,      text = "Map",           x = 704, w = 34,  justify = "CENTER"},
}
local SORT_TITLES = {hour = "Per hour", ev = "Avg / kill", chance = "Chance", best = "Top drop"}

local header = CreateFrame("Frame", nil, farm)
header:SetPoint("TOPLEFT", 16, -148)
header:SetSize(FARM_WIDTH - 50, 18)
local headerBtns = {}

local function UpdateHeaders()
    for _, h in ipairs(headerBtns) do
        local active = h.col.key and h.col.key == F.sort
        h.label:SetText(h.col.text .. (active and " \124cffffffffv\124r" or ""))
        if active then h.label:SetTextColor(1, 1, 1) else h.label:SetTextColor(1, 0.82, 0) end
    end
end

for _, col in ipairs(COLS) do
    local btn = CreateFrame("Button", nil, header)
    btn:SetPoint("LEFT", col.x, 0)
    btn:SetSize(col.w, 18)
    btn.label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    btn.label:SetAllPoints()
    btn.label:SetJustifyH(col.justify)
    btn.col = col
    if col.key then
        btn:SetScript("OnClick", function()
            F.sort = col.key
            UpdateHeaders()
            Refresh()
        end)
        btn:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:AddLine(col.text)
            GameTooltip:AddLine(col.tip, 0.8, 0.8, 0.8, true)
            GameTooltip:AddLine("Click to sort.", 0.5, 0.5, 0.5)
            GameTooltip:Show()
        end)
        btn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end
    headerBtns[#headerBtns + 1] = btn
end
local headerLine = header:CreateTexture(nil, "ARTWORK")
headerLine:SetColorTexture(1, 1, 1, 0.15)
headerLine:SetHeight(1)
headerLine:SetPoint("BOTTOMLEFT", 0, -1)
headerLine:SetPoint("BOTTOMRIGHT", 0, -1)

-- ============================================================
-- List
-- ============================================================

local scroll = CreateFrame("ScrollFrame", "LootCodexFarmScrollFrame", farm, "UIPanelScrollFrameTemplate")
scroll:SetPoint("TOPLEFT", 16, -170)
scroll:SetPoint("BOTTOMRIGHT", -34, 16)
local scrollChild = CreateFrame("Frame", nil, scroll)
scrollChild:SetSize(FARM_WIDTH - 50, 1)
scroll:SetScrollChild(scrollChild)

local rows = {}

local function ItemIcon(itemID)
    local tex = C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(itemID)
    if not tex then tex = select(10, GetItemInfo(itemID)) end
    return tex
end

local SRC_TAGS = {de = " |cffbf73ffDE|r", vendor = " |cff888888V|r", old = " |cff888888V|r"}

local function ShowSpotTooltip(row)
    local sp = row.spot
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:AddLine(string.format("%s  %.0f, %.0f", MapName(sp.map), sp.x, sp.y), 1, 0.82, 0)
    GameTooltip:AddLine(string.format("About %d spawns of %d kinds", math.floor(sp.spawns + 0.5), #sp.members), 0.6, 0.6, 0.6)
    GameTooltip:AddLine(" ")
    GameTooltip:AddDoubleLine("Average per kill:", ShortPrice(sp.ev), 1, 0.82, 0, 1, 1, 1)
    GameTooltip:AddDoubleLine("Per hour:", ShortPrice(sp.hour), 1, 0.82, 0, 1, 1, 1)
    GameTooltip:AddLine(" ")
    GameTooltip:AddDoubleLine("NPCs here:", "per kill  (of spawns)", 1, 0.82, 0, 0.6, 0.6, 0.6)
    for i = 1, math.min(#sp.members, 8) do
        local mem = sp.members[i]
        local info = LootCodexDB_NpcInfo and LootCodexDB_NpcInfo[mem.npcID]
        local rank = info and info[3] or 0
        local c = RANK_COLORS[rank]
        local lr, lg, lb = LevelColor(info and info[2])
        local lvl = string.format("|cff%02x%02x%02x%s|r ", lr * 255, lg * 255, lb * 255, LevelText(info))
        GameTooltip:AddDoubleLine(lvl .. Src.NpcName(mem.npcID) .. (rank > 0 and (" (" .. RANK_NAMES[rank] .. ")") or ""),
            ShortPrice(metrics[mem.npcID].ev) .. string.format("  |cffaaaaaa(%d%%)|r", math.floor(mem.w / sp.spawns * 100 + 0.5)),
            c[1], c[2], c[3], 1, 1, 1)
    end
    if #sp.members > 8 then
        GameTooltip:AddLine("  ...and " .. (#sp.members - 8) .. " more", 0.5, 0.5, 0.5)
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("Click: waypoint to the spot", 0.5, 0.5, 0.5)
    GameTooltip:Show()
end

local function ShowRowTooltip(row)
    if row.spot then return ShowSpotTooltip(row) end
    local npcID = row.npcID
    local m = metrics[npcID]
    if not m then return end
    local info = LootCodexDB_NpcInfo and LootCodexDB_NpcInfo[npcID]
    local rank = info and info[3] or 0
    local c = RANK_COLORS[rank]
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:AddLine(Src.NpcName(npcID), c[1], c[2], c[3])
    if info then
        local where = bit.band(info[4], 1) ~= 0 and "  |cff40ff40(dungeon)|r" or ""
        GameTooltip:AddLine("Level " .. LevelText(info) .. " " .. RANK_NAMES[rank] .. where, 1, 1, 1)
    end
    GameTooltip:AddLine(Src.NpcZone(npcID), 0.6, 0.6, 0.6, true)
    if info and info[5] > 0 then
        GameTooltip:AddLine("Known spawn points: " .. info[5], 0.6, 0.6, 0.6)
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddDoubleLine("Average per kill:", ShortPrice(m.ev), 1, 0.82, 0, 1, 1, 1)
    GameTooltip:AddDoubleLine("  Coin", ShortPrice(m.money), 0.8, 0.8, 0.8, 1, 1, 1)
    GameTooltip:AddDoubleLine("  Items", ShortPrice(m.items), 0.8, 0.8, 0.8, 1, 1, 1)
    if m.extra > 0 then
        GameTooltip:AddDoubleLine("  Skinning / pickpocketing", ShortPrice(m.extra), 0.8, 0.8, 0.8, 1, 1, 1)
    end
    local kph = KillsPerHour(info)
    if kph > 0 then
        GameTooltip:AddDoubleLine("Per hour:", ShortPrice(m.ev * kph), 1, 0.82, 0, 1, 1, 1)
        GameTooltip:AddDoubleLine("", string.format("|cff888888at %d kills / hour|r", math.floor(kph + 0.5)), 1, 1, 1, 1, 1, 1)
    else
        GameTooltip:AddDoubleLine("Per hour:", "|cff888888- (long respawn)|r", 1, 0.82, 0, 1, 1, 1)
    end
    if m.chance > 0 then
        local kills = math.floor(1 / m.chance + 0.5)
        GameTooltip:AddDoubleLine("Drop worth " .. BigLabel() .. "+:",
            FormatChance(m.chance) .. (kills > 1 and ("  (~1 in " .. kills .. " kills)") or ""),
            1, 0.82, 0, 1, 1, 1)
    end
    -- where the profit comes from: drops by share of the average (rate x value), then rare jackpots
    local items = {}
    for _, l in ipairs(LootLists(npcID)) do
        for _, e in ipairs(l.list) do
            local p = math.min((e[3] or 0) / 100, 1)
            local v = EntryValue(e)
            if v > 0 and p > 0 then
                items[#items + 1] = {e = e, v = v, avg = p * v, label = l.label, counted = p >= m.pMin}
            end
        end
    end
    local function ItemLeft(it)
        local e = it.e
        local icon = ItemIcon(e[1])
        local stack = e[7] and (e[7][1] == e[7][2] and (e[7][1] .. "x ") or (e[7][1] .. "-" .. e[7][2] .. "x ")) or ""
        return (icon and ("|T" .. icon .. ":14|t ") or "") .. stack .. e[2] .. "  |cffaaaaaa"
            .. NS.FormatRate(e[3]) .. "|r" .. (it.label and (" |cff888888(" .. it.label .. ")|r") or "")
    end
    table.sort(items, function(a, b) return a.avg > b.avg end)
    local shown = {}
    if #items > 0 then
        GameTooltip:AddLine(" ")
        GameTooltip:AddDoubleLine("Profit comes from:", "per kill  (share)", 1, 0.82, 0, 0.6, 0.6, 0.6)
        if m.money > 0 then
            GameTooltip:AddDoubleLine("|TInterface\\MoneyFrame\\UI-GoldIcon:14|t Coin", ShortPrice(m.money)
                .. string.format("  |cffaaaaaa(%d%%)|r", math.floor(m.money / m.ev * 100 + 0.5)), 1, 0.82, 0, 1, 1, 1)
        end
        local n = 0
        for _, it in ipairs(items) do
            if n >= 7 or it.avg / m.ev < 0.01 then break end    -- less than 1 % of the average: noise
            if it.counted then
            n = n + 1
            local r, g, b = NS.GetQualityColor(it.e[4] or 1)
            GameTooltip:AddDoubleLine(ItemLeft(it), ShortPrice(it.avg)
                .. string.format("  |cffaaaaaa(%d%%)|r", math.floor(it.avg / m.ev * 100 + 0.5))
                .. (SRC_TAGS[valueSrc[it.e[1]]] or ""), r, g, b, 1, 1, 1)
            shown[it] = true
            end
        end
        if m.skipped > 0 then
            GameTooltip:AddDoubleLine("|cff888888Too rare for \"" .. LuckLevel()[2] .. "\" (not counted)|r",
                "|cff888888" .. ShortPrice(m.skipped):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") .. "|r",
                1, 1, 1, 1, 1, 1)
        end
    end
    -- jackpots: valuable drops (>= threshold) not listed above, most valuable first
    local jack = {}
    local bigCopper = (F.big or 0) * 10000
    for _, it in ipairs(items) do
        if not shown[it] and it.v >= bigCopper then jack[#jack + 1] = it end
    end
    table.sort(jack, function(a, b) return a.v > b.v end)
    if #jack > 0 then
        GameTooltip:AddLine(" ")
        GameTooltip:AddDoubleLine("Rare jackpots (" .. BigLabel() .. "+):", "value", 1, 0.82, 0, 0.6, 0.6, 0.6)
        for i = 1, math.min(#jack, 4) do
            local r, g, b = NS.GetQualityColor(jack[i].e[4] or 1)
            GameTooltip:AddDoubleLine(ItemLeft(jack[i]), ShortPrice(jack[i].v)
                .. (SRC_TAGS[valueSrc[jack[i].e[1]]] or ""), r, g, b, 1, 1, 1)
        end
        if #jack > 4 then
            GameTooltip:AddLine("  ...and " .. (#jack - 4) .. " more (left-click: loot table)", 0.5, 0.5, 0.5)
        end
    end
    GameTooltip:AddLine(" ")
    if UsesAH() then
        GameTooltip:AddLine("Values: AH price, |cffbf73ffDE|r disenchant, |cff888888V|r vendor", 0.5, 0.5, 0.5)
    end
    GameTooltip:AddLine("Left-click: loot table    Right-click: waypoint", 0.5, 0.5, 0.5)
    GameTooltip:Show()
end

local function CreateRow(i)
    local row = CreateFrame("Button", nil, scrollChild)
    row:SetSize(FARM_WIDTH - 55, ROW_HEIGHT)
    row:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_HEIGHT)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    local hl = row:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.1)
    if i % 2 == 0 then
        local stripe = row:CreateTexture(nil, "BACKGROUND")
        stripe:SetAllPoints()
        stripe:SetColorTexture(1, 1, 1, 0.03)
    end

    local function Text(font, x, w, justify, y)
        local fs = row:CreateFontString(nil, "OVERLAY", font)
        fs:SetPoint("LEFT", x, y or 0)
        fs:SetWidth(w)
        fs:SetJustifyH(justify)
        fs:SetWordWrap(false)
        return fs
    end
    row.name = Text("GameFontNormal", COLS[1].x + 20, COLS[1].w - 20, "LEFT", 6)
    row.zone = Text("GameFontNormalSmall", COLS[1].x + 20, COLS[1].w - 20, "LEFT", -7)

    -- favorite star
    local star = CreateFrame("Button", nil, row)
    star:SetSize(16, 16)
    star:SetPoint("LEFT", COLS[1].x, 0)
    star.tex = star:CreateTexture(nil, "ARTWORK")
    star.tex:SetAllPoints()
    star.tex:SetTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcon_1")
    star:SetScript("OnClick", function()
        local id = row.npcID
        if not id then return end
        F.favs[id] = not F.favs[id] or nil
        if F.favOnly and not F.favs[id] then Refresh() else row:UpdateStar() end
    end)
    star:SetScript("OnEnter", function(self)
        self.tex:SetAlpha(1)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine(F.favs[row.npcID] and "Remove from favorites" or "Add to favorites")
        GameTooltip:Show()
    end)
    star:SetScript("OnLeave", function()
        row:UpdateStar()
        GameTooltip:Hide()
    end)
    row.star = star
    function row:UpdateStar()
        local fav = self.npcID and F.favs[self.npcID]
        self.star.tex:SetDesaturated(not fav)
        self.star.tex:SetAlpha(fav and 1 or 0.25)
    end
    row.zone:SetTextColor(0.5, 0.5, 0.5)
    row.level = Text("GameFontHighlightSmall", COLS[2].x, COLS[2].w, "CENTER")
    row.ev = Text("GameFontHighlightSmall", COLS[3].x, COLS[3].w, "RIGHT")
    row.hour = Text("GameFontHighlightSmall", COLS[4].x, COLS[4].w, "RIGHT")
    row.chance = Text("GameFontHighlightSmall", COLS[5].x, COLS[5].w, "RIGHT")
    row.best = Text("GameFontHighlightSmall", COLS[6].x, COLS[6].w, "RIGHT", 6)
    row.bestItem = Text("GameFontNormalSmall", COLS[6].x - 6, COLS[6].w + 6, "RIGHT", -7)

    -- waypoint button (TomTom when installed, else the game's map pin)
    local wp = CreateFrame("Button", nil, row)
    wp:SetSize(20, 20)
    wp:SetPoint("CENTER", row, "LEFT", COLS[7].x + COLS[7].w / 2, 0)
    wp:SetNormalTexture("Interface\\Icons\\INV_Misc_Map_01")
    wp:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    wp:SetScript("OnClick", function() row:Waypoint() end)
    wp:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("Waypoint")
        if row.spot then
            GameTooltip:AddLine("Center of the spot.", 1, 1, 1, true)
        else
            GameTooltip:AddLine("Nearest known spawn of " .. Src.NpcName(row.npcID) .. ".", 1, 1, 1, true)
        end
        if TomTom and TomTom.AddWaypoint then
            GameTooltip:AddLine("Adds a TomTom arrow.", 0.4, 1, 0.4)
        else
            GameTooltip:AddLine("Sets a map pin (install TomTom for an arrow).", 0.8, 0.8, 0.8, true)
        end
        GameTooltip:Show()
    end)
    wp:SetScript("OnLeave", function() GameTooltip:Hide() end)
    row.wp = wp

    function row:Waypoint()
        local sp = self.spot
        if sp then
            local names = Src.NpcName(sp.members[1].npcID)
            if #sp.members > 1 then names = names .. " +" .. (#sp.members - 1) end
            Src.SetWaypointAt(sp.map, sp.x, sp.y, names)
        else
            Src.SetWaypoint(self.npcID)
        end
    end
    row:SetScript("OnClick", function(self, button)
        if button == "RightButton" or self.spot then
            self:Waypoint()
        else
            Src.ShowLootFor(self.npcID)
        end
    end)
    row:SetScript("OnEnter", ShowRowTooltip)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    rows[i] = row
    return row
end

local function FillRow(row, npcID)
    local m = metrics[npcID]
    local info = LootCodexDB_NpcInfo and LootCodexDB_NpcInfo[npcID]
    local rank = info and info[3] or 0
    local c = RANK_COLORS[rank]
    row.npcID, row.spot = npcID, nil
    row.name:SetText(Src.NpcName(npcID) .. (rank > 0 and (" |cff888888(" .. RANK_NAMES[rank] .. ")|r") or ""))
    row.name:SetTextColor(c[1], c[2], c[3])
    row.zone:SetText(Src.NpcZone(npcID))
    row.level:SetText(LevelText(info))
    row.level:SetTextColor(LevelColor(info and info[2]))
    row.star:Show()
    row:UpdateStar()
    row.ev:SetText(ShortPrice(m.ev))
    row.hour:SetText(m.hour > 0 and ShortPrice(m.hour) or "|cff666666-|r")
    row.chance:SetText(FormatChance(m.chance))
    if m.bestEntry then
        local e = m.bestEntry
        row.best:SetText(ShortPrice(m.best) .. " |cff888888/ kill|r")
        local r, g, b = NS.GetQualityColor(e[4] or 1)
        row.bestItem:SetText(e[2] .. " |cffaaaaaa" .. NS.FormatRate(e[3]) .. "|r")
        row.bestItem:SetTextColor(r, g, b)
    else
        row.best:SetText(ShortPrice(0))
        row.bestItem:SetText("")
    end
    row.wp:SetShown(LootCodexDB_Spawns and LootCodexDB_Spawns[npcID] and true or false)
    row:Show()
end

local function FillSpotRow(row, sp)
    row.npcID, row.spot = nil, sp
    row.star:Hide()
    local first = Src.NpcName(sp.members[1].npcID)
    local text = first
    if sp.members[2] then text = text .. ", " .. Src.NpcName(sp.members[2].npcID) end
    if #sp.members > 2 then text = text .. " |cff888888+" .. (#sp.members - 2) .. "|r" end
    row.name:SetText(text)
    row.name:SetTextColor(1, 1, 1)
    row.zone:SetText(string.format("%s  %.0f, %.0f  |cff666666(~%d spawns)|r", MapName(sp.map), sp.x, sp.y, math.floor(sp.spawns + 0.5)))
    row.level:SetText(sp.lo > 0 and (sp.lo == sp.hi and tostring(sp.lo) or (sp.lo .. "-" .. sp.hi)) or "?")
    row.level:SetTextColor(LevelColor(sp.hi))
    row.ev:SetText(ShortPrice(sp.ev))
    row.hour:SetText(ShortPrice(sp.hour))
    row.chance:SetText(FormatChance(sp.chance))
    if sp.bestEntry then
        local e = sp.bestEntry
        row.best:SetText(ShortPrice(sp.best) .. " |cff888888/ kill|r")
        row.bestItem:SetText(e[2] .. " |cffaaaaaa" .. NS.FormatRate(e[3]) .. "|r")
        row.bestItem:SetTextColor(NS.GetQualityColor(e[4] or 1))
    else
        row.best:SetText(ShortPrice(0))
        row.bestItem:SetText("")
    end
    row.wp:Show()
    row:Show()
end

local empty = scrollChild:CreateFontString(nil, "OVERLAY", "GameFontDisable")
empty:SetPoint("TOP", farm, "TOP", 0, -206)
empty:SetText("No NPC matches the filters.")

Refresh = function()
    if not farm:IsShown() then return end
    BuildList()
    local spotMode = F.mode == "spots"
    if spotMode then BuildSpots() end
    local entries = spotMode and spots or list
    local n = math.min(#entries, MAX_ROWS)
    Src.DisplayRows(scroll, scrollChild, rows, CreateRow, ROW_HEIGHT, n, function(row, i)
        if spotMode then FillSpotRow(row, entries[i]) else FillRow(row, entries[i]) end
    end)
    empty:SetShown(#entries == 0)
    empty:SetText(spotMode and "No spot matches the filters (spots need NPCs with known spawn points)."
        or "No NPC matches the filters.")
    headerBtns[1].label:SetText(spotMode and "Spot (NPCs, zone, coordinates)" or "NPC")
    minBox:SetText(F.minLvl and tostring(F.minLvl) or "")
    maxBox:SetText(F.maxLvl and tostring(F.maxLvl) or "")
    bigBox:SetText(tostring(F.big))
    kphBox:SetText(tostring(F.kph))
    UpdateLuckText()
    local status = spotMode and (#spots .. " spots from " .. #list .. " NPCs")
        or (#list .. " NPCs" .. (#list > MAX_ROWS and (" (top " .. MAX_ROWS .. " shown)") or ""))
    statusText:SetText(status)
end


resetBtn:SetScript("OnClick", function()
    for _, k in ipairs(FILTER_KEYS) do F[k] = DEFAULTS[k] end
    local ok, ench = pcall(IsEnchanter)
    F.de = ok and ench or false
    local lvl = UnitLevel("player") or 1
    F.minLvl, F.maxLvl, F.zoneLvl = math.max(1, lvl - 5), lvl + 3, nil
    searchText = ""
    searchBox:SetText("")
    UpdateToggles()
    UpdatePriceText()
    UpdateAgeText()
    Refresh()
end)
resetBtn:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Reset filters")
    GameTooltip:AddLine("Search, levels (your level -5 .. +3), NPC types, world / dungeons, spawns, zone, solo, "
        .. "favorites, prices, AH age, disenchant, valuable drop and luck back to their defaults. Kills / hour, "
        .. "favorites, view and sort stay.", 0.8, 0.8, 0.8, true)
    GameTooltip:Show()
end)
resetBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

-- My zone: follow the player to a new zone while the window is open
farm:RegisterEvent("ZONE_CHANGED_NEW_AREA")
farm:SetScript("OnEvent", function()
    if farm:IsShown() and F and F.myZone then Refresh() end
end)

farm:SetScript("OnShow", function()
    InitFarmSettings()
    UpdateToggles()
    UpdateHeaders()
    UpdatePriceText()
    UpdateLuckText()
    UpdateModeTabs()
    UpdateAgeText()
    Refresh()
end)

function LootCodex_ToggleFarm()
    if farm:IsShown() then
        farm:Hide()
    else
        farm:Show()
    end
end

-- ============================================================
-- Minimap button (own icon, next to the main Loot Codex button)
-- ============================================================

local mmBtn = CreateFrame("Button", "LootCodexFarmMinimapButton", Minimap)
mmBtn:SetSize(32, 32)
mmBtn:SetFrameStrata("MEDIUM")
mmBtn:SetFrameLevel(8)
mmBtn:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
local mmBorder = mmBtn:CreateTexture(nil, "OVERLAY")
mmBorder:SetSize(56, 56)
mmBorder:SetPoint("TOPLEFT")
mmBorder:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
local mmIcon = mmBtn:CreateTexture(nil, "BACKGROUND")
mmIcon:SetSize(20, 20)
mmIcon:SetPoint("CENTER", 0, 1)
mmIcon:SetTexture("Interface\\Icons\\INV_Misc_Coin_02")
mmBtn:Hide()

local function PlaceMinimapButton(angle)
    mmBtn:ClearAllPoints()
    mmBtn:SetPoint("CENTER", Minimap, "CENTER", LootCodex_MinimapOffset(angle))
end
Minimap:HookScript("OnSizeChanged", function()
    if F and mmBtn:IsShown() then PlaceMinimapButton(F.minimapPos or 190) end
end)

local function ApplyMinimapButton()
    if F.minimapHidden then mmBtn:Hide() else mmBtn:Show() end
    PlaceMinimapButton(F.minimapPos or 190)
end

mmBtn:RegisterForDrag("LeftButton")
do
    local function drag(self)
        local mx, my = Minimap:GetCenter()
        if not mx or not my then return end
        local cx, cy = GetCursorPosition()
        local scale = UIParent:GetEffectiveScale()
        F.minimapPos = math.deg(math.atan2(cy / scale - my, cx / scale - mx))
        PlaceMinimapButton(F.minimapPos)
    end
    local function stop(self) self:SetScript("OnUpdate", nil) end
    mmBtn:SetScript("OnDragStart", function(self) self:SetScript("OnUpdate", drag) end)
    mmBtn:SetScript("OnDragStop", stop)
    mmBtn:SetScript("OnHide", stop)
end
mmBtn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
mmBtn:SetScript("OnClick", function(self, button)
    if button == "RightButton" then
        F.mode = F.mode == "spots" and "npcs" or "spots"     -- right-click: NPCs <-> Spots
        if farm:IsShown() then UpdateModeTabs(); Refresh() else farm:Show() end
    else
        LootCodex_ToggleFarm()
    end
end)
mmBtn:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("Loot Codex: Farm Finder")
    GameTooltip:AddLine("|cffffffffLeft-click:|r open / close", 0.8, 0.8, 0.8)
    GameTooltip:AddLine("|cffffffffRight-click:|r switch NPCs / Spots", 0.8, 0.8, 0.8)
    GameTooltip:AddLine("|cffffffffDrag:|r move    |cffffffff/lc farmicon:|r hide", 0.8, 0.8, 0.8)
    GameTooltip:Show()
end)
mmBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

-- saved variables are loaded after this file runs: set the button up on login
local mmInit = CreateFrame("Frame")
mmInit:RegisterEvent("PLAYER_LOGIN")
mmInit:SetScript("OnEvent", function()
    InitFarmSettings()
    ApplyMinimapButton()
end)

function LootCodex_SetFarmMinimapButton(shown)
    InitFarmSettings()
    F.minimapHidden = not shown or nil
    ApplyMinimapButton()
end

function LootCodex_IsFarmMinimapButtonShown()
    InitFarmSettings()
    return not F.minimapHidden
end

function LootCodex_ToggleFarmMinimapButton()
    LootCodex_SetFarmMinimapButton(not LootCodex_IsFarmMinimapButtonShown())
    return LootCodex_IsFarmMinimapButtonShown()
end
end)
if not ok then
    NS.farmError = tostring(err)
    LootCodex_ToggleFarm = nil
end
