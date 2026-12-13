-- ============================================================================
-- SGJ Experience Tracker Plugin
-- ============================================================================

local addonName, _ = ...
local L = (_G.MSC and _G.MSC.L) or setmetatable({}, { __index = function(t, k) return k end })

-- Container API moved to C_Container on newer clients
local GetContainerNumSlots = C_Container and C_Container.GetContainerNumSlots or GetContainerNumSlots
local GetContainerItemLink = C_Container and C_Container.GetContainerItemLink or GetContainerItemLink

-- 1. Session State Variables
local sessionStartTime = 0
local sessionStarted = false
local totalXPGainedSession = 0
local lastXP = 0
local lastMaxXP = 1
local lastRested = 0

-- Specific Tracking
local killCount = 0
local killXPTotal = 0
local killBaseXPTotal = 0 -- Kill XP with the rested bonus stripped out

local questCount = 0
local questXPTotal = 0

-- Gear Judge Integration State
local lockedUpgrades = {}   -- Bag upgrades you're too low level to equip
local readyQuests = { count = 0, xp = 0, upgrades = 0, hasXPData = false }
local bandShift = nil       -- Upcoming leveling weight-band change
-- Sharpie's Leveling Guide (optional): its upcoming turn-ins, XP goal and chapter progress
local guideTurnins = { count = 0, xp = 0, notAccepted = 0 }
local guideGoal, guideChapter = nil, nil
local GUIDE_LOOKAHEAD = 10   -- steps
local gearScore = nil       -- Current character score from the main addon

local function GetMaxLevel()
    if GetMaxPlayerLevel then return GetMaxPlayerLevel() end
    return 60
end

local function IsAtMaxLevel()
    return UnitLevel("player") >= GetMaxLevel()
end

-- Full name (WoW Forever names have two parts; UnitName gives only the first).
local function GetCharKey()
    local MSC = _G.MSC
    if MSC and MSC.GetPlayerKey and MSC.GetCharacterName then return MSC:GetPlayerKey() end
    return (UnitName("player") or "?") .. "-" .. (GetRealmName() or "?")
end

-- The pre-fix key (first name only), so existing data carries over once.
local function LegacyCharKey()
    local MSC = _G.MSC
    return (UnitName("player") or "?") .. "-" .. (MSC and MSC.GetRealm and MSC.GetRealm() or GetRealmName() or "?")
end

-- Main addon (MSC) is a hard dependency, but it may not have weights until it finishes initializing
local function GetJudgeWeights()
    local MSC = _G.MSC
    if not MSC or not MSC.GetCurrentWeights then return nil end
    local ok, weights, specKey = pcall(MSC.GetCurrentWeights)
    if not ok or not weights then return nil end
    return weights, specKey
end

-- Builds a Lua pattern from a Blizzard format string (e.g. COMBATLOG_XPGAIN_FIRSTPERSON), so parsing works in every locale
local function FormatToPattern(fmt)
    if not fmt or fmt == "" then return nil end
    local p = fmt:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
    p = p:gsub("%%%%%d%%%$s", "(.-)"):gsub("%%%%%d%%%$d", "(%%d+)") -- Positional (%1$s)
    p = p:gsub("%%%%s", "(.-)"):gsub("%%%%d", "(%%d+)")
    -- Grammar tokens the game resolves when it prints the message: koKR particles
    -- ("|1이;가;", "|4을;를;") and plurals ("|4experience:experiences;"). The printed
    -- text holds only one of the forms, so the token becomes a wildcard (right
    -- after a captured name it is simply dropped, so the name takes the particle).
    p = p:gsub("%(%.%-%)|%d[^;:|]*;[^;|]*;", "(.-)"):gsub("%(%.%-%)|%d[^;|]*;", "(.-)")
    p = p:gsub("|%d[^;:|]*;[^;|]*;", ".-"):gsub("|%d[^;|]*;", ".-")
    return "^" .. p
end

local KILL_PATTERN = FormatToPattern(COMBATLOG_XPGAIN_FIRSTPERSON) or "^(.-) dies, you gain (%d+) experience"
local QUEST_PATTERN = FormatToPattern(ERR_QUEST_REWARD_EXP_I) or "^Experience gained: (%d+)"
local useTurnedInEvent = false

-- Global function to reset the tracker
function SGJ_ResetXPSession()
    sessionStartTime = GetTime()
    totalXPGainedSession = 0
    killCount = 0
    killXPTotal = 0
    killBaseXPTotal = 0
    questCount = 0
    questXPTotal = 0
    print("|cffa335ee[SGJ XP]|r " .. L["Session Tracker Reset."])
    if SGJ_ExperienceBar then
        SGJ_ExperienceBar:GetScript("OnEvent")(SGJ_ExperienceBar, "PLAYER_XP_UPDATE")
    end
end

-- 2. Create the Main Frame
local SGJ_XP = CreateFrame("Frame", "SGJ_ExperienceBar", UIParent, "BackdropTemplate")
SGJ_XP:SetPoint("BOTTOM", 0, 150)
SGJ_XP:EnableMouse(true)
SGJ_XP:SetMovable(true)
SGJ_XP:RegisterForDrag("LeftButton")

-- Add the actual backdrop so we can control background color/opacity
SGJ_XP:SetBackdrop({
    bgFile = "Interface\\Buttons\\WHITE8X8",
    edgeFile = "Interface\\Buttons\\WHITE8X8",
    edgeSize = 1
})
SGJ_XP:SetBackdropBorderColor(0, 0, 0, 1)

-- 3. Visuals: Status Bar Setup
SGJ_XP.RestedBar = CreateFrame("StatusBar", nil, SGJ_XP)
SGJ_XP.RestedBar:SetAllPoints()
SGJ_XP.RestedBar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
SGJ_XP.RestedBar:GetStatusBarTexture():SetHorizTile(false)
SGJ_XP.RestedBar:SetFrameLevel(SGJ_XP:GetFrameLevel() + 1)

-- Quest turn-in projection: where the bar lands if you hand in every completed quest
SGJ_XP.QuestBar = CreateFrame("StatusBar", nil, SGJ_XP)
SGJ_XP.QuestBar:SetAllPoints()
SGJ_XP.QuestBar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
SGJ_XP.QuestBar:GetStatusBarTexture():SetHorizTile(false)
SGJ_XP.QuestBar:SetFrameLevel(SGJ_XP.RestedBar:GetFrameLevel() + 1)

-- Leveling Guide projection: where the bar lands after the guide's next turn-ins (only with the guide loaded)
SGJ_XP.GuideBar = CreateFrame("StatusBar", nil, SGJ_XP)
SGJ_XP.GuideBar:SetAllPoints()
SGJ_XP.GuideBar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
SGJ_XP.GuideBar:GetStatusBarTexture():SetHorizTile(false)
SGJ_XP.GuideBar:Hide()

-- Order from the back: guide projection, quest projection, the rested strip, your XP. Rested is a thin strip along
-- the bottom (sized in UpdateTicks), so it no longer tints the projections drawn over it.
SGJ_XP.GuideBar:SetFrameLevel(SGJ_XP:GetFrameLevel() + 1)
SGJ_XP.QuestBar:SetFrameLevel(SGJ_XP:GetFrameLevel() + 2)
SGJ_XP.RestedBar:SetFrameLevel(SGJ_XP:GetFrameLevel() + 3)

SGJ_XP.Bar = CreateFrame("StatusBar", nil, SGJ_XP)
SGJ_XP.Bar:SetAllPoints()
SGJ_XP.Bar:SetFrameLevel(SGJ_XP:GetFrameLevel() + 4)

-- Leveling Guide XP goal ("reach level 12 before moving on"): a marker where that falls on this level
SGJ_XP.GoalMark = SGJ_XP.Bar:CreateTexture(nil, "OVERLAY", nil, 2)
SGJ_XP.GoalMark:SetColorTexture(0.25, 0.85, 1, 0.95)
SGJ_XP.GoalMark:SetWidth(2)
SGJ_XP.GoalMark:Hide()
SGJ_XP.Bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
SGJ_XP.Bar:GetStatusBarTexture():SetHorizTile(false)

-- 4. Visuals: Text Overlay
SGJ_XP.Text = SGJ_XP.Bar:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
SGJ_XP.Text:SetPoint("CENTER", SGJ_XP.Bar, "CENTER", 0, 0)
SGJ_XP.Text:SetShadowColor(0, 0, 0, 1)
SGJ_XP.Text:SetShadowOffset(1, -1)

-- 4b. Unlock Marker: icon of the best upgrade that unlocks at the next level
SGJ_XP.Unlock = CreateFrame("Frame", nil, SGJ_XP, "BackdropTemplate")
SGJ_XP.Unlock:SetPoint("LEFT", SGJ_XP, "RIGHT", 4, 0)
SGJ_XP.Unlock:SetBackdrop({ edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
SGJ_XP.Unlock:SetBackdropBorderColor(0.1, 1, 0.1, 1)
SGJ_XP.Unlock:EnableMouse(true)
SGJ_XP.Unlock.Icon = SGJ_XP.Unlock:CreateTexture(nil, "ARTWORK")
SGJ_XP.Unlock.Icon:SetPoint("TOPLEFT", 1, -1)
SGJ_XP.Unlock.Icon:SetPoint("BOTTOMRIGHT", -1, 1)
SGJ_XP.Unlock.Icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
SGJ_XP.Unlock.Arrow = SGJ_XP.Unlock:CreateTexture(nil, "OVERLAY")
SGJ_XP.Unlock.Arrow:SetSize(12, 12)
SGJ_XP.Unlock.Arrow:SetPoint("TOPRIGHT", 3, 3)
SGJ_XP.Unlock.Arrow:SetTexture("Interface\\AddOns\\SharpiesGearJudge\\Textures\\Upgrade.png")
SGJ_XP.Unlock:Hide()

-- 5. Create the Standalone Stats Box
local STATS_BOX_WIDTH = 300
local SGJ_Stats = CreateFrame("Frame", "SGJ_XPStatsBox", UIParent, "BackdropTemplate")
SGJ_Stats:SetSize(STATS_BOX_WIDTH, 215) -- Height follows the number of lines shown
SGJ_Stats:SetPoint("BOTTOMRIGHT", -50, 150)
SGJ_Stats:EnableMouse(true)
SGJ_Stats:SetMovable(true)
SGJ_Stats:RegisterForDrag("LeftButton")

-- Tooltip-style Background
SGJ_Stats:SetBackdrop({
    bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true, tileSize = 16, edgeSize = 16,
    insets = { left = 4, right = 4, top = 4, bottom = 4 }
})
SGJ_Stats:SetBackdropColor(0, 0, 0, 0.8)
SGJ_Stats:SetBackdropBorderColor(0.6, 0.6, 0.6, 1)

SGJ_Stats.Title = SGJ_Stats:CreateFontString(nil, "OVERLAY", "GameFontNormal")
SGJ_Stats.Title:SetPoint("TOP", 0, -10)
SGJ_Stats.Title:SetText(L["SGJ Experience"])

-- Tooltip-style double-line rows, created as needed (the box shows the same lines as the bar's tooltip)
SGJ_Stats.Lines = {}
local function GetStatsRow(i)
    if not SGJ_Stats.Lines[i] then
        local left = SGJ_Stats:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        left:SetJustifyH("LEFT")
        left:SetWordWrap(false)

        local right = SGJ_Stats:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        right:SetJustifyH("RIGHT")
        right:SetWordWrap(false)

        SGJ_Stats.Lines[i] = { left, right }
    end
    return SGJ_Stats.Lines[i][1], SGJ_Stats.Lines[i][2]
end

SGJ_Stats:SetScript("OnDragStart", function(self) if not SGJ_XP_DB.XPBarLocked and not InCombatLockdown() then self:StartMoving() end end)
SGJ_Stats:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relativePoint, xOfs, yOfs = self:GetPoint()
    SGJ_XP_DB.StatsBoxPosition = {point, relativePoint, xOfs, yOfs}
end)

-- Shift-Click to Reset (same as the bar)
SGJ_Stats:SetScript("OnMouseUp", function(self, button)
    if button == "LeftButton" and IsShiftKeyDown() then
        SGJ_ResetXPSession()
    end
end)

-- 6. Level-Up Alert ("Ding!" gear check)
local SGJ_Ding = CreateFrame("Button", "SGJ_XPDingAlert", UIParent, "BackdropTemplate")
SGJ_Ding:SetSize(320, 60)
SGJ_Ding:SetPoint("BOTTOM", SGJ_XP, "TOP", 0, 12)
SGJ_Ding:SetFrameStrata("HIGH")
SGJ_Ding:SetBackdrop({
    bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true, tileSize = 16, edgeSize = 16,
    insets = { left = 4, right = 4, top = 4, bottom = 4 }
})
SGJ_Ding:SetBackdropColor(0, 0, 0, 0.9)
SGJ_Ding:SetBackdropBorderColor(1, 0.82, 0, 1)
SGJ_Ding.Title = SGJ_Ding:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
SGJ_Ding.Title:SetPoint("TOP", 0, -10)
SGJ_Ding.Body = SGJ_Ding:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
SGJ_Ding.Body:SetPoint("TOP", SGJ_Ding.Title, "BOTTOM", 0, -6)
SGJ_Ding.Body:SetWidth(300)
SGJ_Ding.Body:SetJustifyH("CENTER")
SGJ_Ding.Hint = SGJ_Ding:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
SGJ_Ding.Hint:SetPoint("BOTTOM", 0, 8)
SGJ_Ding.Hint:SetText(L["Click to open bags  -  Right-click to dismiss"])
SGJ_Ding:RegisterForClicks("LeftButtonUp", "RightButtonUp")
SGJ_Ding:SetScript("OnClick", function(self, button)
    if button == "LeftButton" then
        if OpenAllBags then OpenAllBags() end
    end
    self:Hide()
end)
SGJ_Ding:Hide()

-- === Milestone Ticks Engine ===
SGJ_XP.TickFrames = {}
local function UpdateTicks()
    if not SGJ_XP then return end

    local width = SGJ_XP:GetWidth()
    local height = SGJ_XP:GetHeight()
    local numSegments = 20 -- Classic WoW uses 20 bubbles/brackets per level
    local step = width / numSegments

    for i = 1, numSegments - 1 do
        if not SGJ_XP.TickFrames[i] then
            local t = SGJ_XP.Bar:CreateTexture(nil, "OVERLAY")
            t:SetWidth(1)
            SGJ_XP.TickFrames[i] = t
        end

        local tick = SGJ_XP.TickFrames[i]
        tick:SetColorTexture(unpack(SGJ_XP_DB.TickColor))
        tick:SetHeight(height)
        tick:ClearAllPoints()
        tick:SetPoint("LEFT", SGJ_XP.Bar, "LEFT", step * i, 0)

        if SGJ_XP_DB and SGJ_XP_DB.ShowTicks then
            tick:Show()
        else
            tick:Hide()
        end
    end

    -- Rested: a strip along the bottom third of the bar
    SGJ_XP.RestedBar:ClearAllPoints()
    SGJ_XP.RestedBar:SetPoint("BOTTOMLEFT", SGJ_XP, "BOTTOMLEFT", 0, 0)
    SGJ_XP.RestedBar:SetPoint("BOTTOMRIGHT", SGJ_XP, "BOTTOMRIGHT", 0, 0)
    SGJ_XP.RestedBar:SetHeight(math.max(2, math.floor(height * 0.3 + 0.5)))

    -- Keep the unlock marker square with the bar
    local size = math.max(12, math.min(28, height))
    SGJ_XP.Unlock:SetSize(size, size)
end

-- Safely opens the WoW Color Picker across different client versions
local function OpenColorPicker(defaultR, defaultG, defaultB, defaultA, callback)
    local function OnColorChanged()
        local r, g, b = ColorPickerFrame:GetColorRGB()
        local a = defaultA

        -- Safely grab Alpha depending on which WoW Engine is running
        if ColorPickerFrame.HasOpacity then
            a = ColorPickerFrame:GetColorAlpha()
        elseif OpacitySliderFrame then
            a = OpacitySliderFrame:GetValue()
        end

        -- Fallback just in case Blizzard returns nil
        if not a then a = 1.0 end

        callback(r, g, b, a)
    end

    local function OnColorCanceled(previousValues)
        local r, g, b, a = unpack(previousValues)
        callback(r, g, b, a)
    end

    if ColorPickerFrame.SetupColorPickerAndShow then
        -- Modern Engine (Dragonflight / TBC Anniversary)
        local info = {
            r = defaultR, g = defaultG, b = defaultB, opacity = defaultA,
            hasOpacity = true,
            swatchFunc = OnColorChanged,
            opacityFunc = OnColorChanged,
            cancelFunc = function() OnColorCanceled({defaultR, defaultG, defaultB, defaultA}) end,
        }
        ColorPickerFrame:SetupColorPickerAndShow(info)
    else
        -- Legacy Engine (Fallback)
        ColorPickerFrame.func = OnColorChanged
        ColorPickerFrame.opacityFunc = OnColorChanged
        ColorPickerFrame.cancelFunc = OnColorCanceled
        ColorPickerFrame.previousValues = {defaultR, defaultG, defaultB, defaultA}
        ColorPickerFrame.hasOpacity = true
        ColorPickerFrame.opacity = defaultA
        ColorPickerFrame:SetColorRGB(defaultR, defaultG, defaultB)
        ColorPickerFrame:Show()
    end
end
-- ============================================================================
-- Core Logic Functions
-- ============================================================================

-- Function to handle the default Blizzard Bar safely across client versions
local function UpdateBlizzardBarVisibility()
    if not SGJ_XP_DB then return end

    -- Modern Client Backend (Dragonflight / TBC Anniversary)
    if StatusTrackingBarManager then
        if SGJ_XP_DB.HideBlizzardXP then
            StatusTrackingBarManager:Hide()
        else
            StatusTrackingBarManager:Show()
        end

    -- Older Client Backend (Fallback)
    elseif MainMenuExpBar then
        if SGJ_XP_DB.HideBlizzardXP then
            MainMenuExpBar:UnregisterAllEvents()
            MainMenuExpBar:Hide()
            if ReputationWatchBar then ReputationWatchBar:UnregisterAllEvents(); ReputationWatchBar:Hide() end
            if ExhaustionTick then ExhaustionTick:UnregisterAllEvents(); ExhaustionTick:Hide() end
        else
            MainMenuExpBar:RegisterEvent("PLAYER_ENTERING_WORLD")
            MainMenuExpBar:RegisterEvent("PLAYER_XP_UPDATE")
            MainMenuExpBar:RegisterEvent("PLAYER_LEVEL_UP")
            MainMenuExpBar:RegisterEvent("UPDATE_EXHAUSTION")
            if ReputationWatchBar then ReputationWatchBar:RegisterEvent("UPDATE_FACTION") end
            if ExhaustionTick then
                ExhaustionTick:RegisterEvent("PLAYER_ENTERING_WORLD")
                ExhaustionTick:RegisterEvent("PLAYER_XP_UPDATE")
                ExhaustionTick:RegisterEvent("UPDATE_EXHAUSTION")
                ExhaustionTick:RegisterEvent("PLAYER_LEVEL_UP")
            end
            TextStatusBar_UpdateTextString(MainMenuExpBar)
            MainMenuExpBar_Update()
        end
    end
end

-- Tracks XP math safely across level-ups
local function TrackXPGains()
    local currentXP = UnitXP("player") or 0
    local maxXP = UnitXPMax("player") or 1

    if currentXP > lastXP then
        local gained = currentXP - lastXP
        totalXPGainedSession = totalXPGainedSession + gained
    elseif currentXP < lastXP then
        -- The player leveled up: finish the old level using ITS max, not the new one
        local gained = (lastMaxXP - lastXP) + currentXP
        totalXPGainedSession = totalXPGainedSession + gained
    end

    lastXP = currentXP
    lastMaxXP = maxXP
end

-- ============================================================================
-- Gear Judge Integration
-- ============================================================================

-- Runs fn after `delay` seconds, restarting the countdown if called again first
local debounceTimers = {}
local function Debounce(key, delay, fn)
    if debounceTimers[key] then debounceTimers[key]:Cancel() end
    debounceTimers[key] = C_Timer.NewTimer(delay, function()
        debounceTimers[key] = nil
        fn()
    end)
end

-- Armor subclass each class trains at 40 (3 = Mail, 4 = Plate). The main addon's usable check treats
-- level 40 as "trained", so looking ahead from below 40 needs its own check.
local ARMOR_TRAINED_AT_40 = { WARRIOR = 4, PALADIN = 4, SHAMAN = 3, HUNTER = 3 }

-- Locked upgrades further than this many levels out aren't worth listing yet.
local UNLOCK_LOOKAHEAD_LEVELS = 5

-- Returns the score gain if SGJ judges `link` an upgrade, else nil.
-- `assumeUsable` skips the usable check for armor you'll train later.
local function GetUpgradeDelta(link, weights, specKey, assumeUsable)
    local MSC = _G.MSC
    local itemName, _, _, _, _, _, _, _, equipLoc = GetItemInfo(link)
    if not itemName or not equipLoc or equipLoc == "" or equipLoc == "INVTYPE_NON_EQUIP" then return nil end
    if not assumeUsable and not MSC.IsItemUsable(link) then return nil end
    local compSlot = MSC.GetComparisonSlot(link, equipLoc, weights, specKey)
    if not compSlot then return nil end
    local newScore, oldScore = MSC:EvaluateUpgrade(link, compSlot, weights, specKey)
    -- the core's upgrade threshold (the tooltip's), 0.01 if the core predates it
    if newScore and oldScore and newScore > (oldScore + (MSC.VERDICT_EPS or 0.01)) then
        return newScore - oldScore
    end
    return nil
end

-- Scans bags for upgrades with a level requirement above `fromLevel`.
-- Items you can now equip go in `ready`, the rest in `locked`. Both sorted soonest / biggest first.
local function ScanBagUpgrades(fromLevel)
    local locked, ready = {}, {}
    local weights, specKey = GetJudgeWeights()
    if not weights then return locked, ready end
    local level = UnitLevel("player")
    local _, playerClass = UnitClass("player")
    local trainedArmor = ARMOR_TRAINED_AT_40[playerClass]
    -- Skip anything you can't reach soon, or at all under this realm's level cap
    local horizon = math.min(level + UNLOCK_LOOKAHEAD_LEVELS, GetMaxLevel())

    for bag = 0, (NUM_BAG_SLOTS or 4) do
        for slot = 1, (GetContainerNumSlots(bag) or 0) do
            local link = GetContainerItemLink(bag, slot)
            if link then
                local _, _, _, _, minLevel, _, subTypeName, _, _, icon, _, classID, subClassID = GetItemInfo(link)
                -- Mail/Plate you can't wear until you train it at 40 unlocks at 40, whatever its own requirement
                local needsTraining = trainedArmor and fromLevel < 40 and classID == 4 and subClassID == trainedArmor
                local unlockLevel = minLevel and (needsTraining and math.max(minLevel, 40) or minLevel)
                if unlockLevel and unlockLevel > fromLevel and unlockLevel <= horizon then
                    local ok, delta = pcall(GetUpgradeDelta, link, weights, specKey, needsTraining and level < 40)
                    if ok and delta then
                        local entry = { link = link, icon = icon, minLevel = unlockLevel, delta = delta }
                        if needsTraining then entry.train = subTypeName end
                        table.insert(unlockLevel <= level and ready or locked, entry)
                    end
                end
            end
        end
    end

    local function Sort(a, b)
        if a.minLevel ~= b.minLevel then return a.minLevel < b.minLevel end
        return a.delta > b.delta
    end
    table.sort(locked, Sort)
    table.sort(ready, Sort)
    return locked, ready
end

-- Finds the leveling weight band you're about to move into (within 2 levels) and what changes.
-- Uses the class's raw LevelingWeights, so it's a preview: talents and caps still adjust the final numbers.
local function GetUpcomingBandShift()
    local MSC = _G.MSC
    local cls = MSC and MSC.CurrentClass
    if not cls or not cls.LevelingWeights then return nil end
    local _, specKey = GetJudgeWeights()
    if type(specKey) ~= "string" then return nil end

    local prefix, hi = specKey:match("^(.-)_%d+_(%d+)$")
    if not prefix or not cls.LevelingWeights[specKey] then return nil end
    hi = tonumber(hi)

    local levelsAway = (hi + 1) - UnitLevel("player")
    if levelsAway < 1 or levelsAway > 2 then return nil end

    local nextKey
    for key in pairs(cls.LevelingWeights) do
        local p, lo = key:match("^(.-)_(%d+)_%d+$")
        if p == prefix and tonumber(lo) == hi + 1 then nextKey = key; break end
    end
    if not nextKey then
        -- Some chains change name between bands (Paladin DPS: Leveling_41_51 -> Leveling_Ret_52_59).
        -- Use the profile that starts at the next band without continuing a chain of its own.
        local candidates = {}
        for key in pairs(cls.LevelingWeights) do
            local p, lo = key:match("^(.-)_(%d+)_%d+$")
            if p and tonumber(lo) == hi + 1 then
                local continuesChain = false
                for other in pairs(cls.LevelingWeights) do
                    local op, ohi = other:match("^(.-)_%d+_(%d+)$")
                    if op == p and tonumber(ohi) == hi then continuesChain = true; break end
                end
                if not continuesChain then table.insert(candidates, key) end
            end
        end
        if #candidates == 1 then nextKey = candidates[1] end
    end
    if not nextKey then return nil end

    local cur, nxt = cls.LevelingWeights[specKey], cls.LevelingWeights[nextKey]
    -- WoW Forever: weights follow per-level curves, and a band row is only the curve at the band's first
    -- level. Compare the weights in use now with the next band's at its first level (MSC:GetLevelingRow
    -- holds the level inside each band), and skip a band that only continues the same curve: nothing
    -- steps there. Small moves are left out (2026-11-16: a level 9 Rogue read "Spirit: now valued").
    local minRel = 0
    if MSC.IsForever and cls.LevelingCurves and MSC.GetLevelingRow then
        local function CurveOf(key)
            local role = key:match("^(.-)_%d+_%d+$")
            if not role then return nil end
            local alias = MSC.LevelingCurveAlias and MSC.LevelingCurveAlias[role]
            return cls.LevelingCurves[role] or (alias and cls.LevelingCurves[alias])
        end
        local c1, c2 = CurveOf(specKey), CurveOf(nextKey)
        if c1 and c1 == c2 then return nil end
        local okA, a = pcall(MSC.GetLevelingRow, MSC, cls, specKey)
        local okB, b = pcall(MSC.GetLevelingRow, MSC, cls, nextKey)
        if okA and type(a) == "table" then cur = a end
        if okB and type(b) == "table" then nxt = b end
        minRel = 0.1
    end
    local changes, seen = {}, {}
    local function Compare(stat)
        if seen[stat] then return end
        seen[stat] = true
        local a, b = tonumber(cur[stat]) or 0, tonumber(nxt[stat]) or 0
        local rel = (a ~= b) and math.abs(b - a) / math.max(math.abs(a), math.abs(b)) or 0
        if a ~= b and rel >= minRel then
            table.insert(changes, { stat = stat, from = a, to = b, rel = rel })
        end
    end
    for stat in pairs(cur) do Compare(stat) end
    for stat in pairs(nxt) do Compare(stat) end
    if #changes == 0 then return nil end -- Some bands are copies of the last; nothing to warn about
    table.sort(changes, function(x, y) return x.rel > y.rel end)

    local pretty = (MSC.PrettyNames and MSC.PrettyNames[nextKey]) or (cls.PrettyNames and cls.PrettyNames[nextKey]) or nextKey
    return { levelsAway = levelsAway, level = hi + 1, name = pretty, changes = changes }
end

-- Two decimals, trailing zeros dropped (0.85548 -> "0.86", 2.0 -> "2")
local function FormatWeight(v)
    local s = string.format("%.2f", v):gsub("0+$", ""):gsub("%.$", "")
    return s
end

local function FormatWeightChange(c)
    local name = _G.MSC.GetCleanStatName(c.stat)
    if c.to == 0 then return string.format(L["%s: |cffff5555no longer valued|r"], name) end
    if c.from == 0 then return string.format(L["%s: |cff55ff55now valued|r (%s)"], name, FormatWeight(c.to)) end
    local color = (c.to > c.from) and "|cff55ff55" or "|cffff5555"
    return string.format("%s: %s -> %s%s|r", name, FormatWeight(c.from), color, FormatWeight(c.to))
end

-- Sums completed quests in the log: XP (when the client exposes it) and rewards SGJ judges as upgrades.
-- Quests under collapsed headers aren't visible to the API, so they're skipped.
-- Two quest log APIs: the classic one (GetQuestLogTitle, SelectQuestLogEntry) and the modern
-- C_QuestLog one, which WoW Forever uses (it has no GetQuestLogTitle at all).
local lastQuestScanEnd = 0

-- Visits each completed quest with it selected, so the reward functions read that quest.
-- visit(questID) is called once per completed quest; questID can be nil on old clients.
local function ForEachCompletedQuest(visit)
    local QL = C_QuestLog
    if QL and QL.GetNumQuestLogEntries and QL.GetInfo and QL.IsComplete then
        local prev = QL.GetSelectedQuest and QL.GetSelectedQuest()
        for i = 1, QL.GetNumQuestLogEntries() do
            local info = QL.GetInfo(i)
            if info and not info.isHeader and info.questID and QL.IsComplete(info.questID) then
                if QL.SetSelectedQuest then QL.SetSelectedQuest(info.questID) end
                visit(info.questID)
            end
        end
        if QL.SetSelectedQuest and prev then QL.SetSelectedQuest(prev) end
        return true
    elseif GetNumQuestLogEntries and GetQuestLogTitle and SelectQuestLogEntry then
        local prev = GetQuestLogSelection and GetQuestLogSelection() or 0
        for i = 1, GetNumQuestLogEntries() do
            local _, _, _, isHeader, _, isComplete, _, questID = GetQuestLogTitle(i)
            if not isHeader and (isComplete == 1 or isComplete == true) then
                SelectQuestLogEntry(i)
                visit(questID)
            end
        end
        SelectQuestLogEntry(prev)
        return true
    end
    return false
end

local function ScanReadyQuests()
    local result = { count = 0, xp = 0, upgrades = 0, hasXPData = false }
    local weights, specKey = GetJudgeWeights()

    ForEachCompletedQuest(function(questID)
        result.count = result.count + 1

        if GetQuestLogRewardXP then
            -- Modern clients take the quest ID; classic ones read the selected quest
            local ok, xp = pcall(GetQuestLogRewardXP, questID)
            if not (ok and xp) then ok, xp = pcall(GetQuestLogRewardXP) end
            if ok and xp then
                result.xp = result.xp + xp
                result.hasXPData = true
            end
        end

        -- A choice counts once even if several choices are upgrades
        if weights and GetQuestLogItemLink then
            local hasUpgrade = false
            for _, rewardType in ipairs({ "choice", "reward" }) do
                local okN, num = pcall(rewardType == "choice" and GetNumQuestLogChoices or GetNumQuestLogRewards, questID)
                for j = 1, (okN and num or 0) do
                    local link = GetQuestLogItemLink(rewardType, j, questID)
                    if link then
                        local ok, delta = pcall(GetUpgradeDelta, link, weights, specKey)
                        if ok and delta then hasUpgrade = true end
                    end
                end
            end
            if hasUpgrade then result.upgrades = result.upgrades + 1 end
        end
    end)
    lastQuestScanEnd = GetTime()
    return result
end

-- The guide's next turn-ins that aren't ready yet (ready ones are in readyQuests): their XP from the quest log.
-- Quests the guide hands in but you haven't picked up yet can't be priced: counted apart.
local function ScanGuide()
    local api = _G.SharpiesLevelingGuideAPI
    local out = { count = 0, xp = 0, notAccepted = 0 }
    guideGoal, guideChapter = nil, nil
    if not (api and api.IsReady and api.IsReady()) then return out end
    local okG, goal = pcall(api.GetXPGoal)
    guideGoal = okG and goal or nil
    local okC, ch = pcall(api.GetChapterProgress)
    guideChapter = okC and ch or nil
    local okT, qids = pcall(api.GetUpcomingTurnins, GUIDE_LOOKAHEAD)
    if not (okT and qids) or #qids == 0 then return out end
    local want = {}
    for _, q in ipairs(qids) do want[q] = true end
    local QL = C_QuestLog
    local inLog = {}
    if QL and QL.GetNumQuestLogEntries and QL.GetInfo then
        local prev = QL.GetSelectedQuest and QL.GetSelectedQuest()
        for i = 1, QL.GetNumQuestLogEntries() do
            local info = QL.GetInfo(i)
            local q = info and not info.isHeader and info.questID
            if q and want[q] then
                inLog[q] = true
                if not (QL.IsComplete and QL.IsComplete(q)) and GetQuestLogRewardXP then
                    if QL.SetSelectedQuest then QL.SetSelectedQuest(q) end
                    local ok, xp = pcall(GetQuestLogRewardXP, q)
                    if not (ok and xp) then ok, xp = pcall(GetQuestLogRewardXP) end
                    if ok and xp and xp > 0 then
                        out.count = out.count + 1
                        out.xp = out.xp + xp
                    end
                end
            end
        end
        if QL.SetSelectedQuest and prev then QL.SetSelectedQuest(prev) end
    end
    for _, q in ipairs(qids) do
        if not inLog[q] then out.notAccepted = out.notAccepted + 1 end
    end
    return out
end

local function RefreshGearScore()
    local MSC = _G.MSC
    local weights, specKey = GetJudgeWeights()
    if not weights or not MSC.GetEquippedGear or not MSC.GetCachedCharacterScore then return end
    local ok, score = pcall(function()
        return MSC:GetCachedCharacterScore(MSC:GetEquippedGear(), weights, specKey)
    end)
    if not ok or not score then return end
    gearScore = score

    -- Per-level log. Re-baselines when the weight profile changes so the delta never compares two scales.
    SGJ_XP_DB.ScoreLog = SGJ_XP_DB.ScoreLog or {}
    -- a log saved while the game gave no realm name ("<name>-Local") moves to the real key (core 3.9.4)
    if MSC.MigrateLocalRealmKey then MSC.MigrateLocalRealmKey(SGJ_XP_DB.ScoreLog) end
    local charKey = GetCharKey()
    local legacy = LegacyCharKey()
    if not SGJ_XP_DB.ScoreLog[charKey] and legacy ~= charKey and SGJ_XP_DB.ScoreLog[legacy] then
        -- copy the log saved under the old first-name key (several characters may share it)
        local copy = {}
        for lvl, e in pairs(SGJ_XP_DB.ScoreLog[legacy]) do
            copy[lvl] = type(e) == "table" and { start = e.start, last = e.last, spec = e.spec } or e
        end
        SGJ_XP_DB.ScoreLog[charKey] = copy
    end
    SGJ_XP_DB.ScoreLog[charKey] = SGJ_XP_DB.ScoreLog[charKey] or {}
    local level = UnitLevel("player")
    local entry = SGJ_XP_DB.ScoreLog[charKey][level]
    if not entry or entry.spec ~= specKey then
        entry = { start = score, spec = specKey }
        SGJ_XP_DB.ScoreLog[charKey][level] = entry
    end
    -- The gear worn when the level started (2026-11-16): Forever's weights also move with the worn gear
    -- and with talent points, so the start score is re-scored with today's weights and only item
    -- swaps count. Kept for the current level only.
    if not entry.gear then
        entry.gear = {}
        for slot, link in pairs(MSC:GetEquippedGear()) do entry.gear[slot] = link end
        for lvl, e in pairs(SGJ_XP_DB.ScoreLog[charKey]) do
            if lvl ~= level and type(e) == "table" then e.gear = nil end
        end
    end
    local okStart, startScore = pcall(function()
        return MSC:GetCachedCharacterScore(entry.gear, weights, specKey, entry.gear)
    end)
    entry.startNow = okStart and startScore or nil
    entry.last = score
end

local function GetGearScoreGainThisLevel()
    local log = SGJ_XP_DB.ScoreLog and SGJ_XP_DB.ScoreLog[GetCharKey()]
    local entry = log and log[UnitLevel("player")]
    if not entry or not entry.last then return 0 end
    return entry.last - (entry.startNow or entry.start)
end

-- Calculates all tracking math so both the tooltip and the Box can use it
local function GetXPData()
    local currentXP = UnitXP("player") or 0
    local maxXP = UnitXPMax("player") or 1
    local remainingXP = maxXP - currentXP

    local timePlayed = (GetTime() - sessionStartTime) / 3600
    local xpPerHour = (timePlayed > 0) and (totalXPGainedSession / timePlayed) or 0

    local timeToLevelStr = L["Need data..."]
    if xpPerHour > 0 then
        local hoursToLevel = remainingXP / xpPerHour
        local h = math.floor(hoursToLevel)
        local m = math.floor((hoursToLevel - h) * 60)
        timeToLevelStr = string.format(L["%dh %dm"], h, m)
    end

    -- Calculate Averages
    local avgKillXP = (killCount > 0) and (killXPTotal / killCount) or 0
    local avgQuestXP = (questCount > 0) and (questXPTotal / questCount) or 0

    local killsToLevel = (avgKillXP > 0) and math.ceil(remainingXP / avgKillXP) or 0
    local questsToLevel = (avgQuestXP > 0) and math.ceil(remainingXP / avgQuestXP) or 0

    return currentXP, maxXP, remainingXP, xpPerHour, timeToLevelStr, avgKillXP, killsToLevel, avgQuestXP, questsToLevel, timePlayed
end

-- This session's XP per hour for other addons (the Leveling Guide shows it in its footer), nil until there is data
function SGJ_XP_GetXPPerHour()
    if not sessionStarted or totalXPGainedSession <= 0 or (GetTime() - sessionStartTime) < 60 then return nil end
    local _, _, _, xpPerHour = GetXPData()
    return xpPerHour
end

local function FormatDuration(hours)
    local h = math.floor(hours)
    local m = math.floor((hours - h) * 60 + 0.5)
    if h > 0 then return string.format(L["%dh %dm"], h, m) end
    return string.format(L["%d min"], math.max(1, m))
end

-- Rested XP doubles kill XP until the pool is spent, so it covers 2x its size in earned XP
local function GetRestedPlan(remainingXP)
    local restedXP = GetXPExhaustion() or 0
    if restedXP <= 0 then return nil end
    local coverage = (remainingXP > 0) and math.min(1, (restedXP * 2) / remainingXP) or 0
    local avgBase = (killCount > 0) and (killBaseXPTotal / killCount) or 0
    local kills = (avgBase > 0) and math.ceil(restedXP / avgBase) or nil
    return restedXP, coverage, kills
end

local function FormatQuestLine()
    local maxXP = UnitXPMax("player") or 1
    local one = (readyQuests.count == 1)
    if readyQuests.hasXPData then
        return string.format(one and L["%d quest = %.0f%% of a level"] or L["%d quests = %.0f%% of a level"], readyQuests.count, (readyQuests.xp / maxXP) * 100)
    end
    return string.format(one and L["%d quest"] or L["%d quests"], readyQuests.count)
end

-- Builds the lines shown in both the bar's tooltip and the stats box, so the two always match.
-- Entries: { left, right, lr, lg, lb, rr, rg, rb } for a double line, { text, r, g, b, single = true }, or { blank = true }.
local function BuildInfoLines()
    local lines = {}
    local function Double(left, right, lr, lg, lb, rr, rg, rb)
        table.insert(lines, { left, tostring(right), lr, lg, lb, rr or 1, rg or 1, rb or 1 })
    end
    local function Single(text, r, g, b) table.insert(lines, { text, nil, r, g, b, single = true }) end
    local function Blank() table.insert(lines, { blank = true }) end

    local current, maxXP, remaining, xpPerHour, timeToLevelStr, avgKillXP, killsToLevel, avgQuestXP, questsToLevel, timePlayed = GetXPData()

    Double(L["Current XP:"], string.format("%d / %d", current, maxXP), 1, 1, 1)
    Double(L["Remaining:"], remaining, 1, 1, 1)
    local restedXP, coverage, restedKills = GetRestedPlan(remaining)
    if restedXP then
        Double(L["Rested XP:"], string.format("%d (%.1f%%)", restedXP, (restedXP / maxXP) * 100), 0.2, 0.4, 1.0)
        local plan = string.format(L["Covers %.0f%% of this level"], coverage * 100)
        if restedKills then plan = plan .. string.format(L[" (~%d kills)"], restedKills) end
        Single(plan, 0.6, 0.7, 1.0)
    end
    Blank()

    local h = math.floor(timePlayed)
    local m = math.floor((timePlayed - h) * 60)
    local sec = math.floor(((timePlayed - h) * 3600) % 60)
    Double(L["Session Time:"], string.format(L["%dh %02dm %02ds"], h, m, sec), 0.8, 0.8, 0.8, 0.8, 0.8, 0.8)
    Double(L["Overall XP / Hour:"], string.format("%.0f", xpPerHour), 0.2, 1, 0.2)
    Double(L["Est. Time to Level:"], timeToLevelStr, 0.2, 0.8, 1)
    Blank()

    if killCount > 0 then
        Double(string.format(L["Kills (%d tracked):"], killCount), string.format(L["~%d to level"], killsToLevel), 1, 0.8, 0)
    else
        Double(L["Kills:"], L["Need data..."], 0.5, 0.5, 0.5)
    end

    if questCount > 0 then
        Double(string.format(L["Quests (%d tracked):"], questCount), string.format(L["~%d to level"], questsToLevel), 1, 0.8, 0)
    else
        Double(L["Quests:"], L["Need data..."], 0.5, 0.5, 0.5)
    end

    -- Completed quests waiting in the log
    if readyQuests.count > 0 then
        Blank()
        Double(L["Ready to Turn In:"], FormatQuestLine(), 1, 0.82, 0)
        if readyQuests.hasXPData and readyQuests.xp >= remaining then
            Single(L["Turning these in will level you up!"], 0.2, 1, 0.2)
        end
        if readyQuests.upgrades > 0 then
            Single(string.format(readyQuests.upgrades == 1 and L["%d of them rewards an upgrade"] or L["%d of them reward an upgrade"], readyQuests.upgrades), 0.2, 1, 0.2)
        end
    end

    -- Sharpie's Leveling Guide: upcoming turn-ins, its XP goal, the chapter
    if _G.SharpiesLevelingGuideAPI and (guideTurnins.count > 0 or guideTurnins.notAccepted > 0 or guideGoal or guideChapter) then
        Blank()
        Single(L["Leveling Guide"], 0.25, 0.85, 1)
        if guideTurnins.count > 0 or guideTurnins.notAccepted > 0 then
            local right = string.format(L["+%d XP (%.0f%% of a level)"], guideTurnins.xp, (guideTurnins.xp / maxXP) * 100)
            Double(string.format(L["Turn-ins, next %d steps:"], GUIDE_LOOKAHEAD), right, 1, 0.82, 0)
            if guideTurnins.notAccepted > 0 then
                Single(string.format(guideTurnins.notAccepted == 1 and L["+%d quest not picked up yet"] or L["+%d quests not picked up yet"], guideTurnins.notAccepted), 0.6, 0.6, 0.6)
            end
            -- only when the guide's turn-ins are what tips it (the ready ones say so on their own)
            if guideTurnins.xp > 0 and readyQuests.xp < remaining and readyQuests.xp + guideTurnins.xp >= remaining then
                Single(L["Those turn-ins level you up!"], 0.2, 1, 0.2)
            end
        end
        if guideGoal then
            local level = UnitLevel("player")
            local right
            if guideGoal.level == level then
                local need = math.max(0, (guideGoal.xp or 0) - current)
                right = string.format(L["%d XP to go"], need)
                if xpPerHour > 0 and need > 0 then right = right .. "  (~" .. FormatDuration(need / xpPerHour) .. ")" end
            elseif guideGoal.level == level + 1 then
                right = string.format(L["%d XP to go"], remaining + (guideGoal.xp or 0))
                if xpPerHour > 0 then right = right .. "  (~" .. FormatDuration((remaining + (guideGoal.xp or 0)) / xpPerHour) .. ")" end
            else
                right = string.format(L["%d levels away"], guideGoal.level - level)
            end
            Double(string.format(L["Guide goal: level %d"], guideGoal.level), right, 0.25, 0.85, 1)
        end
        if guideChapter then
            local right = string.format(L["%d steps left"], guideChapter.stepsLeft)
            if guideChapter.secondsPerStep then
                right = right .. "  (~" .. FormatDuration(guideChapter.stepsLeft * guideChapter.secondsPerStep / 3600) .. ")"
            end
            Double(L["Chapter:"], right, 0.8, 0.8, 0.8)
        end
    end

    -- Level-locked upgrades in your bags
    if SGJ_XP_DB.ShowUnlocks and #lockedUpgrades > 0 then
        Blank()
        Single(L["Upgrades Waiting in Your Bags"], 0.2, 1, 0.2)
        for i = 1, math.min(5, #lockedUpgrades) do
            local item = lockedUpgrades[i]
            local right = string.format(L["Lvl %d  |cff55ff55+%.1f|r"], item.minLevel, item.delta)
            if item.train then right = string.format(L["Train %s at %d  |cff55ff55+%.1f|r"], item.train, item.minLevel, item.delta) end
            Double(item.link, right, 1, 1, 1)
        end
        if #lockedUpgrades > 5 then
            Single(string.format(L["...and %d more"], #lockedUpgrades - 5), 0.6, 0.6, 0.6)
        end
    end

    -- Upcoming weight profile change
    if SGJ_XP_DB.ShowBandWarning and bandShift then
        Blank()
        local when = (bandShift.levelsAway == 1) and L["next level"] or string.format(L["in %d levels"], bandShift.levelsAway)
        Single(string.format(L["Stat Weights Change at %d (%s)"], bandShift.level, when), 1, 0.5, 0)
        Single(string.format(L["Likely profile: %s"], bandShift.name), 0.8, 0.8, 0.8)
        for i = 1, math.min(4, #bandShift.changes) do
            Single("  " .. FormatWeightChange(bandShift.changes[i]), 1, 1, 1)
        end
        Single(L["Items that are close calls now may re-rank."], 0.6, 0.6, 0.6)
    end

    -- Gear score progress
    if gearScore then
        Blank()
        local gain = GetGearScoreGainThisLevel()
        local gainColor = (gain > 0) and "|cff55ff55" or "|cff999999"
        Double(L["Gear Score:"], string.format(L["%.1f  %s(%+.1f this level)|r"], gearScore, gainColor, gain), 0.6, 0.8, 1)
    end

    Blank()
    Single(L["Shift-click to reset the session"], 0.5, 0.5, 0.5)
    return lines
end

-- Updates the Standalone Stats Box
local function UpdateStatsBox()
    if IsAtMaxLevel() or not SGJ_XP_DB.ShowStatsBox then
        SGJ_Stats:Hide()
        return
    else
        SGJ_Stats:Show()
    end

    -- Title Color matches the Normal Bar setting
    local r, g, b = unpack(SGJ_XP_DB.NormalColor or {0.6, 0.2, 0.9})
    SGJ_Stats.Title:SetTextColor(r, g, b)

    local lines = BuildInfoLines()
    local inner = STATS_BOX_WIDTH - 20
    local y = -30
    for i, entry in ipairs(lines) do
        local left, right = GetStatsRow(i)
        -- The box redraws every second but usually only the session time changes:
        -- leave rows whose content and position are the same as last time
        local row = SGJ_Stats.Lines[i]
        local sig = entry.blank and ("b" .. y) or (y .. "\1" .. tostring(entry[1]) .. "\1" .. tostring(entry[2]) .. "\1"
            .. tostring(entry[3]) .. "," .. tostring(entry[4]) .. "," .. tostring(entry[5]) .. "," .. tostring(entry[6]) .. "," .. tostring(entry[7]) .. "," .. tostring(entry[8]))
        if row.sig == sig then
            y = y - (entry.blank and 8 or 15)
        else
        row.sig = sig
        left:ClearAllPoints(); right:ClearAllPoints()
        left:SetText(""); right:SetText("")
        if entry.blank then
            y = y - 8
        else
            left:SetPoint("TOPLEFT", 10, y)
            right:SetPoint("TOPRIGHT", -10, y)
            left:SetTextColor(entry[3], entry[4], entry[5])
            if entry.single then
                left:SetWidth(inner)
                left:SetText(entry[1])
            else
                -- Right side sizes to its text (capped); the left side gets the rest and truncates
                right:SetWidth(0)
                right:SetText(entry[2])
                right:SetTextColor(entry[6], entry[7], entry[8])
                local rightWidth = math.min(right:GetStringWidth(), inner * 0.65)
                right:SetWidth(rightWidth)
                left:SetWidth(math.max(40, inner - rightWidth - 8))
                left:SetText(entry[1])
            end
            y = y - 15
        end
        end
    end

    -- Clear rows left over from a longer update
    for i = #lines + 1, #SGJ_Stats.Lines do
        SGJ_Stats.Lines[i][1]:SetText("")
        SGJ_Stats.Lines[i][2]:SetText("")
        SGJ_Stats.Lines[i].sig = nil
    end
    SGJ_Stats:SetHeight(-y + 10)
end

-- Makes the timers tick in real-time (Throttled to 1 update per second)
local timerUpdateDelay = 0
SGJ_Stats:SetScript("OnUpdate", function(self, elapsed)
    if not self:IsShown() then return end

    timerUpdateDelay = timerUpdateDelay + elapsed
    if timerUpdateDelay >= 1.0 then
        UpdateStatsBox()
        timerUpdateDelay = 0
    end
end)

local function UpdateUnlockMarker()
    local nextLevel = UnitLevel("player") + 1
    local item = lockedUpgrades[1]
    if SGJ_XP_DB.ShowUnlocks and SGJ_XP:IsShown() and item and item.minLevel == nextLevel then
        SGJ_XP.Unlock.Icon:SetTexture(item.icon)
        SGJ_XP.Unlock:Show()
    else
        SGJ_XP.Unlock:Hide()
    end
end

-- Updates the Visual Bar
local function UpdateBar()
    -- Auto-Hide During Combat: XP updates mid-fight must not bring the bar
    -- back; PLAYER_REGEN_ENABLED calls this again once combat ends
    if SGJ_XP_DB.HideInCombat and InCombatLockdown() then
        SGJ_XP:Hide()
        SGJ_XP.Unlock:Hide()
        SGJ_Stats:Hide()
        return
    end

    UpdateStatsBox() -- Ensure the box always updates alongside the bar

    if IsAtMaxLevel() or not SGJ_XP_DB.ShowXPBar then
        SGJ_XP:Hide()
        SGJ_XP.Unlock:Hide()
        return
    else
        SGJ_XP:Show()
    end

    local currXP = UnitXP("player") or 0
    local maxXP = UnitXPMax("player") or 1
    local restedXP = GetXPExhaustion() or 0

    SGJ_XP.Bar:SetMinMaxValues(0, maxXP)
    SGJ_XP.Bar:SetValue(currXP)
    SGJ_XP.RestedBar:SetMinMaxValues(0, maxXP)
    SGJ_XP.RestedBar:SetValue(math.min(maxXP, currXP + restedXP))
    if restedXP > 0 then
        SGJ_XP.Bar:SetStatusBarColor(unpack(SGJ_XP_DB.RestedColor))
        local r, g, b, a = unpack(SGJ_XP_DB.RestedColor)
        SGJ_XP.RestedBar:SetStatusBarColor(r, g, b, (a or 1) * 0.85)
        SGJ_XP.RestedBar:Show()
    else
        SGJ_XP.Bar:SetStatusBarColor(unpack(SGJ_XP_DB.NormalColor))
        SGJ_XP.RestedBar:Hide()
    end

    if SGJ_XP_DB.ShowQuestProjection and readyQuests.xp > 0 then
        SGJ_XP.QuestBar:SetMinMaxValues(0, maxXP)
        SGJ_XP.QuestBar:SetValue(math.min(maxXP, currXP + readyQuests.xp))
        SGJ_XP.QuestBar:SetStatusBarColor(unpack(SGJ_XP_DB.QuestColor))
        SGJ_XP.QuestBar:Show()
    else
        SGJ_XP.QuestBar:Hide()
    end

    -- the guide's next turn-ins, beyond the ready ones (a lighter shade of the quest colour)
    if SGJ_XP_DB.ShowQuestProjection and SGJ_XP_DB.ShowGuideProjection ~= false and guideTurnins.xp > 0 then
        SGJ_XP.GuideBar:SetMinMaxValues(0, maxXP)
        SGJ_XP.GuideBar:SetValue(math.min(maxXP, currXP + readyQuests.xp + guideTurnins.xp))
        SGJ_XP.GuideBar:SetStatusBarColor(unpack(SGJ_XP_DB.GuideColor or { 0.25, 0.85, 1.0, 0.45 }))
        SGJ_XP.GuideBar:Show()
    else
        SGJ_XP.GuideBar:Hide()
    end
    -- the guide's XP goal, when it falls on this level
    if guideGoal and guideGoal.level == UnitLevel("player") and (guideGoal.xp or 0) > currXP and maxXP > 0 then
        SGJ_XP.GoalMark:ClearAllPoints()
        SGJ_XP.GoalMark:SetHeight(SGJ_XP:GetHeight())
        SGJ_XP.GoalMark:SetPoint("LEFT", SGJ_XP.Bar, "LEFT", SGJ_XP:GetWidth() * math.min(1, guideGoal.xp / maxXP) - 1, 0)
        SGJ_XP.GoalMark:Show()
    else
        SGJ_XP.GoalMark:Hide()
    end

    local pct = (maxXP > 0) and ((currXP / maxXP) * 100) or 0
    local formatMode = SGJ_XP_DB and SGJ_XP_DB.XPTextFormat or "BOTH"

    if formatMode == "RAW" then
        SGJ_XP.Text:SetText(string.format("%d / %d", currXP, maxXP))
    elseif formatMode == "PERCENT" then
        SGJ_XP.Text:SetText(string.format("%.1f%%", pct))
    elseif formatMode == "BOTH" then
        SGJ_XP.Text:SetText(string.format("%d / %d  (%.1f%%)", currXP, maxXP, pct))
    else
        SGJ_XP.Text:SetText("")
    end
    SGJ_XP.Text:SetTextColor(unpack(SGJ_XP_DB.TextColor))

    UpdateUnlockMarker()
end

-- Rescans everything that depends on the main addon's scoring
local function RefreshGearData()
    if InCombatLockdown() then return end
    lockedUpgrades = ScanBagUpgrades(UnitLevel("player"))
    bandShift = GetUpcomingBandShift()
    RefreshGearScore()
    UpdateBar()
end

local function RefreshQuestData()
    if InCombatLockdown() then return end
    readyQuests = ScanReadyQuests()
    guideTurnins = ScanGuide()
    UpdateBar()
end

-- the Leveling Guide calls this when its step changes
function SGJ_XP_OnGuideChanged()
    Debounce("guide", 0.5, RefreshQuestData)
end

-- Level-up gear check: runs once the main addon has re-detected the new level's profile
local dingToken = 0
local function RunDingCheck(oldLevel, newLevel)
    -- A ding mid-fight: the full bag check waits for combat to end (like RefreshGearData).
    if InCombatLockdown() then
        local f = CreateFrame("Frame")
        f:RegisterEvent("PLAYER_REGEN_ENABLED")
        f:SetScript("OnEvent", function(self)
            self:UnregisterAllEvents()
            RunDingCheck(oldLevel, newLevel)
        end)
        return
    end
    local MSC = _G.MSC
    if MSC and MSC.BumpScoringRevision then MSC:BumpScoringRevision() end
    local locked, ready = ScanBagUpgrades(oldLevel)
    lockedUpgrades = locked
    bandShift = GetUpcomingBandShift()
    RefreshGearScore()
    UpdateBar()

    if not SGJ_XP_DB.DingAlert then return end

    local unspent = UnitCharacterPoints and UnitCharacterPoints("player") or 0
    local lines = {}
    if #ready > 0 then
        table.insert(lines, string.format(#ready > 1 and L["|cff55ff55%d upgrades now equippable|r"] or L["|cff55ff55%d upgrade now equippable|r"], #ready))
        print("|cffa335ee[SGJ XP]|r " .. string.format(L["Ding! Level %d unlocked these upgrades in your bags:"], newLevel))
        local trainNeeded
        for _, item in ipairs(ready) do
            local note = item.train and ("  |cffffd100" .. string.format(L["(train %s first)"], item.train) .. "|r") or ""
            print(string.format("   %s  |cff55ff55(+%.1f)|r%s", item.link, item.delta, note))
            trainNeeded = trainNeeded or item.train
        end
        if trainNeeded then
            table.insert(lines, string.format(L["|cffffd100Visit your trainer to learn %s|r"], trainNeeded))
        end
    end
    if unspent and unspent > 0 then
        table.insert(lines, string.format(unspent > 1 and L["|cffffd100%d unspent talent points|r (talents change your weights)"] or L["|cffffd100%d unspent talent point|r (talents change your weights)"], unspent))
    end
    if #lines == 0 then return end

    SGJ_Ding.Title:SetText(string.format(L["Ding! Level %d"], newLevel))
    SGJ_Ding.Body:SetText(table.concat(lines, "\n"))
    SGJ_Ding:SetHeight(50 + SGJ_Ding.Body:GetStringHeight() + 14)
    SGJ_Ding:ClearAllPoints()
    if SGJ_XP:IsShown() then
        SGJ_Ding:SetPoint("BOTTOM", SGJ_XP, "TOP", 0, 12)
    elseif SGJ_Stats:IsShown() then
        SGJ_Ding:SetPoint("BOTTOM", SGJ_Stats, "TOP", 0, 8)
    else
        SGJ_Ding:SetPoint("TOP", UIParent, "TOP", 0, -150)
    end
    SGJ_Ding:Show()
    -- Two dings close together: only the latest popup's timer hides it.
    dingToken = dingToken + 1
    local token = dingToken
    C_Timer.After(15, function() if token == dingToken then SGJ_Ding:Hide() end end)
end

-- Bar tooltip (same lines as the stats box)
local function ShowXPTooltip(owner)
    GameTooltip:SetOwner(owner, "ANCHOR_TOP")
    GameTooltip:AddLine(L["SGJ Experience"], unpack(SGJ_XP_DB.NormalColor))
    for _, entry in ipairs(BuildInfoLines()) do
        if entry.blank then
            GameTooltip:AddLine(" ")
        elseif entry.single then
            GameTooltip:AddLine(entry[1], entry[3], entry[4], entry[5])
        else
            GameTooltip:AddDoubleLine(entry[1], entry[2], entry[3], entry[4], entry[5], entry[6], entry[7], entry[8])
        end
    end
    GameTooltip:Show()
end

-- ============================================================================
-- Script & Event Handlers
-- ============================================================================

-- Dragging Frame
SGJ_XP:SetScript("OnDragStart", function(self)
    if not SGJ_XP_DB.XPBarLocked and not InCombatLockdown() then
        self:StartMoving()
    end
end)

SGJ_XP:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relativePoint, xOfs, yOfs = self:GetPoint()
    SGJ_XP_DB.Position = {point, relativePoint, xOfs, yOfs}
end)

-- Tooltip Display
SGJ_XP:SetScript("OnEnter", ShowXPTooltip)
SGJ_XP:SetScript("OnLeave", function(self) GameTooltip:Hide() end)

SGJ_XP.Unlock:SetScript("OnEnter", function(self)
    local item = lockedUpgrades[1]
    if not item then return end
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetHyperlink(item.link)
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(string.format(L["Unlocks at level %d: |cff55ff55+%.1f|r score"], item.minLevel, item.delta), 0.2, 1, 0.2)
    if item.train then GameTooltip:AddLine(string.format(L["Train %s at your class trainer first"], item.train), 1, 0.82, 0) end
    GameTooltip:Show()
end)
SGJ_XP.Unlock:SetScript("OnLeave", function(self) GameTooltip:Hide() end)

-- Click Actions (Shift-Click to Reset)
SGJ_XP:SetScript("OnMouseUp", function(self, button)
    if button == "LeftButton" and IsShiftKeyDown() then
        SGJ_ResetXPSession()
    end
end)

-- Main Event Router
SGJ_XP:RegisterEvent("ADDON_LOADED")
SGJ_XP:RegisterEvent("PLAYER_ENTERING_WORLD")
SGJ_XP:RegisterEvent("PLAYER_LOGOUT")
SGJ_XP:RegisterEvent("PLAYER_XP_UPDATE")
SGJ_XP:RegisterEvent("PLAYER_LEVEL_UP")
SGJ_XP:RegisterEvent("UPDATE_EXHAUSTION")
SGJ_XP:RegisterEvent("CHAT_MSG_COMBAT_XP_GAIN")
SGJ_XP:RegisterEvent("CHAT_MSG_SYSTEM")
SGJ_XP:RegisterEvent("PLAYER_REGEN_DISABLED")
SGJ_XP:RegisterEvent("PLAYER_REGEN_ENABLED")
SGJ_XP:RegisterEvent("BAG_UPDATE_DELAYED")
SGJ_XP:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
SGJ_XP:RegisterEvent("QUEST_LOG_UPDATE")
SGJ_XP:RegisterEvent("CHARACTER_POINTS_CHANGED")
-- QUEST_TURNED_IN carries the exact XP; older clients fall back to parsing chat
useTurnedInEvent = pcall(SGJ_XP.RegisterEvent, SGJ_XP, "QUEST_TURNED_IN")

SGJ_XP:SetScript("OnEvent", function(self, event, ...)
    if event == "ADDON_LOADED" then
        local loadedAddon = ...
        if loadedAddon == addonName then
            -- Initialize Database Variables (With New Additions)
            SGJ_XP_DB = SGJ_XP_DB or {}
            if SGJ_XP_DB.XPBarWidth == nil then SGJ_XP_DB.XPBarWidth = 400 end
            if SGJ_XP_DB.XPBarHeight == nil then SGJ_XP_DB.XPBarHeight = 18 end
            if SGJ_XP_DB.XPBarLocked == nil then SGJ_XP_DB.XPBarLocked = false end
            if SGJ_XP_DB.HideBlizzardXP == nil then SGJ_XP_DB.HideBlizzardXP = false end
            if SGJ_XP_DB.XPTextFormat == nil then SGJ_XP_DB.XPTextFormat = "BOTH" end
            if SGJ_XP_DB.BgOpacity == nil then SGJ_XP_DB.BgOpacity = 0.5 end
            if SGJ_XP_DB.HideInCombat == nil then SGJ_XP_DB.HideInCombat = false end
            if SGJ_XP_DB.ShowTicks == nil then SGJ_XP_DB.ShowTicks = true end
            if SGJ_XP_DB.NormalColor == nil then SGJ_XP_DB.NormalColor = {0.6, 0.2, 0.9, 1.0} end -- Purple
            if SGJ_XP_DB.RestedColor == nil then SGJ_XP_DB.RestedColor = {0.2, 0.4, 1.0, 1.0} end -- Blue
            if SGJ_XP_DB.TickColor == nil then SGJ_XP_DB.TickColor = {0.0, 0.0, 0.0, 0.8} end     -- Black
            if SGJ_XP_DB.TextColor == nil then SGJ_XP_DB.TextColor = {1.0, 1.0, 1.0, 1.0} end     -- White
            if SGJ_XP_DB.QuestColor == nil then SGJ_XP_DB.QuestColor = {1.0, 0.82, 0.0, 0.45} end -- Translucent Gold
            if SGJ_XP_DB.GuideColor == nil then SGJ_XP_DB.GuideColor = {0.25, 0.85, 1.0, 0.45} end -- Translucent sky blue (Leveling Guide)
            if SGJ_XP_DB.ShowXPBar == nil then SGJ_XP_DB.ShowXPBar = true end
            if SGJ_XP_DB.ShowStatsBox == nil then SGJ_XP_DB.ShowStatsBox = false end
            if SGJ_XP_DB.ShowUnlocks == nil then SGJ_XP_DB.ShowUnlocks = true end
            if SGJ_XP_DB.DingAlert == nil then SGJ_XP_DB.DingAlert = true end
            if SGJ_XP_DB.ShowBandWarning == nil then SGJ_XP_DB.ShowBandWarning = true end
            if SGJ_XP_DB.ShowQuestProjection == nil then SGJ_XP_DB.ShowQuestProjection = true end
            if SGJ_XP_DB.ShowGuideProjection == nil then SGJ_XP_DB.ShowGuideProjection = true end

            -- Apply Saved Data
            SGJ_XP:SetSize(SGJ_XP_DB.XPBarWidth, SGJ_XP_DB.XPBarHeight)
            SGJ_XP:SetBackdropColor(0, 0, 0, SGJ_XP_DB.BgOpacity)
            SGJ_Stats:SetBackdropColor(0, 0, 0, SGJ_XP_DB.BgOpacity) -- Apply opacity to the new box
            UpdateTicks()

            -- Load XP Bar Position
            if SGJ_XP_DB.Position then
                SGJ_XP:ClearAllPoints()
                local p = SGJ_XP_DB.Position
                SGJ_XP:SetPoint(p[1], UIParent, p[2], p[3], p[4])
            end

            -- Load Stats Box Position
            if SGJ_XP_DB.StatsBoxPosition then
                SGJ_Stats:ClearAllPoints()
                local p = SGJ_XP_DB.StatsBoxPosition
                SGJ_Stats:SetPoint(p[1], UIParent, p[2], p[3], p[4])
            end
        end

    elseif event == "PLAYER_ENTERING_WORLD" then
        -- Fires on every loading screen; only the first one starts the session.
        -- After a /reload, carry on the session saved at the reload (same character only).
        if not sessionStarted then
            sessionStarted = true
            sessionStartTime = GetTime()
            local _, isReload = ...
            local saved = SGJ_XP_DB and SGJ_XP_DB.ReloadSession
            if isReload and type(saved) == "table" and saved.guid == UnitGUID("player")
                and type(saved.start) == "number" and saved.start <= GetTime() then
                sessionStartTime = saved.start
                totalXPGainedSession = saved.xp or 0
                killCount, killXPTotal, killBaseXPTotal = saved.kills or 0, saved.killXP or 0, saved.killBaseXP or 0
                questCount, questXPTotal = saved.quests or 0, saved.questXP or 0
            end
            if SGJ_XP_DB then SGJ_XP_DB.ReloadSession = nil end
        end
        lastXP = UnitXP("player") or 0
        lastMaxXP = UnitXPMax("player") or 1
        lastRested = GetXPExhaustion() or 0
        UpdateBlizzardBarVisibility()
        UpdateBar()
        -- Give the main addon time to detect the spec before scoring
        Debounce("gear", 3, RefreshGearData)
        Debounce("quests", 3, RefreshQuestData)

    elseif event == "PLAYER_LOGOUT" then
        -- Also fires on /reload; only a reload reads this back (see PLAYER_ENTERING_WORLD)
        if SGJ_XP_DB and sessionStarted then
            SGJ_XP_DB.ReloadSession = {
                guid = UnitGUID("player"), start = sessionStartTime, xp = totalXPGainedSession,
                kills = killCount, killXP = killXPTotal, killBaseXP = killBaseXPTotal,
                quests = questCount, questXP = questXPTotal,
            }
        end

    elseif event == "PLAYER_XP_UPDATE" then
        TrackXPGains()
        UpdateBar()

    elseif event == "PLAYER_LEVEL_UP" then
        local newLevel = ...
        local oldLevel = UnitLevel("player")
        newLevel = tonumber(newLevel) or (oldLevel + 1)
        if oldLevel >= newLevel then oldLevel = newLevel - 1 end
        UpdateBar()
        -- UnitLevel still reports the old level during this event
        C_Timer.After(1.5, function() RunDingCheck(oldLevel, newLevel) end)

    elseif event == "UPDATE_EXHAUSTION" then
        lastRested = GetXPExhaustion() or 0
        UpdateBar()

    elseif event == "CHAT_MSG_COMBAT_XP_GAIN" then
        local text = ...
        local _, gainedXP = string.match(text, KILL_PATTERN)
        local amount = tonumber(gainedXP)
        if amount then
            -- Rested kills print "(+N exp Rested bonus)"; strip it so rested math uses base XP
            local base = amount
            local bonus = tonumber((text:match("%((.-)%)") or ""):match("(%d+)") or "")
            if bonus and lastRested > 0 and bonus < amount then base = amount - bonus end
            killXPTotal = killXPTotal + amount
            killBaseXPTotal = killBaseXPTotal + base
            killCount = killCount + 1
        end
        lastRested = GetXPExhaustion() or 0

    elseif event == "QUEST_TURNED_IN" then
        local _, xpReward = ...
        xpReward = tonumber(xpReward)
        if xpReward and xpReward > 0 then
            questXPTotal = questXPTotal + xpReward
            questCount = questCount + 1
        end
        Debounce("gear", 1, RefreshGearData) -- Rewards land in your bags

    elseif event == "CHAT_MSG_SYSTEM" then
        if useTurnedInEvent then return end
        local text = ...
        local gainedXP = string.match(text, QUEST_PATTERN)
        if gainedXP then
            local amount = tonumber(gainedXP)
            questXPTotal = questXPTotal + amount
            questCount = questCount + 1
        end

    elseif event == "BAG_UPDATE_DELAYED" then
        Debounce("gear", 1, RefreshGearData)

    elseif event == "PLAYER_EQUIPMENT_CHANGED" or event == "CHARACTER_POINTS_CHANGED" then
        Debounce("gear", 1, RefreshGearData)

    elseif event == "QUEST_LOG_UPDATE" then
        -- Our own scan selects quest log entries; ignore the echo so we don't loop
        if GetTime() - lastQuestScanEnd < 0.5 then return end
        Debounce("quests", 1, RefreshQuestData)

    elseif event == "PLAYER_REGEN_DISABLED" then
        if SGJ_XP_DB.HideInCombat then
            SGJ_XP:Hide()
            SGJ_XP.Unlock:Hide()
            SGJ_Stats:Hide()
        end
    elseif event == "PLAYER_REGEN_ENABLED" then
        UpdateBar() -- Handles showing both safely
        -- Catch up on anything skipped while in combat
        Debounce("gear", 1, RefreshGearData)
        Debounce("quests", 1, RefreshQuestData)
    end
end)

-- ============================================================================
-- SGJ Dynamic Tab Integration
-- ============================================================================

-- Layout: bar and display toggles (left) | size, opacity and colours (centre) | Gear Judge integration (right)
local XP_LEFT_W, XP_RIGHT_W = 250, 250

local function BuildXPOptionsTab(parent)
    local f = CreateFrame("Frame", nil, parent)
    f:SetAllPoints()
    f:Hide()

    -- Columns
    local LeftCol = CreateFrame("Frame", nil, f)
    LeftCol:SetPoint("TOPLEFT"); LeftCol:SetPoint("BOTTOMLEFT"); LeftCol:SetWidth(XP_LEFT_W)
    local R = CreateFrame("Frame", nil, f)
    R:SetPoint("TOPRIGHT"); R:SetPoint("BOTTOMRIGHT"); R:SetWidth(XP_RIGHT_W)
    local C = CreateFrame("Frame", nil, f)
    C:SetPoint("TOPLEFT", LeftCol, "TOPRIGHT"); C:SetPoint("BOTTOMRIGHT", R, "BOTTOMLEFT")
    -- Theme from the core when present, else the old gold/grey look
    local T = _G.MSC and _G.MSC.Theme
    local TEXT, MUTED = (T and T.Text) or {0.9, 0.9, 0.9}, (T and T.Muted) or {0.6, 0.6, 0.6}
    local function Heading(fs, color, width)
        if _G.MSC and _G.MSC.StyleHeading and T then _G.MSC.StyleHeading(fs, color, width) else fs:SetTextColor(1, 0.82, 0) end
    end
    local HGAP = T and -8 or -3 -- room for the heading underline

    for _, col in ipairs({ LeftCol, R }) do
        local shade = col:CreateTexture(nil, "BACKGROUND"); shade:SetAllPoints()
        if T then shade:SetColorTexture(T.Panel[1], T.Panel[2], T.Panel[3], 0.5) else shade:SetColorTexture(0, 0, 0, 0.25) end
    end
    local function Divider(col, side)
        local t = col:CreateTexture(nil, "BORDER"); t:SetColorTexture(unpack((T and T.Edge) or {1, 1, 1, 0.08})); t:SetWidth(1)
        t:SetPoint("TOP" .. side, 0, 0); t:SetPoint("BOTTOM" .. side, 0, 0)
    end
    Divider(LeftCol, "RIGHT"); Divider(R, "LEFT")

    local function Header(parentCol, text, sub, color)
        local h = parentCol:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        h:SetPoint("TOPLEFT", 14, -12); h:SetText(text); Heading(h, color, parentCol:GetWidth() - 28)
        local s = parentCol:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        s:SetPoint("TOPLEFT", h, "BOTTOMLEFT", 0, HGAP); s:SetText(sub); s:SetTextColor(unpack(MUTED))
        s:SetWidth(parentCol:GetWidth() - 28); s:SetJustifyH("LEFT")
        return s
    end

    -- A checkbox in a column, under the given anchor; long labels wrap inside the column
    local function Check(parentCol, label, checked, anchor, onClick)
        local box = CreateFrame("CheckButton", nil, parentCol, "ChatConfigCheckButtonTemplate")
        box:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -10)
        box.Text:SetText(label); box.Text:SetTextColor(unpack(TEXT))
        box.Text:SetWidth(parentCol:GetWidth() - 60); box.Text:SetJustifyH("LEFT")
        box:SetChecked(checked)
        box:SetScript("OnClick", onClick)
        return box
    end

    -- ==========================================
    -- LEFT: BAR AND DISPLAY
    -- ==========================================
    local leftSub = Header(LeftCol, L["Experience Tracker"], L["What the XP bar shows and when."], "Gold")

    -- 1. Lock Checkbox
    local LockBox = Check(LeftCol, L["Lock Frames"], SGJ_XP_DB.XPBarLocked, leftSub,
        function(self) SGJ_XP_DB.XPBarLocked = self:GetChecked() end)

    -- 2. Hide Blizzard Bar Checkbox
    local HideBlizzBox = Check(LeftCol, L["Hide Blizzard XP Bar"], SGJ_XP_DB.HideBlizzardXP, LockBox,
        function(self) SGJ_XP_DB.HideBlizzardXP = self:GetChecked(); UpdateBlizzardBarVisibility() end)

	-- Show XP Bar Toggle
    local ShowBarBox = Check(LeftCol, L["Show Main XP Bar"], SGJ_XP_DB.ShowXPBar, HideBlizzBox,
        function(self) SGJ_XP_DB.ShowXPBar = self:GetChecked(); UpdateBar() end)

    -- Show Stats Box Toggle
    local ShowStatsBox = Check(LeftCol, L["Show Standalone Stats Box"], SGJ_XP_DB.ShowStatsBox, ShowBarBox,
        function(self) SGJ_XP_DB.ShowStatsBox = self:GetChecked(); UpdateBar() end)

    -- 3. Auto-Hide in Combat Checkbox
    local CombatBox = Check(LeftCol, L["Auto-Hide During Combat"], SGJ_XP_DB.HideInCombat, ShowStatsBox,
        function(self) SGJ_XP_DB.HideInCombat = self:GetChecked() end)

    -- 4. Milestone Ticks Checkbox
    local TicksBox = Check(LeftCol, L["Show 20-Segment Brackets (Classic Style)"], SGJ_XP_DB.ShowTicks, CombatBox,
        function(self)
            SGJ_XP_DB.ShowTicks = self:GetChecked()
            UpdateTicks() -- Redraws immediately
        end)

    -- 5. Cycle Text Format Button
    local FormatBtn = CreateFrame("Button", nil, LeftCol, "UIPanelButtonTemplate")
    FormatBtn:SetSize(160, 25)
    FormatBtn:SetPoint("TOPLEFT", TicksBox, "BOTTOMLEFT", 0, -20)
    local formatCycle = {"BOTH", "RAW", "PERCENT", "NONE"}

    local function UpdateFormatBtn() FormatBtn:SetText(string.format(L["Text: %s"], L[SGJ_XP_DB.XPTextFormat or "BOTH"])) end
    UpdateFormatBtn()

    FormatBtn:SetScript("OnClick", function()
        local current = SGJ_XP_DB.XPTextFormat
        local nextIdx = 1
        for i, v in ipairs(formatCycle) do if v == current then nextIdx = (i % #formatCycle) + 1 break end end
        SGJ_XP_DB.XPTextFormat = formatCycle[nextIdx]
        UpdateFormatBtn(); UpdateBar()
    end)
    FormatBtn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT"); GameTooltip:SetText(L["Bar Text"])
        GameTooltip:AddLine(L["Click to cycle: both, raw XP, percent, or none."], 1, 1, 1)
        GameTooltip:Show()
    end)
    FormatBtn:SetScript("OnLeave", GameTooltip_Hide)

    -- ==========================================
    -- CENTRE: SIZE, OPACITY AND COLOURS
    -- ==========================================
    local centerW = 830 - XP_LEFT_W - XP_RIGHT_W
    local sliderW = centerW - 60

    local lookHdr = C:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    lookHdr:SetPoint("TOPLEFT", 20, -12); lookHdr:SetText(L["Size and Look"]); Heading(lookHdr, "Blue", centerW - 40)

    -- 6. Width Slider
    local WidthSlider = CreateFrame("Slider", "SGJ_XPWidthSlider", C, "OptionsSliderTemplate")
    WidthSlider:SetWidth(sliderW)
    WidthSlider:SetPoint("TOPLEFT", lookHdr, "BOTTOMLEFT", 10, -34)
    WidthSlider:SetMinMaxValues(100, 1000); WidthSlider:SetValueStep(5); WidthSlider:SetObeyStepOnDrag(true)
    _G[WidthSlider:GetName() .. 'Low']:SetText('100'); _G[WidthSlider:GetName() .. 'High']:SetText('1000')
    _G[WidthSlider:GetName() .. 'Text']:SetText(string.format(L["Bar Width: %spx"], SGJ_XP_DB.XPBarWidth))
    WidthSlider:SetValue(SGJ_XP_DB.XPBarWidth)

    WidthSlider:SetScript("OnValueChanged", function(self, value)
        _G[self:GetName() .. 'Text']:SetText(string.format(L["Bar Width: %spx"], value))
        if SGJ_ExperienceBar then
            SGJ_ExperienceBar:SetWidth(value)
            UpdateTicks() -- Redraw the brackets so they space out evenly!
        end
        SGJ_XP_DB.XPBarWidth = value
    end)

    -- 7. Height Slider
    local HeightSlider = CreateFrame("Slider", "SGJ_XPHeightSlider", C, "OptionsSliderTemplate")
    HeightSlider:SetWidth(sliderW)
    HeightSlider:SetPoint("TOPLEFT", WidthSlider, "BOTTOMLEFT", 0, -40)
    HeightSlider:SetMinMaxValues(5, 50); HeightSlider:SetValueStep(1); HeightSlider:SetObeyStepOnDrag(true)
    _G[HeightSlider:GetName() .. 'Low']:SetText('5'); _G[HeightSlider:GetName() .. 'High']:SetText('50')
    _G[HeightSlider:GetName() .. 'Text']:SetText(string.format(L["Bar Height: %spx"], SGJ_XP_DB.XPBarHeight))
    HeightSlider:SetValue(SGJ_XP_DB.XPBarHeight)

    HeightSlider:SetScript("OnValueChanged", function(self, value)
        _G[self:GetName() .. 'Text']:SetText(string.format(L["Bar Height: %spx"], value))
        if SGJ_ExperienceBar then
            SGJ_ExperienceBar:SetHeight(value)
            UpdateTicks() -- Make the bracket lines stretch to fit the new height
        end
        SGJ_XP_DB.XPBarHeight = value
    end)

    -- 8. Background Opacity Slider
    local OpacitySlider = CreateFrame("Slider", "SGJ_XPOpacitySlider", C, "OptionsSliderTemplate")
    OpacitySlider:SetWidth(sliderW)
    OpacitySlider:SetPoint("TOPLEFT", HeightSlider, "BOTTOMLEFT", 0, -40)
    OpacitySlider:SetMinMaxValues(0, 1); OpacitySlider:SetValueStep(0.1); OpacitySlider:SetObeyStepOnDrag(true)
    _G[OpacitySlider:GetName() .. 'Low']:SetText('0%'); _G[OpacitySlider:GetName() .. 'High']:SetText('100%')
    _G[OpacitySlider:GetName() .. 'Text']:SetText(string.format(L["Background Opacity: %s%%"], SGJ_XP_DB.BgOpacity * 100))
    OpacitySlider:SetValue(SGJ_XP_DB.BgOpacity)

    OpacitySlider:SetScript("OnValueChanged", function(self, value)
        _G[self:GetName() .. 'Text']:SetText(string.format(L["Background Opacity: %s%%"], value * 100))
        if SGJ_ExperienceBar then SGJ_ExperienceBar:SetBackdropColor(0, 0, 0, value) end
        if SGJ_Stats then SGJ_Stats:SetBackdropColor(0, 0, 0, value) end
        SGJ_XP_DB.BgOpacity = value
    end)

    -- Slider labels in theme text, range ends muted
    if T then
        for _, s in ipairs({ WidthSlider, HeightSlider, OpacitySlider }) do
            local n = s:GetName()
            _G[n .. 'Text']:SetTextColor(unpack(TEXT)); _G[n .. 'Low']:SetTextColor(unpack(MUTED)); _G[n .. 'High']:SetTextColor(unpack(MUTED))
        end
    end

	-- Helper function to create uniform color buttons
    local function CreateColorSwatch(name, dbKey, anchorFrame, xOff, yOff, updateAction)
        local btn = CreateFrame("Button", nil, C)
        btn:SetSize(20, 20)
        btn:SetPoint("TOPLEFT", anchorFrame, "BOTTOMLEFT", xOff, yOff)

        -- The solid color square
        btn.ColorTex = btn:CreateTexture(nil, "ARTWORK")
        btn.ColorTex:SetPoint("TOPLEFT", 2, -2); btn.ColorTex:SetPoint("BOTTOMRIGHT", -2, 2)
        btn.ColorTex:SetColorTexture(unpack(SGJ_XP_DB[dbKey]))

        -- The Blizzard border for swatches
        btn.Border = btn:CreateTexture(nil, "BACKGROUND")
        btn.Border:SetTexture("Interface\\ChatFrame\\ChatFrameColorSwatch")
        btn.Border:SetPoint("CENTER")
        btn.Border:SetSize(24, 24)
        if T then btn.Border:SetColorTexture(T.Edge[1], T.Edge[2], T.Edge[3], 0.35); btn.Border:SetSize(18, 18) end -- flat 1px frame round the colour

        btn.Text = btn:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        btn.Text:SetPoint("LEFT", btn, "RIGHT", 5, 0)
        btn.Text:SetText(name); if T then btn.Text:SetTextColor(unpack(TEXT)) end

        btn:SetScript("OnClick", function()
            local r, g, b, a = unpack(SGJ_XP_DB[dbKey])
            OpenColorPicker(r, g, b, a, function(newR, newG, newB, newA)
                -- Save it
                SGJ_XP_DB[dbKey] = {newR, newG, newB, newA}
                -- Update the button visually
                btn.ColorTex:SetColorTexture(newR, newG, newB, newA)
                -- Trigger the live update on the bar
                updateAction()
            end)
        end)
        return btn
    end

    -- Colours, one list under the sliders
    local colorHdr = C:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    colorHdr:SetPoint("TOPLEFT", OpacitySlider, "BOTTOMLEFT", -10, -30); colorHdr:SetText(L["Colors"]); Heading(colorHdr, "Purple", centerW - 40)
    local cNormal = CreateColorSwatch(L["Normal Bar Color"], "NormalColor", colorHdr, 2, HGAP - 9, UpdateBar)
    local cRested = CreateColorSwatch(L["Rested Bar Color"], "RestedColor", cNormal, 0, -12, UpdateBar)
    local cQuest = CreateColorSwatch(L["Quest Turn-In Color"], "QuestColor", cRested, 0, -12, UpdateBar)
    local cAbove = cQuest
    if _G.SharpiesLevelingGuideAPI then
        cAbove = CreateColorSwatch(L["Leveling Guide Turn-In Color"], "GuideColor", cQuest, 0, -12, UpdateBar)
    end
    local cTicks = CreateColorSwatch(L["Milestone Ticks"], "TickColor", cAbove, 0, -12, UpdateTicks)
    CreateColorSwatch(L["Text Color"], "TextColor", cTicks, 0, -12, UpdateBar)

    -- ==========================================
    -- RIGHT: GEAR JUDGE INTEGRATION
    -- ==========================================
    local rightSub = Header(R, L["Gear Judge Integration"], L["Gear hints on the XP bar and at level-up."], "Green")

    local function CreateGearToggle(label, dbKey, anchor, onChange)
        return Check(R, label, SGJ_XP_DB[dbKey], anchor, function(self)
            SGJ_XP_DB[dbKey] = self:GetChecked()
            if onChange then onChange() end
        end)
    end

    local UnlocksBox = CreateGearToggle(L["Show Level-Locked Upgrades"], "ShowUnlocks", rightSub, UpdateBar)
    local DingBox = CreateGearToggle(L["Level-Up Gear Alert"], "DingAlert", UnlocksBox)
    local BandBox = CreateGearToggle(L["Warn Before Weights Change"], "ShowBandWarning", DingBox)
    local QuestBox = CreateGearToggle(L["Show Quest Turn-In Projection"], "ShowQuestProjection", BandBox, UpdateBar)
    -- only with Sharpie's Leveling Guide loaded: its next turn-ins on the bar
    if _G.SharpiesLevelingGuideAPI then
        CreateGearToggle(L["Show Leveling Guide Turn-Ins"], "ShowGuideProjection", QuestBox, UpdateBar)
    end

    _G.MSC.ViewXPTracker = f
end

-- Wait for the core addon to load, then inject our tab
local TabInjector = CreateFrame("Frame")
TabInjector:RegisterEvent("PLAYER_LOGIN")
TabInjector:SetScript("OnEvent", function()
    if _G.MSC and _G.MSC.RegisterPluginTab then
        -- Adds a 5th button to your main sidebar!
        _G.MSC.RegisterPluginTab(
            L["XP Tracker"],                                -- Hover text for the sidebar button
            "Interface\\Icons\\Spell_Holy_MagicalSentry",   -- Uses the cool purple magic eye icon
            BuildXPOptionsTab,                              -- The function we just wrote above
            "ViewXPTracker"                                 -- The string key linking to the frame
        )
    end
    -- The Gear Judge Home page's card (core 3.12.0): XP, rested XP and, once the session has some XP, the pace
    if _G.MSC and _G.MSC.AddHomeBlock then
        _G.MSC.AddHomeBlock({ key = "xp", title = L["XP Tracker"], color = "Blue", order = 50, icon = "Interface\\Icons\\Spell_Holy_MagicalSentry", update = function(card)
            if IsAtMaxLevel() then return false end
            local current, maxXP, remaining, xpPerHour, timeToLevelStr = GetXPData()
            local rested = GetXPExhaustion and GetXPExhaustion()
            local text = string.format("%d / %d (%.0f%%)", current, maxXP, maxXP > 0 and current / maxXP * 100 or 0)
            -- 1.3.0 with core 3.12.0: XP as a bar, rested XP as the lighter piece after it
            if card.Bar then card:Bar(L["Current XP:"], current, maxXP, text, rested) else card:Line(L["Current XP:"], text) end
            card:Line(L["Remaining:"], tostring(remaining))
            if rested and rested > 0 then card:Line(L["Rested XP:"], tostring(rested)) end
            if SGJ_XP_GetXPPerHour() then
                card:Line(L["Overall XP / Hour:"], string.format("%.0f", xpPerHour))
                card:Line(L["Est. Time to Level:"], timeToLevelStr)
            end
            return true
        end })
    end
    -- The Gear Judge minimap button's tooltip (core 3.12.0): XP to the next level and, once this session has
    -- some XP to go on, how long that takes at its pace.
    if _G.MSC and _G.MSC.AddLauncherTooltipLines then
        _G.MSC.AddLauncherTooltipLines(function(tooltip)
            if IsAtMaxLevel() then return end
            local _, _, remaining, _, timeToLevelStr = GetXPData()
            tooltip:AddDoubleLine(L["XP Tracker"], string.format(L["%d XP to go"], remaining), 1, 1, 1, 0.6, 0.8, 1)
            if SGJ_XP_GetXPPerHour() then
                tooltip:AddDoubleLine(L["Est. Time to Level:"], timeToLevelStr, 0.8, 0.8, 0.8, 0.6, 0.8, 1)
            end
        end)
    end
end)
