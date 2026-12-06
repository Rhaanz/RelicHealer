print("RelicHealer: file loaded")

-- RelicHealer: step 20 - test mode + separate (decoupled) pet frame

local PARTY_UNITS = { "player", "party1", "party2", "party3", "party4" }
local FOCUS_GAP = 8
local MAX_AURAS = 6
local MAX_RAID_AURAS = 3
local MAX_DEBUFFS = 4

local bars = {}        -- every bar (party + focus + raid + pets)
local partyBars = {}
local raidBars = {}
local petPartyBars = {}
local petRaidBars = {}
local petBarsBuilt = false
local focusBar
local byUnit = {}
local raidSelf         -- the raid bar that is you
local db
local pendingApply = false
local pendingLayout = false
-- test mode state (/rh test): sample frames to drag around
local TEST = { mode = false, raid = false, prevUnlocked = false, refresh = nil }

local tracks = {}               -- tracks[unit][spellName] = { icon, duration, expires }
local auraBlindCombat = false   -- true once the game refuses aura reads this combat
local auraBlindNotified = false
local pending                   -- the last heal clicked on a bar, waiting for its cast to finish
local OnBarClick                -- defined further down

local DEFAULTS = {
    theme = "GREEN",          -- GREEN / CLASSIC (options + picker windows)
    width = 140, height = 24, spacing = 2,
    raidWidth = 90, raidHeight = 20, raidSpacing = 2, raidColSpacing = 4,
    raidMode = "GROUP",       -- "GROUP" or "ROLE"
    raidRows = 5,             -- rows per column in ROLE mode
    raidAuras = false,
    showAuras = true,
    showHots = true,
    rangeFade = true,
    rangeAlpha = 0.4,
    showPets = false,
    horizontal = false,       -- true: bars run left-to-right, buffs sit above each bar
    focusDetached = false,    -- true: the focus bar is its own movable group
    roleSort = false,         -- tanks on top, healers below, then DPS (party and raid groups)
    showGrips = true,         -- small move grips at the bottom-left of the frames
    showHealthText = true,
    healthFormat = "PERCENT", -- PERCENT / DEFICIT / CURRENT / BOTH
    healthFontSize = 10,
    showTarget = true,
    showMouseover = true,
    showMarkers = true,
    showRez = true,
    showPower = true,
    powerHeight = 4,
    powerManaOnly = true,
    showAggro = true,
    aggroStyle = "BOTH",      -- LINE / GLOW / BOTH
    aggroThreshold = "TANK",  -- TANK (has aggro) / HIGH (aggro or high threat)
    aggroThickness = 2,       -- line thickness in pixels
    aggroGlowSize = 6,        -- how far the glow reaches inward, in pixels
    aggroGlowAlpha = 60,      -- glow strength at the edge, percent
    showDebuffs = true,
    debuffMode = "DISPELLABLE", -- DISPELLABLE (only ones I can dispel) / ALL (every dispel-type debuff)
    debuffTint = true,        -- tint the whole bar by debuff type
    debuffTintAlpha = 35,     -- tint strength, percent
    debuffIcons = true,       -- small icons along the bottom of the bar
    debuffIconPct = 33,       -- icon size as a percent of bar height (needs a UI reload)
    debuffMax = 3,
    tracked = {},
    learned = {},             -- learned HoT durations: learned[name] = { duration, icon }
    binds = {},
    colors = {
        absorb   = { 1, 1, 1, 0.6 },
        incoming = { 0.2, 1, 0.4, 0.55 },
        target   = { 1, 0.85, 0.2, 1 },
        aggro    = { 1, 0.1, 0.1, 1 },
        magic    = { 0.2, 0.6, 1, 1 },
        curse    = { 0.65, 0.25, 0.85, 1 },
        disease  = { 0.75, 0.5, 0.1, 1 },
        poison   = { 0.1, 0.75, 0.2, 1 },
    },
}

local function Merge(dst, src)
    for k, v in pairs(src) do
        if type(v) == "table" then
            if type(dst[k]) ~= "table" then dst[k] = {} end
            Merge(dst[k], v)
        elseif dst[k] == nil then
            dst[k] = v
        end
    end
end

---------------------------------------------------------------
-- Per-character spell data.
-- Layout/appearance settings are shared by every character, but the
-- click-cast spells (binds), tracked buffs and learned HoT durations are
-- stored per character in db.chars["Name-Realm"]. db.binds / db.tracked /
-- db.learned always point at the current character's tables.
---------------------------------------------------------------
local Chars = {}   -- per-character helpers (one local on purpose)

function Chars.copyInto(dst, src)
    for k in pairs(dst) do dst[k] = nil end
    for k, v in pairs(src) do
        if type(v) == "table" then
            dst[k] = {}
            Chars.copyInto(dst[k], v)
        else
            dst[k] = v
        end
    end
end

function Chars.select()
    local charKey = (UnitName("player") or "?") .. "-" .. (GetRealmName() or "?")
    Chars.key = charKey
    local firstRun = (db.chars == nil)
    db.chars = db.chars or {}
    local c = db.chars[charKey]
    if not c then
        if firstRun then
            -- upgrading from the old shared setup: the first character to log in
            -- keeps the existing spells, everyone else starts empty
            c = { binds = db.binds, tracked = db.tracked, learned = db.learned }
            print("RelicHealer: spells are now saved per character. " .. charKey ..
                  " kept the existing spells; other characters start empty (use /rh copyfrom to copy).")
        else
            c = { binds = {}, tracked = {}, learned = {} }
        end
        db.chars[charKey] = c
    end
    c.binds = c.binds or {}
    c.tracked = c.tracked or {}
    c.learned = c.learned or {}
    db.binds, db.tracked, db.learned = c.binds, c.tracked, c.learned
end

local ROLE_TEXTURE = "Interface\\LFGFrame\\UI-LFG-ICON-PORTRAITROLES"
local ROLE_COORDS = {
    TANK    = { 0,        19/64, 22/64, 41/64 },
    HEALER  = { 20/64,    39/64,  1/64, 20/64 },
    DAMAGER = { 20/64,    39/64, 22/64, 41/64 },
}
local ROLE_ORDER = { TANK = 1, HEALER = 2, DAMAGER = 3, NONE = 4 }

local MARKER_TEXTURE = "Interface\\TargetingFrame\\UI-RaidTargetingIcons"
local REZ_TEXTURE = "Interface\\RaidFrame\\Raid-Icon-Rez"

local BAR_TEXTURE = "Interface\\TargetingFrame\\UI-StatusBar"
local FLAT_TEXTURE = "Interface\\Buttons\\WHITE8X8"
local QUESTION_ICON = 134400
local HAS_CALC = (CreateUnitHealPredictionCalculator ~= nil)
if not HAS_CALC then
    print("RelicHealer: heal prediction API not found; incoming heals/shields disabled")
end

local GetAuraDuration = C_UnitAuras and (C_UnitAuras.GetAuraDuration or C_UnitAuras.GetUnitAuraDuration)
local GetStackText = C_UnitAuras and C_UnitAuras.GetAuraApplicationDisplayCount

local function FindByName(name, unit, filter)
    if C_UnitAuras and C_UnitAuras.GetAuraDataBySpellName then
        return C_UnitAuras.GetAuraDataBySpellName(unit, name, filter)
    end
    if AuraUtil and AuraUtil.FindAuraByName then
        local n, icon = AuraUtil.FindAuraByName(name, unit, filter)
        if n then return { icon = icon } end
    end
end

-- Shows/hides a region from a yes/no value that may be "secret" in combat
local function SetFlag(region, flag)
    if issecretvalue and issecretvalue(flag) then
        if region.SetAlphaFromBoolean then region:SetAlphaFromBoolean(flag, 1, 0) end
    else
        region:SetAlpha(flag and 1 or 0)
    end
end

---------------------------------------------------------------
-- Containers + drag handle
---------------------------------------------------------------
local container = CreateFrame("Frame", "RhaanzHealContainer", UIParent)
container:SetSize(DEFAULTS.width, 200)
container:SetPoint("TOPLEFT", UIParent, "CENTER", -70, 120)
container:SetMovable(true)
container:SetClampedToScreen(true)

local partyContainer = CreateFrame("Frame", nil, container)
partyContainer:SetPoint("TOPLEFT", container, "TOPLEFT", 0, 0)
partyContainer:SetSize(DEFAULTS.width, 100)

local raidContainer = CreateFrame("Frame", nil, container)
raidContainer:SetPoint("TOPLEFT", container, "TOPLEFT", 0, 0)
raidContainer:SetSize(DEFAULTS.raidWidth, 100)
raidContainer:Hide()

-- pets are their own movable group (separate from the main bars)
local petAnchor = CreateFrame("Frame", "RhaanzHealPetAnchor", UIParent)
petAnchor:SetSize(1, 1)
petAnchor:SetMovable(true)
petAnchor:SetClampedToScreen(true)
petAnchor:SetPoint("TOPLEFT", container, "BOTTOMLEFT", 0, -8)

-- the focus bar lives on its own anchor: by default it sits under the main bars,
-- or (focusDetached) it can be moved on its own
local focusAnchor = CreateFrame("Frame", "RhaanzHealFocusAnchor", UIParent)
focusAnchor:SetSize(DEFAULTS.width, DEFAULTS.height)
focusAnchor:SetMovable(true)
focusAnchor:SetClampedToScreen(true)
focusAnchor:SetPoint("TOPLEFT", container, "BOTTOMLEFT", 0, 0)

local petContainer = CreateFrame("Frame", nil, petAnchor)
petContainer:SetPoint("TOPLEFT", petAnchor, "TOPLEFT", 0, 0)
petContainer:SetSize(DEFAULTS.width, 10)
petContainer:Hide()

local petPartyContainer = CreateFrame("Frame", nil, petContainer)
petPartyContainer:SetPoint("TOPLEFT", petContainer, "TOPLEFT", 0, 0)
petPartyContainer:SetSize(DEFAULTS.width, 10)

local petRaidContainer = CreateFrame("Frame", nil, petContainer)
petRaidContainer:SetPoint("TOPLEFT", petContainer, "TOPLEFT", 0, 0)
petRaidContainer:SetSize(DEFAULTS.raidWidth, 10)
petRaidContainer:Hide()

local handle = CreateFrame("Frame", nil, container)
handle:SetSize(DEFAULTS.width, 16)
handle:SetPoint("BOTTOMLEFT", container, "TOPLEFT", 0, 2)
handle.bg = handle:CreateTexture(nil, "BACKGROUND")
handle.bg:SetAllPoints()
handle.bg:SetColorTexture(0, 0.8, 0, 0.7)
handle.text = handle:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
handle.text:SetPoint("CENTER")
handle.text:SetText("Drag me")
handle:EnableMouse(true)
handle:RegisterForDrag("LeftButton")
handle:SetScript("OnDragStart", function() container:StartMoving() end)
handle:SetScript("OnDragStop", function()
    container:StopMovingOrSizing()
    local left, top = container:GetLeft(), container:GetTop()
    if left and top then
        container:ClearAllPoints()
        container:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
        if db then db.pos = { "TOPLEFT", "BOTTOMLEFT", left, top } end
    end
end)
handle:Hide()

local ApplyPetPosition, SetUnlocked
do
-- pets: their own drag handle and saved position
local petHandle = CreateFrame("Frame", nil, petAnchor)
petHandle:SetSize(110, 16)
petHandle:SetPoint("BOTTOMLEFT", petAnchor, "TOPLEFT", 0, 2)
petHandle.bg = petHandle:CreateTexture(nil, "BACKGROUND")
petHandle.bg:SetAllPoints()
petHandle.bg:SetColorTexture(0.2, 0.55, 0.95, 0.75)
petHandle.text = petHandle:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
petHandle.text:SetPoint("CENTER")
petHandle.text:SetText("Drag pets")
petHandle:EnableMouse(true)
petHandle:RegisterForDrag("LeftButton")
petHandle:SetScript("OnDragStart", function()
    -- detach from the main frame first so the pets move on their own
    local l, t = petAnchor:GetLeft(), petAnchor:GetTop()
    if l and t then
        petAnchor:ClearAllPoints()
        petAnchor:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l, t)
    end
    petAnchor:StartMoving()
end)
petHandle:SetScript("OnDragStop", function()
    petAnchor:StopMovingOrSizing()
    local left, top = petAnchor:GetLeft(), petAnchor:GetTop()
    if left and top then
        petAnchor:ClearAllPoints()
        petAnchor:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
        if db then db.petPos = { "TOPLEFT", "BOTTOMLEFT", left, top } end
    end
end)
petHandle:Hide()

-- until you move the pets once, they sit just below the main frame
function ApplyPetPosition()
    petAnchor:ClearAllPoints()
    if db and db.petPos then
        petAnchor:SetPoint(db.petPos[1], UIParent, db.petPos[2], db.petPos[3], db.petPos[4])
    else
        petAnchor:SetPoint("TOPLEFT", container, "BOTTOMLEFT", 0, -FOCUS_GAP)
    end
end

-- focus bar: its own drag handle and saved position (only used when detached)
local focusHandle = CreateFrame("Frame", nil, focusAnchor)
focusHandle:SetSize(110, 16)
focusHandle:SetPoint("BOTTOMLEFT", focusAnchor, "TOPLEFT", 0, 2)
focusHandle.bg = focusHandle:CreateTexture(nil, "BACKGROUND")
focusHandle.bg:SetAllPoints()
focusHandle.bg:SetColorTexture(0.95, 0.55, 0.1, 0.8)
focusHandle.text = focusHandle:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
focusHandle.text:SetPoint("CENTER")
focusHandle.text:SetText("Drag focus")
focusHandle:EnableMouse(true)
focusHandle:RegisterForDrag("LeftButton")

local function StartFocusMove()
    local l, t = focusAnchor:GetLeft(), focusAnchor:GetTop()
    if l and t then
        focusAnchor:ClearAllPoints()
        focusAnchor:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l, t)
    end
    focusAnchor:StartMoving()
end
local function StopFocusMove()
    focusAnchor:StopMovingOrSizing()
    local left, top = focusAnchor:GetLeft(), focusAnchor:GetTop()
    if left and top then
        focusAnchor:ClearAllPoints()
        focusAnchor:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
        if db then db.focusPos = { "TOPLEFT", "BOTTOMLEFT", left, top } end
    end
end
focusHandle:SetScript("OnDragStart", StartFocusMove)
focusHandle:SetScript("OnDragStop", StopFocusMove)
focusHandle:Hide()

-- coupled: just under the main bars. detached: the saved spot (or where it was)
local lastFocusTop = 0
function TEST.applyFocus(focusTop)
    if focusTop then lastFocusTop = focusTop end
    focusAnchor:ClearAllPoints()
    if db and db.focusDetached and db.focusPos then
        focusAnchor:SetPoint(db.focusPos[1], UIParent, db.focusPos[2], db.focusPos[3], db.focusPos[4])
    else
        focusAnchor:SetPoint("TOPLEFT", container, "TOPLEFT", 0, -lastFocusTop)
    end
end

-- called when the "move focus bar separately" option changes
function TEST.focusModeChanged()
    if db and db.focusDetached and not db.focusPos then
        -- start from where the bar is now, so it doesn't jump
        local l, t = focusAnchor:GetLeft(), focusAnchor:GetTop()
        if l and t then db.focusPos = { "TOPLEFT", "BOTTOMLEFT", l, t } end
    end
end

-- lock / unlock: shows or hides the drag handles
function SetUnlocked(flag)
    flag = flag and true or false
    handle:SetShown(flag)
    petHandle:SetShown(flag and ((db and db.showPets) or TEST.mode) and true or false)
    focusHandle:SetShown(flag and db and db.focusDetached and not TEST.mode and true or false)
    TEST.focusHandle = focusHandle
    TEST.updateGrips()
end

-- small move grips: bottom-left, just off the corner of each group.
-- Faint until hovered. Hidden while unlocked (the big handles do that job),
-- in combat (the frames are protected then), or when turned off in options.
local GRIP_SIZE = 12
local GRIP_FAINT = 0.25

local function MakeGrip(parent, anchorTo, label, onStart, onStop, onReset)
    local g = CreateFrame("Frame", nil, parent)
    g:SetSize(GRIP_SIZE, GRIP_SIZE)
    g:SetPoint("TOPRIGHT", anchorTo, "BOTTOMLEFT", -2, -2)
    g:SetFrameStrata("MEDIUM")
    g:SetClampedToScreen(true)
    g:SetAlpha(GRIP_FAINT)
    g.bg = g:CreateTexture(nil, "BACKGROUND")
    g.bg:SetAllPoints()
    g.bg:SetColorTexture(0, 0, 0, 0.6)
    for col = 0, 1 do
        for row = 0, 2 do
            local d = g:CreateTexture(nil, "ARTWORK")
            d:SetSize(2, 2)
            d:SetPoint("TOPLEFT", 3 + col * 4, -(2 + row * 3))
            d:SetColorTexture(1, 1, 1, 0.9)
        end
    end
    g:EnableMouse(true)
    g:RegisterForDrag("LeftButton")
    g.dragging = false
    g:SetScript("OnEnter", function(self)
        self:SetAlpha(1)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(label, 1, 1, 1)
        GameTooltip:AddLine("Drag to move", 0.8, 0.8, 0.8)
        GameTooltip:AddLine("Shift+right-click to reset position", 0.8, 0.8, 0.8)
        GameTooltip:Show()
    end)
    g:SetScript("OnLeave", function(self)
        if not self.dragging then self:SetAlpha(GRIP_FAINT) end
        GameTooltip:Hide()
    end)
    g:SetScript("OnDragStart", function(self)
        if InCombatLockdown() then return end
        self.dragging = true
        self:SetAlpha(1)
        GameTooltip:Hide()
        onStart()
    end)
    g:SetScript("OnDragStop", function(self)
        if not self.dragging then return end
        self.dragging = false
        onStop()
        if not self:IsMouseOver() then self:SetAlpha(GRIP_FAINT) end
    end)
    g:SetScript("OnMouseUp", function(self, button)
        if button == "RightButton" and IsShiftKeyDown() and not InCombatLockdown() then
            onReset()
        end
    end)
    g:Hide()
    return g
end

local mainGrip = MakeGrip(container, container, "RelicHealer frames",
    function() container:StartMoving() end,
    function()
        container:StopMovingOrSizing()
        local left, top = container:GetLeft(), container:GetTop()
        if left and top then
            container:ClearAllPoints()
            container:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
            if db then db.pos = { "TOPLEFT", "BOTTOMLEFT", left, top } end
        end
    end,
    function()
        container:ClearAllPoints()
        container:SetPoint("TOPLEFT", UIParent, "CENTER", -70, 120)
        if db then db.pos = nil end
    end)

local petGrip = MakeGrip(petAnchor, petContainer, "RelicHealer pets",
    function()
        -- detach from the main frame first so the pets move on their own
        local l, t = petAnchor:GetLeft(), petAnchor:GetTop()
        if l and t then
            petAnchor:ClearAllPoints()
            petAnchor:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l, t)
        end
        petAnchor:StartMoving()
    end,
    function()
        petAnchor:StopMovingOrSizing()
        local left, top = petAnchor:GetLeft(), petAnchor:GetTop()
        if left and top then
            petAnchor:ClearAllPoints()
            petAnchor:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
            if db then db.petPos = { "TOPLEFT", "BOTTOMLEFT", left, top } end
        end
    end,
    function()
        if db then db.petPos = nil end
        ApplyPetPosition()
    end)

-- usedH: height of the real bars (so the grip sits just under the last one);
-- havePets: whether any pet bar is actually in use right now
function TEST.placeGrips(usedH, havePets)
    mainGrip:ClearAllPoints()
    mainGrip:SetPoint("TOPRIGHT", container, "TOPLEFT", -2, -(usedH + 2))
    TEST.havePets = havePets and true or false
    TEST.updateGrips()
end

local focusGrip = MakeGrip(focusAnchor, focusAnchor, "RelicHealer focus bar",
    StartFocusMove,
    StopFocusMove,
    function()
        if db then db.focusPos = nil end
        TEST.applyFocus()
    end)

function TEST.updateGrips()
    local ok = db and db.showGrips and not handle:IsShown() and not InCombatLockdown()
    mainGrip:SetShown(ok and true or false)
    petGrip:SetShown((ok and db.showPets and TEST.havePets) and true or false)
    focusGrip:SetShown((ok and db.focusDetached and not TEST.mode) and true or false)
end
end -- pet handle

local pendingGroupMode = false
local function SetGroupMode()
    -- these containers hold secure bars, so they can't be shown/hidden in combat
    if InCombatLockdown() then
        pendingGroupMode = true
        return
    end
    pendingGroupMode = false
    local raid = IsInRaid()
    raidContainer:SetShown(raid)
    partyContainer:SetShown(not raid)
    petContainer:SetShown((db and db.showPets) and true or false)
    petPartyContainer:SetShown(not raid)
    petRaidContainer:SetShown(raid)
end

---------------------------------------------------------------
-- Bars
---------------------------------------------------------------
local function CreateAuraIcon(parent, prev, size)
    local ic = CreateFrame("Frame", nil, parent)
    ic:SetSize(size, size)
    if prev then
        ic:SetPoint("LEFT", prev, "RIGHT", 1, 0)
    else
        ic:SetPoint("LEFT", parent, "LEFT", 0, 0)
    end

    ic.tex = ic:CreateTexture(nil, "ARTWORK")
    ic.tex:SetAllPoints()
    ic.tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    ic.cd = CreateFrame("Cooldown", nil, ic, "CooldownFrameTemplate")
    ic.cd:SetAllPoints()
    ic.cd:SetDrawEdge(false)
    ic.cd:SetHideCountdownNumbers(true)
    ic.cd:EnableMouse(false)

    ic.count = ic:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
    ic.count:SetPoint("BOTTOMRIGHT", 1, 0)

    ic:Hide()
    return ic
end

-- room kept free on the right for the health text
local function HealthReserve()
    if not db or not db.showHealthText then return 0 end
    local widths = { PERCENT = 30, DEFICIT = 38, CURRENT = 38, BOTH = 72 }
    local base = widths[db.healthFormat] or 30
    return base * (db.healthFontSize or 10) / 10 + 6
end

-- left-to-right: [raid marker] [role icon] [name]
local function LayoutLeft(b)
    local w, h = b.barW or 100, b.barH or 20
    local rs = math.min(16, h - 4)
    local x = 3
    if b.hasMarker then
        b.marker:ClearAllPoints()
        b.marker:SetPoint("LEFT", b.textFrame, "LEFT", x, 0)
        x = x + rs + 2
    end
    b.role:ClearAllPoints()
    b.role:SetPoint("LEFT", b.textFrame, "LEFT", x, 0)
    x = x + rs + 3
    b.name:ClearAllPoints()
    b.name:SetPoint("LEFT", b.textFrame, "LEFT", x, 0)
    b.name:SetWidth(math.max(10, w - x - HealthReserve() - 3))
end

-- Health bar (and heal/shield overlays) stop above the resource bar.
-- Only non-secure child frames are touched, so this is safe in combat.
local function ApplyPowerLayout(b)
    local w, h = b.barW or 100, b.barH or 20
    local ph = 0
    if b.powerOn and db then
        ph = math.min(db.powerHeight or 4, h - 6)
        if ph < 1 then ph = 0 end
    end

    b.health:ClearAllPoints()
    b.health:SetPoint("TOPLEFT", b, "TOPLEFT", 0, 0)
    b.health:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", 0, ph)
    b.clip:ClearAllPoints()
    b.clip:SetPoint("TOPLEFT", b, "TOPLEFT", 0, 0)
    b.clip:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", 0, ph)

    b.absorb:SetSize(w, h - ph)
    b.incoming:SetSize(w, h - ph)

    b.power:ClearAllPoints()
    b.power:SetPoint("BOTTOMLEFT", b, "BOTTOMLEFT", 0, 0)
    b.power:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", 0, 0)
    b.power:SetHeight(math.max(ph, 1))
    b.power:SetShown(ph > 0)
end

local function SizeBar(b, w, h)
    b.barW, b.barH = w, h
    b:SetSize(w, h)
    for _, ic in ipairs(b.auras) do ic:SetSize(h - 4, h - 4) end
    -- buffs: to the right of the bar, or above it in horizontal mode
    b.auraFrame:ClearAllPoints()
    if db and db.horizontal then
        b.auraFrame:SetSize(1, h - 4)
        b.auraFrame:SetPoint("BOTTOMLEFT", b, "TOPLEFT", 0, 2)
    else
        b.auraFrame:SetSize(1, 1)
        b.auraFrame:SetPoint("LEFT", b, "RIGHT", 3, 0)
    end
    local rs = math.min(16, h - 4)
    b.role:SetSize(rs, rs)
    b.marker:SetSize(rs, rs)
    b.rez:SetSize(rs, rs)
    ApplyPowerLayout(b)
    LayoutLeft(b)
end

local function MakeEdges(frame)
    local t = 2
    local edges = {}
    local function edge()
        local e = frame:CreateTexture(nil, "OVERLAY")
        e:SetColorTexture(1, 0.85, 0.2, 1)
        edges[#edges + 1] = e
        return e
    end
    local top = edge();    top:SetPoint("TOPLEFT");       top:SetPoint("TOPRIGHT");       top:SetHeight(t)
    local bot = edge();    bot:SetPoint("BOTTOMLEFT");    bot:SetPoint("BOTTOMRIGHT");    bot:SetHeight(t)
    local lef = edge();    lef:SetPoint("TOPLEFT");       lef:SetPoint("BOTTOMLEFT");     lef:SetWidth(t)
    local rig = edge();    rig:SetPoint("TOPRIGHT");      rig:SetPoint("BOTTOMRIGHT");    rig:SetWidth(t)
    return edges
end

-- Four status bars forming a frame (top, bottom, left, right).
-- Each is "full" only when aggro is on, so the whole border lights up together.
local function MakeAggroEdges(parent)
    local function newBar(vertical)
        local s = CreateFrame("StatusBar", nil, parent)
        s:SetStatusBarTexture(FLAT_TEXTURE)
        if vertical then s:SetOrientation("VERTICAL") end
        s:SetMinMaxValues(2, 3)
        s:SetValue(0)
        return s
    end
    return { top = newBar(false), bottom = newBar(false), left = newBar(true), right = newBar(true) }
end

local function PlaceAggroEdges(e, t)
    e.top:ClearAllPoints()
    e.top:SetPoint("TOPLEFT");     e.top:SetPoint("TOPRIGHT");     e.top:SetHeight(t)
    e.bottom:ClearAllPoints()
    e.bottom:SetPoint("BOTTOMLEFT"); e.bottom:SetPoint("BOTTOMRIGHT"); e.bottom:SetHeight(t)
    e.left:ClearAllPoints()
    e.left:SetPoint("TOPLEFT");    e.left:SetPoint("BOTTOMLEFT");  e.left:SetWidth(t)
    e.right:ClearAllPoints()
    e.right:SetPoint("TOPRIGHT");  e.right:SetPoint("BOTTOMRIGHT"); e.right:SetWidth(t)
end

local function CreateBar(unit, isRaid, parent)
    local w = isRaid and DEFAULTS.raidWidth or DEFAULTS.width
    local h = isRaid and DEFAULTS.raidHeight or DEFAULTS.height
    local b = CreateFrame("Button", "RhaanzHeal_"..unit, parent, "SecureUnitButtonTemplate")
    b:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
    b:SetAttribute("unit", unit)
    b:RegisterForClicks("AnyUp")
    b.unit = unit
    b.isRaid = isRaid
    b.maxAuras = isRaid and MAX_RAID_AURAS or MAX_AURAS

    -- remember which heal was clicked (runs after the secure click, never blocks it)
    b:HookScript("PostClick", function(self, button)
        if OnBarClick then OnBarClick(self, button) end
    end)

    b.bg = b:CreateTexture(nil, "BACKGROUND")
    b.bg:SetAllPoints()
    b.bg:SetColorTexture(0.1, 0.1, 0.1, 0.8)

    b.health = CreateFrame("StatusBar", nil, b)
    b.health:SetAllPoints()
    b.health:SetStatusBarTexture(BAR_TEXTURE)

    b.clip = CreateFrame("Frame", nil, b)
    b.clip:SetAllPoints()
    b.clip:SetClipsChildren(true)

    b.absorb = CreateFrame("StatusBar", nil, b.clip)
    b.absorb:SetPoint("LEFT", b.health:GetStatusBarTexture(), "RIGHT", 0, 0)
    b.absorb:SetStatusBarTexture(BAR_TEXTURE)
    b.absorb:SetStatusBarColor(unpack(DEFAULTS.colors.absorb))
    b.absorb:SetFrameLevel(b.health:GetFrameLevel() + 1)
    b.absorb:SetMinMaxValues(0, 1)
    b.absorb:SetValue(0)

    b.incoming = CreateFrame("StatusBar", nil, b.clip)
    b.incoming:SetPoint("LEFT", b.absorb:GetStatusBarTexture(), "RIGHT", 0, 0)
    b.incoming:SetStatusBarTexture(BAR_TEXTURE)
    b.incoming:SetStatusBarColor(unpack(DEFAULTS.colors.incoming))
    b.incoming:SetFrameLevel(b.health:GetFrameLevel() + 2)
    b.incoming:SetMinMaxValues(0, 1)
    b.incoming:SetValue(0)

    -- resource (mana) bar along the bottom edge
    b.power = CreateFrame("StatusBar", nil, b)
    b.power:SetStatusBarTexture(BAR_TEXTURE)
    b.power:SetFrameLevel(b.health:GetFrameLevel() + 3)
    b.power:SetMinMaxValues(0, 1)
    b.power:SetValue(0)
    b.power:SetStatusBarColor(0.1, 0.4, 1)
    b.powerBG = b.power:CreateTexture(nil, "BACKGROUND")
    b.powerBG:SetAllPoints()
    b.powerBG:SetColorTexture(0, 0, 0, 0.6)
    b.power:Hide()
    b.powerOn = false

    -- debuff tint used only by the /rh debufftest preview
    -- (the real tints are drawn by the game's own aura widgets)
    b.tintFrame = CreateFrame("Frame", nil, b)
    b.tintFrame:SetAllPoints()
    b.tintFrame:SetFrameLevel(b.health:GetFrameLevel() + 4)
    b.tint = b.tintFrame:CreateTexture(nil, "ARTWORK")
    b.tint:SetAllPoints()
    b.tint:SetColorTexture(1, 1, 1, 1)
    b.tint:SetAlpha(0)

    -- aggro glow: soft red fading inward from the bar's edge (under the text)
    b.aggroGlowFrame = CreateFrame("Frame", nil, b)
    b.aggroGlowFrame:SetAllPoints()
    b.aggroGlowFrame:SetFrameLevel(b.health:GetFrameLevel() + 4)
    b.aggroGlow = MakeAggroEdges(b.aggroGlowFrame)

    b.textFrame = CreateFrame("Frame", nil, b)
    b.textFrame:SetAllPoints()
    b.textFrame:SetFrameLevel(b.health:GetFrameLevel() + 5)

    b.role = b.textFrame:CreateTexture(nil, "OVERLAY")
    b.role:SetTexture(ROLE_TEXTURE)
    b.role:Hide()

    b.marker = b.textFrame:CreateTexture(nil, "OVERLAY")
    b.marker:SetTexture(MARKER_TEXTURE)
    b.marker:Hide()
    b.hasMarker = false

    b.name = b.textFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.name:SetJustifyH("LEFT")
    b.name:SetWordWrap(false)

    b.status = b.textFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    b.status:SetPoint("CENTER", 0, 0)

    b.hpText = b.textFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.hpText:SetPoint("RIGHT", b.textFrame, "RIGHT", -4, 0)
    b.hpText:SetJustifyH("RIGHT")

    -- incoming resurrection icon (right side; health text is empty while dead)
    b.rez = b.textFrame:CreateTexture(nil, "OVERLAY")
    b.rez:SetTexture(REZ_TEXTURE)
    b.rez:SetPoint("RIGHT", b.textFrame, "RIGHT", -4, 0)
    b.rez:SetAlpha(0)

    -- mouseover highlight
    b.hoverFrame = CreateFrame("Frame", nil, b)
    b.hoverFrame:SetAllPoints()
    b.hoverFrame:SetFrameLevel(b.health:GetFrameLevel() + 6)
    b.hover = b.hoverFrame:CreateTexture(nil, "ARTWORK")
    b.hover:SetAllPoints()
    b.hover:SetColorTexture(1, 1, 1, 0.18)
    b.hover:Hide()
    b:HookScript("OnEnter", function(self)
        if db and db.showMouseover then self.hover:Show() end
    end)
    b:HookScript("OnLeave", function(self) self.hover:Hide() end)
    b:HookScript("OnHide",  function(self) self.hover:Hide() end)

    -- when the bar appears, nudge its native debuff widgets to refresh
    b:HookScript("OnShow", function(self)
        local r = self.dbRows
        if not r then return end
        for _, c in pairs(r.tints) do
            if c.UpdateAllAuras then pcall(c.UpdateAllAuras, c) end
        end
        if r.icons and r.icons.UpdateAllAuras then pcall(r.icons.UpdateAllAuras, r.icons) end
    end)

    -- aggro line: thin red border (drawn just under the gold target border)
    b.aggroLineFrame = CreateFrame("Frame", nil, b)
    b.aggroLineFrame:SetAllPoints()
    b.aggroLineFrame:SetFrameLevel(b.health:GetFrameLevel() + 6)
    b.aggroLine = MakeAggroEdges(b.aggroLineFrame)

    -- target highlight (gold border, on top)
    b.tgt = CreateFrame("Frame", nil, b)
    b.tgt:SetAllPoints()
    b.tgt:SetFrameLevel(b.health:GetFrameLevel() + 7)
    b.tgtEdges = MakeEdges(b.tgt)
    b.tgt:SetAlpha(0)

    b.auraFrame = CreateFrame("Frame", nil, b)
    b.auraFrame:SetSize(1, 1)
    b.auraFrame:SetPoint("LEFT", b, "RIGHT", 3, 0)
    b.auras = {}
    for i = 1, MAX_AURAS do
        b.auras[i] = CreateAuraIcon(b.auraFrame, b.auras[i - 1], h - 4)
    end

    if HAS_CALC then b.calc = CreateUnitHealPredictionCalculator() end

    SizeBar(b, w, h)
    RegisterUnitWatch(b)

    bars[#bars + 1] = b
    byUnit[unit] = b
    return b
end

local function UpdateRole(b)
    if b.unit == "focus" or b.isPet then b.role:Hide() return end
    local role = UnitGroupRolesAssigned(b.unit)
    local coords = ROLE_COORDS[role]
    if coords then
        b.role:SetTexCoord(unpack(coords))
        b.role:Show()
    else
        b.role:Hide()
    end
end

local function UpdatePrediction(b)
    if not b.calc then return end
    local unit = b.unit

    local maxHP = UnitHealthMax(unit)
    b.absorb:SetMinMaxValues(0, maxHP)
    b.incoming:SetMinMaxValues(0, maxHP)

    UnitGetDetailedHealPrediction(unit, "player", b.calc)
    b.incoming:SetValue(b.calc:GetTotalIncomingHeals())
    b.absorb:SetValue((b.calc:GetDamageAbsorbs()))
end

---------------------------------------------------------------
-- Resource (mana) bar. Values go straight to the bar, never
-- through math, so they work while numbers are hidden in combat.
---------------------------------------------------------------
local POWER_MANA = (Enum and Enum.PowerType and Enum.PowerType.Mana) or 0

local function UpdatePower(b)
    local want = false
    if db.showPower and b.alive then
        local unit = b.unit
        local ok, ptype, token = pcall(UnitPowerType, unit)
        local secret = issecretvalue and issecretvalue(ptype)
        if ok and (secret or type(ptype) == "number") then
            if secret or (not db.powerManaOnly) or ptype == POWER_MANA then
                want = true
                b.power:SetMinMaxValues(0, UnitPowerMax(unit, ptype))
                b.power:SetValue(UnitPower(unit, ptype))

                local c
                local tokenSecret = issecretvalue and issecretvalue(token)
                if (not secret) and (not tokenSecret) and PowerBarColor then
                    c = (token and PowerBarColor[token]) or PowerBarColor[ptype]
                end
                if c then
                    b.power:SetStatusBarColor(c.r, c.g, c.b)
                else
                    b.power:SetStatusBarColor(0.1, 0.4, 1)
                end
            end
        end
    end
    if want ~= b.powerOn then
        b.powerOn = want
        ApplyPowerLayout(b)
    end
end

---------------------------------------------------------------
-- Aggro border.
-- Threat status (0-3) goes straight into status bars whose range
-- is set so they are full when the player has aggro and empty
-- otherwise. No comparisons are made, so it works even when the
-- game hides the threat value.
--   Line: thin solid red border at the edge of the bar.
--   Glow: red that fades inward from the edge.
---------------------------------------------------------------
local AGGRO_SIDES = { "top", "bottom", "left", "right" }

local function ApplyAggroStyle(b)
    if not db then return end
    local on = db.showAggro
    local style = db.aggroStyle
    local showLine = on and (style == "LINE" or style == "BOTH")
    local showGlow = on and (style == "GLOW" or style == "BOTH")

    local lo, hi = 2, 3                         -- tanking only
    if db.aggroThreshold == "HIGH" then lo, hi = 1, 2 end   -- high threat counts too

    local c = db.colors.aggro
    local alpha = (db.aggroGlowAlpha or 60) / 100

    b.aggroLineFrame:SetShown(showLine)
    b.aggroGlowFrame:SetShown(showGlow)

    PlaceAggroEdges(b.aggroLine, db.aggroThickness)
    PlaceAggroEdges(b.aggroGlow, db.aggroGlowSize)

    local strong = CreateColor(c[1], c[2], c[3], alpha)
    local clear  = CreateColor(c[1], c[2], c[3], 0)

    for _, side in ipairs(AGGRO_SIDES) do
        local line = b.aggroLine[side]
        line:SetMinMaxValues(lo, hi)
        line:SetStatusBarColor(c[1], c[2], c[3], 1)

        local glow = b.aggroGlow[side]
        glow:SetMinMaxValues(lo, hi)
        local tex = glow:GetStatusBarTexture()
        local ok = false
        if tex and tex.SetGradient then
            -- strong at the bar's edge, fading to nothing toward the middle
            if side == "top" then
                ok = pcall(tex.SetGradient, tex, "VERTICAL", clear, strong)
            elseif side == "bottom" then
                ok = pcall(tex.SetGradient, tex, "VERTICAL", strong, clear)
            elseif side == "left" then
                ok = pcall(tex.SetGradient, tex, "HORIZONTAL", strong, clear)
            else
                ok = pcall(tex.SetGradient, tex, "HORIZONTAL", clear, strong)
            end
        end
        if not ok then
            -- fallback: plain translucent color if gradients aren't available
            glow:SetStatusBarColor(c[1], c[2], c[3], alpha * 0.5)
        end
    end
end

local function UpdateAggro(b)
    local v = 0
    if db.showAggro and b.alive then
        local ok, s = pcall(UnitThreatSituation, b.unit)
        if ok and type(s) == "number" then v = s end
    end
    for _, side in ipairs(AGGRO_SIDES) do
        b.aggroLine[side]:SetValue(v)
        b.aggroGlow[side]:SetValue(v)
    end
end

---------------------------------------------------------------
-- Health text (formatted by the game's own functions so it works
-- while health values are hidden in combat)
---------------------------------------------------------------
local HEALTH_FORMATS = { "PERCENT", "DEFICIT", "CURRENT", "BOTH" }
local HEALTH_FORMAT_LABELS = {
    PERCENT = "Percent  (85%)",
    DEFICIT = "Deficit  (-12k)",
    CURRENT = "Current  (45k)",
    BOTH    = "Current + percent",
}

local function Abbrev(v)
    local fn = AbbreviateNumbers or AbbreviateLargeNumbers
    if fn then return fn(v) end
    return v
end

-- returns ok, percent (0-100, may be a hidden value)
local function Percent(unit)
    local curve = CurveConstants and CurveConstants.ScaleTo100
    if UnitHealthPercent and curve then
        local ok, v = pcall(UnitHealthPercent, unit, false, curve)
        if ok then return true, v end
    end
    local ok, v = pcall(function() return UnitHealth(unit) / UnitHealthMax(unit) * 100 end)
    if ok then return true, v end
    return false
end

local function UpdateHealthText(b)
    local fs = b.hpText
    if not db.showHealthText or not b.alive then
        fs:SetText("")
        return
    end
    local unit, mode = b.unit, db.healthFormat

    local ok = pcall(function()
        if mode == "PERCENT" then
            local okp, p = Percent(unit)
            if okp then fs:SetFormattedText("%.0f%%", p) else fs:SetText("") end
        elseif mode == "DEFICIT" then
            if not UnitHealthMissing then fs:SetText("") return end
            local m = UnitHealthMissing(unit)
            if (not (issecretvalue and issecretvalue(m))) and m <= 0 then
                fs:SetText("")
            else
                fs:SetFormattedText("-%s", Abbrev(m))
            end
        elseif mode == "CURRENT" then
            fs:SetFormattedText("%s", Abbrev(UnitHealth(unit)))
        else -- BOTH
            local okp, p = Percent(unit)
            if okp then
                fs:SetFormattedText("%s  %.0f%%", Abbrev(UnitHealth(unit)), p)
            else
                fs:SetFormattedText("%s", Abbrev(UnitHealth(unit)))
            end
        end
    end)
    if not ok then fs:SetText("") end
end

-- font size + name width (safe in combat: these are text objects, not secure frames)
local function ApplyTextOptions()
    if not db then return end
    local path, _, flags = GameFontHighlightSmall:GetFont()
    for _, b in ipairs(bars) do
        b.hpText:SetFont(path, db.healthFontSize, flags)
        LayoutLeft(b)
    end
end

---------------------------------------------------------------
-- Indicators: raid marker, incoming resurrection, target highlight
---------------------------------------------------------------
local function UpdateMarker(b)
    local idx
    if db.showMarkers then
        local ok, v = pcall(GetRaidTargetIndex, b.unit)
        if ok and type(v) == "number" and not (issecretvalue and issecretvalue(v)) then idx = v end
    end
    local has = idx ~= nil
    if has then
        local col = (idx - 1) % 4
        local row = math.floor((idx - 1) / 4)
        b.marker:SetTexCoord(col * 0.25, col * 0.25 + 0.25, row * 0.25, row * 0.25 + 0.25)
        b.marker:Show()
    else
        b.marker:Hide()
    end
    if has ~= b.hasMarker then
        b.hasMarker = has
        LayoutLeft(b)
    end
end

local function UpdateRez(b)
    if db.showRez and b.inactive and b.connected and UnitHasIncomingResurrection then
        local ok, v = pcall(UnitHasIncomingResurrection, b.unit)
        if ok then SetFlag(b.rez, v) return end
    end
    b.rez:SetAlpha(0)
end

local function UpdateTarget(b)
    if db.showTarget then
        local ok, v = pcall(UnitIsUnit, "target", b.unit)
        if ok then SetFlag(b.tgt, v) return end
    end
    b.tgt:SetAlpha(0)
end

local function UpdateIndicators(b)
    UpdateMarker(b)
    UpdateRez(b)
    UpdateTarget(b)
end

---------------------------------------------------------------
-- Buff icons (your HoTs)
--  Out of combat: real aura data (and we learn HoT durations from it).
--  In combat: the game hides aura data, so icons come from "tracks":
--  buffs seen just before combat + HoTs you cast through the bars.
---------------------------------------------------------------
local function Plain(v)
    if issecretvalue and issecretvalue(v) then return false end
    return v ~= nil
end

local function CollectAuras(unit, filter)
    local U = C_UnitAuras
    if not U then return nil end

    if U.GetUnitAuraInstanceIDs then
        local ok, ids = pcall(U.GetUnitAuraInstanceIDs, unit, filter)
        if ok and type(ids) == "table" then
            local out = {}
            for _, id in ipairs(ids) do
                local data
                if U.GetAuraDataByAuraInstanceID then
                    local ok2, d = pcall(U.GetAuraDataByAuraInstanceID, unit, id)
                    if ok2 and type(d) == "table" then data = d end
                end
                if data then
                    data.auraInstanceID = data.auraInstanceID or id
                    out[#out + 1] = data
                else
                    out[#out + 1] = { auraInstanceID = id }
                end
            end
            return out
        end
    end

    if U.GetUnitAuras then
        local ok, list = pcall(U.GetUnitAuras, unit, filter)
        if ok and type(list) == "table" then return list end
    end
    return nil
end

local function ShowAura(b, n, unit, aura)
    local ic = b.auras[n]
    local icon = QUESTION_ICON
    if aura.icon ~= nil then icon = aura.icon end   -- may be hidden in combat; never tested for truth
    ic.tex:SetTexture(icon)
    ic.cd:Clear()
    ic.count:SetText("")
    local id = aura.auraInstanceID
    if id then
        if GetAuraDuration then
            local ok, dur = pcall(GetAuraDuration, unit, id)
            if ok and dur then pcall(ic.cd.SetCooldownFromDurationObject, ic.cd, dur, true) end
        end
        if GetStackText then
            local ok, txt = pcall(GetStackText, unit, id, 2, 1000)
            if ok and txt then ic.count:SetText(txt) end
        end
    end
    ic:Show()
end

local function SyncAura(synced, aura, own)
    local name, icon, dur, exp = aura.name, aura.icon, aura.duration, aura.expirationTime
    if not (Plain(name) and Plain(dur) and Plain(exp)) then return end
    if type(name) ~= "string" or type(dur) ~= "number" or type(exp) ~= "number" or dur <= 0 then return end
    local ic = Plain(icon) and icon or nil
    synced[name] = { icon = ic, duration = dur, expires = exp }
    if own then db.learned[name] = { duration = dur, icon = ic } end
end

local function DrawTracks(b)
    local n = 0
    local allowed = db.showAuras and ((not b.isRaid) or db.raidAuras)
    local list = tracks[b.unit]
    if list and allowed and not b.inactive then
        local now = GetTime()
        local arr = {}
        for name, t in pairs(list) do
            if t.expires <= now then
                list[name] = nil
            else
                arr[#arr + 1] = t
            end
        end
        table.sort(arr, function(x, y) return x.expires < y.expires end)
        for _, t in ipairs(arr) do
            if n >= b.maxAuras then break end
            n = n + 1
            local ic = b.auras[n]
            ic.tex:SetTexture(t.icon or QUESTION_ICON)
            ic.count:SetText("")
            ic.cd:Clear()
            pcall(ic.cd.SetCooldown, ic.cd, t.expires - t.duration, t.duration)
            ic:Show()
        end
    end
    for i = n + 1, MAX_AURAS do b.auras[i]:Hide() end
end

local function UpdateAuras(b)
    local allowed = db.showAuras and ((not b.isRaid) or db.raidAuras)
    if not allowed or b.inactive then
        for i = 1, MAX_AURAS do b.auras[i]:Hide() end
        return
    end

    local unit = b.unit
    local inCombat = InCombatLockdown()

    if inCombat and auraBlindCombat then
        DrawTracks(b)
        return
    end

    local limit = b.maxAuras
    local shown, seen = 0, {}
    local blind = false
    local synced = {}

    if db.showHots then
        local list = CollectAuras(unit, "HELPFUL|PLAYER|RAID")
        if list then
            for _, aura in ipairs(list) do
                if shown >= limit then break end
                shown = shown + 1
                if aura.auraInstanceID then seen[aura.auraInstanceID] = true end
                ShowAura(b, shown, unit, aura)
                if not inCombat then SyncAura(synced, aura, true) end
            end
        else
            blind = true
        end
    end

    if not blind then
        for _, name in ipairs(db.tracked) do
            if shown >= limit then break end
            local ok, aura = pcall(FindByName, name, unit, "HELPFUL")
            if ok and aura then
                local id = aura.auraInstanceID
                if not (id and seen[id]) then
                    shown = shown + 1
                    if id then seen[id] = true end
                    ShowAura(b, shown, unit, aura)
                    if not inCombat then SyncAura(synced, aura, false) end
                end
            end
        end
    end

    if blind then
        if inCombat then
            auraBlindCombat = true
            if not auraBlindNotified then
                auraBlindNotified = true
                print("RelicHealer: buff data is hidden in combat. Showing timers from your own casts instead (cast each HoT once out of combat so its duration is learned).")
            end
        end
        DrawTracks(b)
        return
    end

    for i = shown + 1, MAX_AURAS do b.auras[i]:Hide() end
    if not inCombat then tracks[unit] = synced end
end

---------------------------------------------------------------
-- Dispellable debuffs, drawn by the game's own aura widgets.
--
-- In combat the game hides aura data from addons, but it still lets us
-- DISPLAY it: we create a native "AuraContainer", give it a filter and our
-- own textures, and the game fills and shows them itself. The addon never
-- sees the data. (This is the technique HealBot uses.)
--
-- Per bar we build:
--   * one container per debuff type (Magic / Curse / Disease / Poison) whose
--     only content is a color wash stretched over the whole bar. It appears
--     only while the bar's player has a debuff of that type.
--   * one container of small icons along the bottom of the bar.
-- Containers can only be created out of combat, so this happens when combat
-- is not running and is retried when it ends.
---------------------------------------------------------------
local RefreshDebuffs                 -- assigned below
local previewIdx
local PREVIEW_TYPES = { "magic", "curse", "disease", "poison" }
local PREVIEW_LABELS = { magic = "Magic", curse = "Curse", disease = "Disease", poison = "Poison" }
local TYPE_NAMES = { magic = "Magic", curse = "Curse", disease = "Disease", poison = "Poison" }
local ALL_DISPEL_TYPES = { Magic = true, Curse = true, Disease = true, Poison = true }

local debuffSupported            -- nil = not probed yet
local debuffBuilding = false
local debuffNoticed = false
local lastDebuffError

-- one-time check that this client has the native aura widgets
local function ProbeDebuffWidgets()
    if debuffSupported ~= nil then return debuffSupported end
    if InCombatLockdown() then return false end
    local ok, f = pcall(CreateFrame, "AuraContainer", nil, UIParent, "CustomAuraContainerTemplate")
    debuffSupported = (ok and f and type(f.AddAuraGroup) == "function") and true or false
    if ok and f then f:Hide() end
    return debuffSupported
end

local function TypeFilterTable(name, style)
    if style == "enum" then
        local E = Enum and Enum.SpellDispelType
        local id = E and E[name]
        if id == nil then return nil end
        return { [id] = true }
    end
    return { [name] = true }
end

-- an (empty, hidden) native container anchored to a bar
local function NewAuraContainer(b, point, relPoint, x, y)
    local ok, c = pcall(CreateFrame, "AuraContainer", nil, b, "CustomAuraContainerTemplate")
    if not ok or not c then return nil, tostring(c) end
    c:Hide()
    local positioned, err = pcall(function()
        c:ClearAllPoints()
        c:SetPoint(point, b, relPoint, x, y)
        if c.SetFlowLayoutAnchorPoint then c:SetFlowLayoutAnchorPoint(point) end
        if c.SetFlowLayoutGrowthDirection and AnchorUtil and AnchorUtil.FlowDirection then
            local gh = string.find(point, "RIGHT") and "Left" or "Right"
            local gv = string.find(point, "BOTTOM") and "Up" or "Down"
            local fh, fv = AnchorUtil.FlowDirection[gh], AnchorUtil.FlowDirection[gv]
            if fh ~= nil and fv ~= nil then pcall(c.SetFlowLayoutGrowthDirection, c, fh, fv) end
        end
        if c.SetFlowLayoutAxis and AnchorUtil and AnchorUtil.FlowLayoutAxis then
            c:SetFlowLayoutAxis(AnchorUtil.FlowLayoutAxis["Horizontal"])
        end
        c:SetFrameLevel(b.health:GetFrameLevel() + 3)   -- under the text
        if c.SetMouseClickEnabled then pcall(c.SetMouseClickEnabled, c, false) end
        if c.SetMouseMotionEnabled then pcall(c.SetMouseMotionEnabled, c, false) end
    end)
    if not positioned then return nil, tostring(err) end
    return c
end

-- Build order matters: unit -> aura group -> enable LAST.
local function BuildAuraContainer(b, point, relPoint, x, y, group, filter, maxCount, init, layout, candidates)
    local c, err = NewAuraContainer(b, point, relPoint, x, y)
    if not c then return nil, err end
    local ok, e = pcall(function()
        c:SetUnit(b.unit)
        c:AddAuraGroup(group, filter, {
            maxFrameCount = maxCount,
            initializeFrame = init,
            layout = layout,
            candidateFilters = candidates,
        })
        c:SetEnabled(true)
    end)
    if not ok then
        pcall(c.Hide, c)
        return nil, tostring(e)
    end
    c:Show()
    if c.UpdateAllAuras then pcall(c.UpdateAllAuras, c) end
    return c
end

-- paints every tint texture of a bar from the saved colors
local function PaintTints(b)
    local r = b.dbRows
    if not r or not db then return end
    local alpha = db.debuffTint and ((db.debuffTintAlpha or 35) / 100) or 0
    for _, reg in ipairs(r.regs) do
        local c = db.colors[reg.key]
        reg.tex:SetColorTexture(c[1], c[2], c[3], alpha)
    end
end

-- the game calls this for each tint button it creates
local function MakeTintInit(b, rows, key)
    return function(btn)
        pcall(function()
            btn:SetSize(1, 1)
            if btn.SetMouseClickEnabled then btn:SetMouseClickEnabled(false) end
            if btn.SetMouseMotionEnabled then btn:SetMouseMotionEnabled(false) end
            if not btn.rhIcon then
                -- the widget wants an icon texture; keep it invisible
                local icon = btn:CreateTexture(nil, "ARTWORK")
                icon:SetAllPoints(btn)
                icon:SetAlpha(0)
                btn.rhIcon = icon
                btn:SetIcon(icon)
            end
            if not btn.rhTint then
                -- the wash is anchored to the bar, not to the tiny button
                local t = btn:CreateTexture(nil, "BACKGROUND")
                t:SetPoint("TOPLEFT", b, "TOPLEFT", 0, 0)
                t:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", 0, 0)
                btn.rhTint = t
                rows.regs[#rows.regs + 1] = { tex = t, key = key }
                local c = db.colors[key]
                local alpha = db.debuffTint and ((db.debuffTintAlpha or 35) / 100) or 0
                t:SetColorTexture(c[1], c[2], c[3], alpha)
            end
        end)
    end
end

-- the game calls this for each small debuff icon it creates
local function MakeIconInit(size)
    return function(btn)
        pcall(function()
            btn:SetSize(size, size)
            if btn.SetMouseClickEnabled then btn:SetMouseClickEnabled(false) end
            if btn.SetMouseMotionEnabled then btn:SetMouseMotionEnabled(false) end
            if not btn.rhIcon then
                local border = btn:CreateTexture(nil, "BACKGROUND")
                border:SetAllPoints()
                border:SetColorTexture(0, 0, 0, 1)
                local icon = btn:CreateTexture(nil, "ARTWORK")
                icon:SetPoint("TOPLEFT", 1, -1)
                icon:SetPoint("BOTTOMRIGHT", -1, 1)
                icon:SetTexCoord(0.1, 0.9, 0.1, 0.9)
                btn.rhIcon = icon
                btn:SetIcon(icon)
            end
            if btn.SetDurationCooldown and not btn.rhCD then
                local cd = CreateFrame("Cooldown", nil, btn, "CooldownFrameTemplate")
                cd:SetPoint("TOPLEFT", 1, -1)
                cd:SetPoint("BOTTOMRIGHT", -1, 1)
                cd:SetReverse(true)
                cd:SetDrawEdge(false)
                if cd.SetHideCountdownNumbers then cd:SetHideCountdownNumbers(true) end
                btn.rhCD = cd
                btn:SetDurationCooldown(cd)
            end
        end)
    end
end

-- show or hide a bar's native debuff widgets (Show/Hide is safe in combat)
local function ApplyDebuffVisibility(b)
    local r = b.dbRows
    if not r or not db then return end
    local show = db.showDebuffs and not b.inactive
    local function set(c, want, key)
        if not c or r.shown[key] == want then return end
        r.shown[key] = want
        c:SetShown(want)
        if want and c.UpdateAllAuras then pcall(c.UpdateAllAuras, c) end
    end
    for key, c in pairs(r.tints) do set(c, show and true or false, key) end
    set(r.icons, (show and db.debuffIcons) and true or false, "icons")
end

local function ApplyDebuffMax(b)
    local r = b.dbRows
    if r and r.icons and r.icons.SetAuraGroupMaxFrameCount then
        pcall(r.icons.SetAuraGroupMaxFrameCount, r.icons, "rhicons", math.min(db.debuffMax or 3, MAX_DEBUFFS))
    end
end

local function BuildDebuffRows(b)
    if b.dbRows or b.dbFailed or b.isPet then return end
    if InCombatLockdown() then return end
    if not ProbeDebuffWidgets() then
        b.dbFailed = true
        if not debuffNoticed then
            debuffNoticed = true
            print("RelicHealer: this client doesn't have the native aura widgets, so debuff tints and icons are unavailable.")
        end
        return
    end

    local rows = { tints = {}, regs = {}, shown = {} }
    local filter = (db.debuffMode == "ALL") and "HARMFUL" or "HARMFUL|RAID_PLAYER_DISPELLABLE"
    local oneLayout = { elementWidth = 1, elementHeight = 1, elementSpacing = 1, lineSpacing = 1,
                        groupSpacing = 0, elementSpacingX = 1, elementSpacingY = 1, gapX = 0 }

    for _, key in ipairs(PREVIEW_TYPES) do
        local c, err
        for _, style in ipairs({ "name", "enum" }) do
            local include = TypeFilterTable(TYPE_NAMES[key], style)
            if include then
                c, err = BuildAuraContainer(b, "TOPLEFT", "TOPLEFT", 0, 0, "rhtint_" .. key, filter, 1,
                    MakeTintInit(b, rows, key), oneLayout, { includeDispelTypes = include })
                if c then break end
            end
        end
        if c then
            rows.tints[key] = c
            rows.shown[key] = true
        else
            lastDebuffError = err
        end
    end

    -- small icons: centered at the bottom of the bar (extra icons grow to the right)
    local size = math.max(8, math.floor((b.barH or 20) * (db.debuffIconPct or 33) / 100 + 0.5))
    local off = ((db.showPower and (db.powerHeight or 4)) or 0) + 1
    local iconLayout = { elementWidth = size, elementHeight = size, elementSpacing = 1, lineSpacing = 1,
                         groupSpacing = 0, elementSpacingX = 1, elementSpacingY = 1, gapX = 0 }
    local maxCount = math.min(db.debuffMax or 3, MAX_DEBUFFS)
    local iconCandidates = (db.debuffMode == "ALL") and { includeDispelTypes = ALL_DISPEL_TYPES } or nil
    local ic, ierr = BuildAuraContainer(b, "BOTTOMLEFT", "BOTTOM", -size / 2, off, "rhicons", filter,
        maxCount, MakeIconInit(size), iconLayout, iconCandidates)
    if not ic and iconCandidates then
        ic, ierr = BuildAuraContainer(b, "BOTTOMLEFT", "BOTTOM", -size / 2, off, "rhicons", filter,
            maxCount, MakeIconInit(size), iconLayout, nil)
    end
    if ic then
        rows.icons = ic
        rows.shown.icons = true
    else
        lastDebuffError = ierr
    end

    b.dbRows = rows
    PaintTints(b)
    ApplyDebuffVisibility(b)
end

local function WantsDebuffRows(b)
    if b.isPet then return false end
    if b.isRaid and not IsInRaid() then return false end
    return true
end

-- builds a couple of bars per frame so logging in doesn't hitch
local function BuildMoreDebuffRows()
    if not db or not db.showDebuffs or InCombatLockdown() then
        debuffBuilding = false
        return
    end
    local n = 0
    for _, b in ipairs(bars) do
        if not b.dbRows and not b.dbFailed and WantsDebuffRows(b) then
            BuildDebuffRows(b)
            n = n + 1
            if n >= 2 then break end
        end
    end
    if n >= 2 then
        C_Timer.After(0, BuildMoreDebuffRows)
    else
        debuffBuilding = false
        if RefreshDebuffs then RefreshDebuffs(true) end
    end
end

local function EnsureDebuffRows()
    if debuffBuilding or not db or not db.showDebuffs or InCombatLockdown() then return end
    debuffBuilding = true
    BuildMoreDebuffRows()
end

local function UpdateDebuffs(b)
    -- /rh debufftest preview (a plain tint, no real debuff needed)
    if previewIdx then
        if db.showDebuffs and not b.inactive then
            local c = db.colors[PREVIEW_TYPES[previewIdx]]
            b.tint:SetColorTexture(c[1], c[2], c[3], 1)
            b.tint:SetAlpha(db.debuffTint and ((db.debuffTintAlpha or 35) / 100) or 0)
        else
            b.tint:SetAlpha(0)
        end
        return
    end
    b.tint:SetAlpha(0)
    ApplyDebuffVisibility(b)
end

local function DebuffDiag()
    print("RelicHealer debuff diagnostic v3 (in combat: " .. tostring(InCombatLockdown()) .. ")")
    local status = "not probed yet"
    if debuffSupported ~= nil then status = debuffSupported and "available" or "NOT AVAILABLE" end
    print("  native aura widgets: " .. status)
    print("  mode: " .. ((db.debuffMode == "ALL") and "all dispel-type debuffs" or "only debuffs I can dispel"))
    local built, wanted, parts = 0, 0, 0
    for _, b in ipairs(bars) do
        if WantsDebuffRows(b) then
            wanted = wanted + 1
            if b.dbRows then
                built = built + 1
                for _ in pairs(b.dbRows.tints) do parts = parts + 1 end
                if b.dbRows.icons then parts = parts + 1 end
            end
        end
    end
    print(("  bars with debuff widgets: %d of %d   (containers: %d, expected %d)"):format(built, wanted, parts, built * 5))
    if lastDebuffError then print("  last error: " .. tostring(lastDebuffError)) end
    print("  If someone has a debuff you can dispel and nothing shows, send me this output.")
end

---------------------------------------------------------------
-- Cast tracking (works in combat; needs no aura data)
---------------------------------------------------------------
local BUTTON_INDEX = { LeftButton = 1, RightButton = 2, MiddleButton = 3, Button4 = 4, Button5 = 5 }

OnBarClick = function(self, button)
    if not db then return end
    local idx = BUTTON_INDEX[button]
    if not idx then return end
    local prefix = (IsAltKeyDown() and "alt-" or "")
        .. (IsControlKeyDown() and "ctrl-" or "")
        .. (IsShiftKeyDown() and "shift-" or "")
    local spell = db.binds[prefix .. idx]
    if spell and db.learned[spell] then
        pending = { unit = self.unit, name = spell, t = GetTime() }
    end
end

local function SpellMatches(spellID, name)
    local ok, res = pcall(function()
        local n
        if C_Spell and C_Spell.GetSpellName then n = C_Spell.GetSpellName(spellID) end
        if n == nil then return true end
        return n == name
    end)
    if not ok then return true end
    if issecretvalue and issecretvalue(res) then return true end
    return res and true or false
end

local function AddTrack(unit, name)
    local L = db.learned[name]
    if not L then return end
    tracks[unit] = tracks[unit] or {}
    tracks[unit][name] = { icon = L.icon, duration = L.duration, expires = GetTime() + L.duration }
    local b = byUnit[unit]
    if b and auraBlindCombat and InCombatLockdown() then DrawTracks(b) end
end

local castFrame = CreateFrame("Frame")
castFrame:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
castFrame:RegisterUnitEvent("UNIT_SPELLCAST_FAILED", "player")
castFrame:RegisterUnitEvent("UNIT_SPELLCAST_INTERRUPTED", "player")
castFrame:SetScript("OnEvent", function(self, event, unit, castGUID, spellID)
    if not pending or not db then return end
    if GetTime() - pending.t > 15 then pending = nil return end
    if not SpellMatches(spellID, pending.name) then return end
    if event == "UNIT_SPELLCAST_SUCCEEDED" then
        AddTrack(pending.unit, pending.name)
    end
    pending = nil
end)

C_Timer.NewTicker(0.25, function()
    if db and auraBlindCombat and InCombatLockdown() then
        for _, b in ipairs(bars) do
            if b:IsShown() then DrawTracks(b) end
        end
    end
end)

---------------------------------------------------------------
-- Diagnostics
---------------------------------------------------------------
local function AuraDiag()
    local U = C_UnitAuras
    print("RelicHealer aura diagnostic (in combat: " .. tostring(InCombatLockdown()) .. ")")
    if not U then print("  C_UnitAuras missing") return end
    local unit = "player"

    local firstID
    if U.GetUnitAuraInstanceIDs then
        local ok, ids = pcall(U.GetUnitAuraInstanceIDs, unit, "HELPFUL")
        if ok and type(ids) == "table" then
            print("  GetUnitAuraInstanceIDs: OK (" .. #ids .. " ids)")
            firstID = ids[1]
        else
            print("  GetUnitAuraInstanceIDs: FAILED  " .. tostring(ids))
        end
    else
        print("  GetUnitAuraInstanceIDs: not available")
    end

    if firstID and U.GetAuraDataByAuraInstanceID then
        local ok, d = pcall(U.GetAuraDataByAuraInstanceID, unit, firstID)
        if ok and type(d) == "table" then
            print("  GetAuraDataByAuraInstanceID: OK (returned data)")
        else
            print("  GetAuraDataByAuraInstanceID: FAILED/nil  " .. tostring(d))
        end
    end
    if firstID and GetAuraDuration then
        local ok, d = pcall(GetAuraDuration, unit, firstID)
        print("  GetAuraDuration: " .. ((ok and d) and "OK" or ("FAILED/nil  " .. tostring(d))))
    end
    if U.GetUnitAuras then
        local ok, err = pcall(U.GetUnitAuras, unit, "HELPFUL|PLAYER|RAID")
        print("  GetUnitAuras: " .. (ok and "OK" or ("FAILED  " .. tostring(err))))
    end
    print("  Run this once out of combat and once in combat, and compare.")
end

local function ShowLearned()
    local names = {}
    for name in pairs(db.learned) do names[#names + 1] = name end
    table.sort(names)
    if #names == 0 then
        print("RelicHealer: no HoTs learned yet. Cast a HoT on someone out of combat (with auto-HoT icons on) and it will be learned.")
        return
    end
    print("RelicHealer learned HoTs:")
    for _, name in ipairs(names) do
        print(("  %s  (%ds)"):format(name, math.floor(db.learned[name].duration + 0.5)))
    end
end

---------------------------------------------------------------
-- Bar updates (each stage isolated; an error prints once)
---------------------------------------------------------------
local reported, reportCount = {}, 0
local function Stage(stage, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then
        local key = stage .. tostring(err)
        if not reported[key] and reportCount < 8 then
            reported[key] = true
            reportCount = reportCount + 1
            print("|cffff5555RelicHealer error in " .. stage .. ":|r " .. tostring(err))
        end
    end
end

local function UpdateBarState(b)
    local unit = b.unit

    local label = UnitName(unit) or ""
    if unit == "focus" then label = "Focus: " .. label end
    b.name:SetText(label)

    local connected = UnitIsConnected(unit)
    local dead = UnitIsDeadOrGhost(unit)
    b.connected = connected
    b.inactive = (not connected) or dead
    b.alive = false

    if not connected then
        b.health:SetStatusBarColor(0.35, 0.35, 0.35)
        b.health:SetMinMaxValues(0, 1)
        b.health:SetValue(1)
        b.absorb:Hide()
        b.incoming:Hide()
        b.status:SetText("Offline")
        b.status:SetTextColor(0.7, 0.7, 0.7)
    elseif dead then
        b.health:SetStatusBarColor(0.35, 0.35, 0.35)
        b.health:SetMinMaxValues(0, 1)
        b.health:SetValue(0)
        b.absorb:Hide()
        b.incoming:Hide()
        b.status:SetText(UnitIsGhost(unit) and "Ghost" or "Dead")
        b.status:SetTextColor(1, 0.25, 0.25)
    else
        -- pets take the class color of their owner
        local colorUnit = b.owner or unit
        local r, g, bl
        if b.owner or UnitIsPlayer(unit) then
            local _, class = UnitClass(colorUnit)
            local c = class and RAID_CLASS_COLORS[class]
            if c then r, g, bl = c.r, c.g, c.b end
        end
        if not r then
            if UnitIsFriend("player", unit) then r, g, bl = 0.2, 0.8, 0.2
            else r, g, bl = 0.8, 0.2, 0.2 end
        end
        b.health:SetStatusBarColor(r, g, bl)

        b.health:SetMinMaxValues(0, UnitHealthMax(unit))
        b.health:SetValue(UnitHealth(unit))
        b.absorb:Show()
        b.incoming:Show()
        b.status:SetText("")
        b.alive = true
    end
end

local function UpdateBar(b)
    if not UnitExists(b.unit) then return end
    Stage("health/state", UpdateBarState, b)
    if b.alive then Stage("heal prediction", UpdatePrediction, b) end
    Stage("resource bar", UpdatePower, b)
    Stage("aggro", UpdateAggro, b)
    Stage("health text", UpdateHealthText, b)
    Stage("role icon", UpdateRole, b)
    Stage("buff icons", UpdateAuras, b)
    Stage("debuffs", UpdateDebuffs, b)
    Stage("indicators", UpdateIndicators, b)
end

-- build the bars
for _, unit in ipairs(PARTY_UNITS) do
    partyBars[#partyBars + 1] = CreateBar(unit, false, partyContainer)
end
for i = 1, 40 do
    raidBars[i] = CreateBar("raid" .. i, true, raidContainer)
end
focusBar = CreateBar("focus", false, focusAnchor)

local function UpdateAll()
    for _, b in ipairs(bars) do UpdateBar(b) end
end

local function UpdateAllIndicators()
    for _, b in ipairs(bars) do
        if b:IsShown() then Stage("indicators", UpdateIndicators, b) end
    end
end

-- after a resource-bar option changes
local function RefreshPower()
    for _, b in ipairs(bars) do
        ApplyPowerLayout(b)
        if UnitExists(b.unit) then Stage("resource bar", UpdatePower, b) end
    end
end

-- after an aggro option changes
local function RefreshAggro()
    for _, b in ipairs(bars) do
        ApplyAggroStyle(b)
        if UnitExists(b.unit) then Stage("aggro", UpdateAggro, b) end
    end
end

-- after a debuff option changes (also builds the widgets if they are missing)
RefreshDebuffs = function(skipBuild)
    for _, b in ipairs(bars) do
        PaintTints(b)
        if not InCombatLockdown() then ApplyDebuffMax(b) end
        Stage("debuffs", UpdateDebuffs, b)
    end
    if skipBuild ~= true then EnsureDebuffRows() end
end

local function StartDebuffPreview()
    print("RelicHealer: previewing dispel colors on all visible bars...")
    for step = 1, #PREVIEW_TYPES do
        C_Timer.After((step - 1) * 2.5, function()
            previewIdx = step
            print("  " .. PREVIEW_LABELS[PREVIEW_TYPES[step]])
            RefreshDebuffs(true)
        end)
    end
    C_Timer.After(#PREVIEW_TYPES * 2.5, function()
        previewIdx = nil
        RefreshDebuffs(true)
    end)
end

local function FindRaidSelf()
    raidSelf = nil
    if IsInRaid() then
        for i = 1, 40 do
            if UnitIsUnit("raid" .. i, "player") then
                raidSelf = raidBars[i]
                break
            end
        end
    end
end

---------------------------------------------------------------
-- Range fading
---------------------------------------------------------------
local function UpdateRange()
    if not db then return end
    for _, b in ipairs(bars) do
        if b:IsShown() then
            local unit = b.unit
            if b.inactive then
                b:SetAlpha(0.6)
            elseif unit == "player" or unit == "focus" or not db.rangeFade then
                b:SetAlpha(1)
            else
                local inRange = UnitInRange(unit)
                if b.SetAlphaFromBoolean then
                    b:SetAlphaFromBoolean(inRange, 1, db.rangeAlpha)
                else
                    b:SetAlpha(inRange and 1 or db.rangeAlpha)
                end
            end
        end
    end
end
C_Timer.NewTicker(0.2, UpdateRange)

C_Timer.NewTicker(0.5, function()
    if db and IsInRaid() then
        for _, b in ipairs(raidBars) do
            if b:IsShown() then UpdateBar(b) end
        end
    end
end)

-- threat changes often and its events are unreliable for group members,
-- so while in combat the aggro border is refreshed on a short timer
C_Timer.NewTicker(0.25, function()
    if db and db.showAggro and InCombatLockdown() then
        for _, b in ipairs(bars) do
            if b:IsShown() then Stage("aggro", UpdateAggro, b) end
        end
    end
end)

---------------------------------------------------------------
-- Test mode (/rh test or the button in General): sample frames you can
-- drag around. They are plain decorative frames, separate from the real
-- bars, so they work with or without a group and never touch secure code.
---------------------------------------------------------------
local LayoutGhosts, SetTestMode
do
local FAKE_MAX = 32000
local ghostMain, ghostPets = {}, {}
local ghostFocus

local testMainHolder = CreateFrame("Frame", nil, container)
testMainHolder:SetSize(1, 1)
testMainHolder:SetPoint("TOPLEFT", container, "TOPLEFT", 0, 0)
testMainHolder:SetFrameLevel(container:GetFrameLevel() + 80)
testMainHolder:Hide()

local testPetHolder = CreateFrame("Frame", nil, petAnchor)
testPetHolder:SetSize(1, 1)
testPetHolder:SetPoint("TOPLEFT", petAnchor, "TOPLEFT", 0, 0)
testPetHolder:SetFrameLevel(petAnchor:GetFrameLevel() + 80)
testPetHolder:Hide()

local function NewGhost(parent)
    local g = CreateFrame("Frame", nil, parent)
    g.bg = g:CreateTexture(nil, "BACKGROUND")
    g.bg:SetAllPoints()
    g.bg:SetColorTexture(0.08, 0.08, 0.08, 1)
    g.fill = g:CreateTexture(nil, "ARTWORK", nil, 0)
    g.fill:SetTexture(BAR_TEXTURE)
    g.shield = g:CreateTexture(nil, "ARTWORK", nil, 1)
    g.shield:SetColorTexture(1, 1, 1, 0.6)
    g.inc = g:CreateTexture(nil, "ARTWORK", nil, 2)
    g.inc:SetColorTexture(0.2, 1, 0.4, 0.55)
    g.power = g:CreateTexture(nil, "ARTWORK", nil, 1)
    g.power:SetColorTexture(0.1, 0.4, 1, 1)
    g.tint = g:CreateTexture(nil, "ARTWORK", nil, 3)
    g.tint:SetAllPoints()
    g.tint:Hide()
    g.dicon = g:CreateTexture(nil, "OVERLAY", nil, 1)
    g.dicon:SetTexture(QUESTION_ICON)
    g.dicon:Hide()
    g.edges = {}
    for i = 1, 4 do
        local e = g:CreateTexture(nil, "OVERLAY", nil, 2)
        e:SetColorTexture(1, 0.1, 0.1, 1)
        e:Hide()
        g.edges[i] = e
    end
    g.role = g:CreateTexture(nil, "OVERLAY")
    g.role:SetTexture(ROLE_TEXTURE)
    g.role:Hide()
    g.name = g:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    g.name:SetJustifyH("LEFT")
    g.name:SetWordWrap(false)
    g.hp = g:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    g.hp:SetPoint("RIGHT", g, "RIGHT", -4, 0)
    g.hp:SetJustifyH("RIGHT")
    g.status = g:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    g.status:SetPoint("CENTER", 0, 0)
    g:Hide()
    return g
end

local function GetGhost(pool, parent, i)
    if not pool[i] then pool[i] = NewGhost(parent) end
    return pool[i]
end

local function FakeNum(n)
    if n >= 1000 then return string.format("%.1fk", n / 1000) end
    return tostring(math.floor(n))
end

local function PlaceGhostEdges(g, t, r, gr, b, a)
    local e = g.edges
    e[1]:ClearAllPoints(); e[1]:SetPoint("TOPLEFT");    e[1]:SetPoint("TOPRIGHT");    e[1]:SetHeight(t)
    e[2]:ClearAllPoints(); e[2]:SetPoint("BOTTOMLEFT"); e[2]:SetPoint("BOTTOMRIGHT"); e[2]:SetHeight(t)
    e[3]:ClearAllPoints(); e[3]:SetPoint("TOPLEFT");    e[3]:SetPoint("BOTTOMLEFT");  e[3]:SetWidth(t)
    e[4]:ClearAllPoints(); e[4]:SetPoint("TOPRIGHT");   e[4]:SetPoint("BOTTOMRIGHT"); e[4]:SetWidth(t)
    for i = 1, 4 do e[i]:SetColorTexture(r, gr, b, a) end
end

-- draws one sample bar using your current settings
local function StyleGhost(g, spec, w, h)
    g:SetSize(w, h)
    local powerH = 0
    if db.showPower and not spec.dead then
        powerH = math.min(db.powerHeight or 4, h - 6)
        if powerH < 1 then powerH = 0 end
    end
    local hh = h - powerH
    local c = RAID_CLASS_COLORS[spec.class] or { r = 0.5, g = 0.5, b = 0.5 }
    local hp = spec.dead and 0 or (spec.hp or 1)

    g.fill:ClearAllPoints()
    g.fill:SetPoint("TOPLEFT", g, "TOPLEFT", 0, 0)
    g.fill:SetSize(math.max(w * hp, 0.01), hh)
    g.fill:SetVertexColor(c.r, c.g, c.b, 1)

    local x = w * hp
    local sw = math.min(w - x, w * (spec.shield or 0))
    if sw > 0.5 then
        g.shield:ClearAllPoints()
        g.shield:SetPoint("TOPLEFT", g, "TOPLEFT", x, 0)
        g.shield:SetSize(sw, hh)
        g.shield:Show()
        x = x + sw
    else
        g.shield:Hide()
    end
    local iw = math.min(w - x, w * (spec.inc or 0))
    if iw > 0.5 then
        g.inc:ClearAllPoints()
        g.inc:SetPoint("TOPLEFT", g, "TOPLEFT", x, 0)
        g.inc:SetSize(iw, hh)
        g.inc:Show()
    else
        g.inc:Hide()
    end

    if powerH > 0 then
        g.power:ClearAllPoints()
        g.power:SetPoint("BOTTOMLEFT", g, "BOTTOMLEFT", 0, 0)
        g.power:SetSize(w * 0.75, powerH)
        g.power:Show()
    else
        g.power:Hide()
    end

    -- sample dispellable debuff: bar tint + small icon
    if spec.debuff and db.showDebuffs then
        local col = db.colors[spec.debuff]
        if db.debuffTint then
            g.tint:SetColorTexture(col[1], col[2], col[3], (db.debuffTintAlpha or 35) / 100)
            g.tint:Show()
        else
            g.tint:Hide()
        end
        if db.debuffIcons then
            local size = math.max(8, math.floor(h * (db.debuffIconPct or 33) / 100 + 0.5))
            g.dicon:SetSize(size, size)
            g.dicon:ClearAllPoints()
            g.dicon:SetPoint("BOTTOM", g, "BOTTOM", 0, powerH + 1)
            g.dicon:Show()
        else
            g.dicon:Hide()
        end
    else
        g.tint:Hide()
        g.dicon:Hide()
    end

    -- sample aggro border
    if spec.aggro and db.showAggro then
        local a = db.colors.aggro
        if db.aggroStyle == "GLOW" then
            PlaceGhostEdges(g, math.max(2, math.floor((db.aggroGlowSize or 6) / 2)), a[1], a[2], a[3], 0.45)
        else
            PlaceGhostEdges(g, db.aggroThickness or 2, a[1], a[2], a[3], 1)
        end
        for i = 1, 4 do g.edges[i]:Show() end
    else
        for i = 1, 4 do g.edges[i]:Hide() end
    end

    -- role icon, name, health text
    local rs = math.min(16, h - 4)
    local coords = spec.role and ROLE_COORDS[spec.role]
    if coords then
        g.role:SetSize(rs, rs)
        g.role:ClearAllPoints()
        g.role:SetPoint("LEFT", g, "LEFT", 3, 0)
        g.role:SetTexCoord(unpack(coords))
        g.role:Show()
    else
        g.role:Hide()
    end
    local nx = 3 + rs + 3
    g.name:ClearAllPoints()
    g.name:SetPoint("LEFT", g, "LEFT", nx, 0)
    g.name:SetWidth(math.max(10, w - nx - HealthReserve() - 3))
    g.name:SetText(spec.name or "")
    if spec.dead then g.name:SetTextColor(0.6, 0.6, 0.6) else g.name:SetTextColor(1, 1, 1) end

    local path, _, flags = GameFontHighlightSmall:GetFont()
    g.hp:SetFont(path, db.healthFontSize or 10, flags)
    if spec.dead then
        g.hp:SetText("")
        g.status:SetText("Dead")
        g.status:SetTextColor(1, 0.25, 0.25)
    else
        g.status:SetText("")
        local txt = ""
        if db.showHealthText then
            local pct = math.floor(hp * 100 + 0.5)
            local mode = db.healthFormat
            if mode == "PERCENT" then
                txt = pct .. "%"
            elseif mode == "DEFICIT" then
                txt = (hp >= 1) and "" or ("-" .. FakeNum((1 - hp) * FAKE_MAX))
            elseif mode == "CURRENT" then
                txt = FakeNum(hp * FAKE_MAX)
            else
                txt = FakeNum(hp * FAKE_MAX) .. "  " .. pct .. "%"
            end
        end
        g.hp:SetText(txt)
    end
    g:Show()
end

local PARTY_CLASSES = { "WARRIOR", "PALADIN", "HUNTER", "ROGUE", "PRIEST", "SHAMAN", "MAGE", "WARLOCK", "DRUID" }

local function PartySpecs()
    local _, pclass = UnitClass("player")
    return {
        { name = "Tankadin", class = "PALADIN", role = "TANK",    hp = 0.88, shield = 0.08, aggro = true },
        { name = UnitName("player") or "You", class = pclass or "PRIEST", role = "HEALER", hp = 0.64, inc = 0.20 },
        { name = "Stabby",   class = "ROGUE",   role = "DAMAGER", hp = 0.40, debuff = "magic" },
        { name = "Frosty",   class = "MAGE",    role = "DAMAGER", hp = 0.92, debuff = "curse" },
        { name = "Fallen",   class = "HUNTER",  role = "DAMAGER", dead = true },
    }
end

local function RaidSpec(i)
    local role = "DAMAGER"
    if i <= 2 then role = "TANK" elseif i % 5 == 0 then role = "HEALER" end
    local types = { "magic", "curse", "disease", "poison" }
    return {
        name = "Raider" .. i,
        class = PARTY_CLASSES[(i - 1) % #PARTY_CLASSES + 1],
        role = role,
        hp = 0.30 + ((i * 37) % 70) / 100,
        aggro = (i == 1),
        dead = (i == 13),
        debuff = (i % 7 == 0) and types[(i / 7) % 4 + 1] or nil,
    }
end

local PET_SPECS = {
    { name = "Wolf",     class = "HUNTER",  hp = 0.90 },
    { name = "Imp",      class = "WARLOCK", hp = 0.70 },
    { name = "Elemental", class = "MAGE",   hp = 0.55 },
    { name = "Bear",     class = "DRUID",   hp = 0.95 },
    { name = "Ghoul",    class = "PRIEST",  hp = 0.40 },
    { name = "Cat",      class = "HUNTER",  hp = 0.80 },
}

function LayoutGhosts()
    if not (TEST.mode and db) then return end
    local pw, ph, ps = db.width, db.height, db.spacing
    local rw, rh, rs = db.raidWidth, db.raidHeight, db.raidSpacing

    for _, g in ipairs(ghostMain) do g:Hide() end
    for _, g in ipairs(ghostPets) do g:Hide() end

    local mainH
    if TEST.raid then
        local auraRoom = db.raidAuras and (MAX_RAID_AURAS * (rh - 3) + 3) or 0
        local colStep = rw + db.raidColSpacing + auraRoom
        local rowStep = rh + rs
        for i = 1, 20 do
            local g = GetGhost(ghostMain, testMainHolder, i)
            StyleGhost(g, RaidSpec(i), rw, rh)
            g:ClearAllPoints()
            g:SetPoint("TOPLEFT", testMainHolder, "TOPLEFT",
                math.floor((i - 1) / 5) * colStep, -((i - 1) % 5) * rowStep)
        end
        mainH = 5 * rowStep
        for i = 1, #PET_SPECS do
            local g = GetGhost(ghostPets, testPetHolder, i)
            StyleGhost(g, PET_SPECS[i], rw, rh)
            g:ClearAllPoints()
            g:SetPoint("TOPLEFT", testPetHolder, "TOPLEFT",
                math.floor((i - 1) / 5) * (rw + db.raidColSpacing), -((i - 1) % 5) * rowStep)
        end
    else
        local specs = PartySpecs()
        for i = 1, #specs do
            local g = GetGhost(ghostMain, testMainHolder, i)
            StyleGhost(g, specs[i], pw, ph)
            g:ClearAllPoints()
            g:SetPoint("TOPLEFT", testMainHolder, "TOPLEFT", 0, -(i - 1) * (ph + ps))
        end
        mainH = #specs * (ph + ps)
        for i = 1, 5 do
            local g = GetGhost(ghostPets, testPetHolder, i)
            StyleGhost(g, PET_SPECS[i], pw, ph)
            g:ClearAllPoints()
            g:SetPoint("TOPLEFT", testPetHolder, "TOPLEFT", 0, -(i - 1) * (ph + ps))
        end
    end

    -- sample focus bar, under the main group
    ghostFocus = ghostFocus or NewGhost(testMainHolder)
    StyleGhost(ghostFocus, { name = "Focus: Tankadin", class = "PALADIN", hp = 0.75 }, pw, ph)
    ghostFocus:ClearAllPoints()
    ghostFocus:SetPoint("TOPLEFT", testMainHolder, "TOPLEFT", 0, -(mainH + FOCUS_GAP))
end

function SetTestMode(on)
    on = on and true or false
    if on == TEST.mode or not db then return end
    if on and InCombatLockdown() then
        print("RelicHealer: can't start test mode in combat")
        return
    end
    TEST.mode = on
    if on then
        TEST.prevUnlocked = handle:IsShown()
        SetUnlocked(true)
        testMainHolder:Show()
        testPetHolder:Show()
        LayoutGhosts()
        print("RelicHealer: test mode on. Drag the green handle (main frames) and the blue handle (pets). Use the same button, or /rh test, to stop.")
    else
        testMainHolder:Hide()
        testPetHolder:Hide()
        SetUnlocked(TEST.prevUnlocked)
    end
    if TEST.refresh then TEST.refresh() end
end

-- keeps the samples in step with option changes
C_Timer.NewTicker(0.5, function()
    if TEST.mode and db then LayoutGhosts() end
end)
end -- test mode

---------------------------------------------------------------
-- Raid layout (positions every raid bar; out of combat only)
---------------------------------------------------------------
local function ComputeRaidSlots()
    local entries = {}
    if IsInRaid() then
        for i = 1, 40 do
            local name, _, subgroup, _, _, _, _, _, _, _, _, combatRole = GetRaidRosterInfo(i)
            if name then
                entries[#entries + 1] = {
                    i = i,
                    name = name,
                    group = subgroup or math.ceil(i / 5),
                    role = combatRole or UnitGroupRolesAssigned("raid" .. i) or "NONE",
                }
            end
        end
    end

    local slots = {}
    local cols, rows = 0, 0

    if db.raidMode == "ROLE" then
        local per = math.max(1, db.raidRows)
        table.sort(entries, function(a, b)
            local ra, rb = ROLE_ORDER[a.role] or 4, ROLE_ORDER[b.role] or 4
            if ra ~= rb then return ra < rb end
            if a.name ~= b.name then return a.name < b.name end
            return a.i < b.i
        end)
        local k = 0
        for _, e in ipairs(entries) do
            slots[e.i] = { col = math.floor(k / per), row = k % per }
            k = k + 1
        end
        cols = math.ceil(k / per)
        rows = math.min(per, k)
        for i = 1, 40 do
            if not slots[i] then
                slots[i] = { col = math.floor(k / per), row = k % per }
                k = k + 1
            end
        end
    else
        local byGroup = {}
        for _, e in ipairs(entries) do
            byGroup[e.group] = byGroup[e.group] or {}
            table.insert(byGroup[e.group], e)
        end
        local col = 0
        for g = 1, 8 do
            local list = byGroup[g]
            if list then
                if db.roleSort then
                    table.sort(list, function(a, b)
                        local ra, rb = ROLE_ORDER[a.role] or 4, ROLE_ORDER[b.role] or 4
                        if ra ~= rb then return ra < rb end
                        return a.i < b.i
                    end)
                else
                    table.sort(list, function(a, b) return a.i < b.i end)
                end
                for r, e in ipairs(list) do
                    slots[e.i] = { col = col, row = r - 1 }
                    if r > rows then rows = r end
                end
                col = col + 1
            end
        end
        cols = col
        local k = 0
        for i = 1, 40 do
            if not slots[i] then
                slots[i] = { col = cols + math.floor(k / 5), row = k % 5 }
                k = k + 1
            end
        end
    end
    return slots, cols, rows
end

-- Packs the pets that exist into columns of 5; pets that don't exist wait after them.
local function LayoutPets(list, parent, w, h, s, colGap, strip)
    local PER_COL = 5
    local used, parked = {}, {}
    for _, b in ipairs(list) do
        if UnitExists(b.unit) then used[#used + 1] = b else parked[#parked + 1] = b end
    end
    local slot = 0
    local function place(b)
        local col = math.floor(slot / PER_COL)
        local row = slot % PER_COL
        SizeBar(b, w, h)
        b:ClearAllPoints()
        if db.horizontal then
            -- lines of up to 5 bars side by side, extra lines below; buff strip above each line
            strip = strip or 0
            b:SetPoint("TOPLEFT", parent, "TOPLEFT", row * (w + s), -(col * (strip + h + colGap) + strip))
        else
            b:SetPoint("TOPLEFT", parent, "TOPLEFT", col * (w + colGap), -row * (h + s))
        end
        slot = slot + 1
    end
    for _, b in ipairs(used) do place(b) end
    local count = slot
    for _, b in ipairs(parked) do place(b) end
    return math.ceil(count / PER_COL), math.min(PER_COL, count)
end

local function Layout()
    if not db then return end
    if InCombatLockdown() then
        pendingLayout = true
        return
    end

    local pw, ph, ps = db.width, db.height, db.spacing
    -- party order: normally fixed (you, party1..4); with role sort, bars that
    -- exist go tank > healer > DPS and empty slots wait at the end
    local order = {}
    for i, b in ipairs(partyBars) do order[i] = b end
    if db.roleSort then
        local idx = {}
        for i, b in ipairs(partyBars) do idx[b] = i end
        table.sort(order, function(a, b)
            local ea = UnitExists(a.unit) and true or false
            local eb = UnitExists(b.unit) and true or false
            if ea ~= eb then return ea end
            local ra = ROLE_ORDER[UnitGroupRolesAssigned(a.unit)] or 4
            local rb = ROLE_ORDER[UnitGroupRolesAssigned(b.unit)] or 4
            if ra ~= rb then return ra < rb end
            return idx[a] < idx[b]
        end)
    end
    -- horizontal mode: bars run left to right and buffs sit in a strip above them
    local horiz = db.horizontal and true or false
    local function Strip(isRaid, barH)
        local allowed = db.showAuras and ((not isRaid) or db.raidAuras)
        return (horiz and allowed) and (barH - 1) or 0
    end
    local pStrip = Strip(false, ph)
    for i, b in ipairs(order) do
        SizeBar(b, pw, ph)
        b:ClearAllPoints()
        if horiz then
            b:SetPoint("TOPLEFT", partyContainer, "TOPLEFT", (i - 1) * (pw + ps), -pStrip)
        else
            b:SetPoint("TOPLEFT", partyContainer, "TOPLEFT", 0, -(i - 1) * (ph + ps))
        end
    end
    local partyW, partyH
    if horiz then
        partyW = #partyBars * (pw + ps) - ps
        partyH = pStrip + ph
    else
        partyW = pw
        partyH = #partyBars * (ph + ps)
    end
    partyContainer:SetSize(partyW, partyH)

    local rw, rh, rs = db.raidWidth, db.raidHeight, db.raidSpacing
    local auraRoom = (db.raidAuras and not horiz) and (MAX_RAID_AURAS * (rh - 3) + 3) or 0
    local colStep = rw + db.raidColSpacing + auraRoom
    local rowStep = rh + rs
    local rStrip = Strip(true, rh)
    local xStep = rw + rs                       -- horizontal: next bar in the line
    local lineStep = rStrip + rh + db.raidColSpacing   -- horizontal: next line (group / column)
    local slots, cols, rows = ComputeRaidSlots()
    for i, b in ipairs(raidBars) do
        SizeBar(b, rw, rh)
        local s = slots[i]
        b:ClearAllPoints()
        if horiz then
            -- same slots as vertical mode, turned on their side:
            -- a group (or a "column" in role mode) becomes a line
            b:SetPoint("TOPLEFT", raidContainer, "TOPLEFT", s.row * xStep, -(s.col * lineStep + rStrip))
        else
            b:SetPoint("TOPLEFT", raidContainer, "TOPLEFT", s.col * colStep, -s.row * rowStep)
        end
    end
    local raidW, raidH
    if horiz then
        raidW = math.max(rw, rows * xStep - rs)
        raidH = math.max(rStrip + rh, cols * lineStep - db.raidColSpacing)
    else
        raidW = math.max(rw, cols * colStep - db.raidColSpacing)
        raidH = math.max(rowStep, rows * rowStep)
    end
    raidContainer:SetSize(raidW, raidH)

    local w, h
    if IsInRaid() then w, h = raidW, raidH else w, h = partyW, partyH end
    w = math.max(w, 100)

    -- pets: their own group under the main bars
    local petW, petH = 0, 0
    if db.showPets and petBarsBuilt then
        if IsInRaid() then
            local pcols, prows = LayoutPets(petRaidBars, petRaidContainer, rw, rh, rs, db.raidColSpacing, rStrip)
            if horiz then
                petW = math.max(rw, prows * (rw + rs) - rs)
                petH = pcols * (rStrip + rh + db.raidColSpacing) - (pcols > 0 and db.raidColSpacing or 0)
            else
                petW = math.max(rw, pcols * (rw + db.raidColSpacing) - db.raidColSpacing)
                petH = prows * (rh + rs)
            end
        else
            local pcols, prows = LayoutPets(petPartyBars, petPartyContainer, pw, ph, ps, horiz and ps or 0, pStrip)
            if horiz then
                petW = math.max(pw, prows * (pw + ps) - ps)
                petH = pcols * (pStrip + ph + ps) - (pcols > 0 and ps or 0)
            else
                petW = pw
                petH = prows * (ph + ps)
            end
        end
    end
    -- pets are a separate group now: they don't change the main frame's size
    petContainer:SetSize(math.max(petW, 1), math.max(petH, 1))

    local focusTop = h + FOCUS_GAP + Strip(false, ph)

    -- detached focus bar: the main frame doesn't reserve room for it
    container:SetSize(w, db.focusDetached and h or (focusTop + ph))
    handle:SetSize(horiz and math.min(w, 140) or w, 16)

    focusAnchor:SetSize(pw, ph)
    TEST.applyFocus(focusTop)
    SizeBar(focusBar, pw, ph)
    focusBar:ClearAllPoints()
    focusBar:SetPoint("TOPLEFT", focusAnchor, "TOPLEFT", 0, 0)

    pendingLayout = false

    -- move grips: just under the last real bar, not under the empty slots
    local usedH
    if horiz then
        usedH = IsInRaid() and raidH or (pStrip + ph)
    elseif IsInRaid() then
        usedH = math.max(rowStep, rows * rowStep) - rs
    else
        local n = 1
        for i, b in ipairs(order) do
            if UnitExists(b.unit) then n = i end
        end
        usedH = n * (ph + ps) - ps
    end
    TEST.placeGrips(usedH, petH > 0)
end

local function ApplyColors()
    if not db then return end
    local t = db.colors.target
    for _, b in ipairs(bars) do
        b.absorb:SetStatusBarColor(unpack(db.colors.absorb))
        b.incoming:SetStatusBarColor(unpack(db.colors.incoming))
        for _, e in ipairs(b.tgtEdges) do
            e:SetColorTexture(t[1], t[2], t[3], t[4] or 1)
        end
        ApplyAggroStyle(b)
        PaintTints(b)
    end
end

---------------------------------------------------------------
-- Click-casting
---------------------------------------------------------------
local MOD_ROWS = {
    { "",               "None" },
    { "shift-",         "Shift" },
    { "ctrl-",          "Ctrl" },
    { "alt-",           "Alt" },
    { "ctrl-shift-",    "Ctrl+Shift" },
    { "alt-shift-",     "Alt+Shift" },
    { "alt-ctrl-",      "Alt+Ctrl" },
    { "alt-ctrl-shift-","Alt+Ctrl+Shift" },
}
local BTN_NAMES = { "Left", "Right", "Middle", "Button 4", "Button 5" }

local PREFIXES = {}
for _, r in ipairs(MOD_ROWS) do PREFIXES[#PREFIXES + 1] = r[1] end

local function PrettyKey(key)
    local prefix, btn = key:match("^(.-)(%d)$")
    if not btn then return key end
    local label = prefix
    for _, r in ipairs(MOD_ROWS) do
        if r[1] == prefix then label = r[2] break end
    end
    if prefix == "" then return BTN_NAMES[tonumber(btn)] or btn end
    return label .. " + " .. (BTN_NAMES[tonumber(btn)] or btn)
end

local function ApplyBindings()
    if not db then return end
    if InCombatLockdown() then
        pendingApply = true
        return
    end
    for _, b in ipairs(bars) do
        for _, p in ipairs(PREFIXES) do
            for btn = 1, 5 do
                b:SetAttribute(p.."type"..btn, nil)
                b:SetAttribute(p.."spell"..btn, nil)
            end
        end
        if not db.binds["1"] then
            b:SetAttribute("type1", "target")
        end
        for key, spell in pairs(db.binds) do
            local prefix, btn = key:match("^(.-)(%d)$")
            if btn then
                b:SetAttribute(prefix.."type"..btn, "spell")
                b:SetAttribute(prefix.."spell"..btn, spell)
            end
        end
    end
    pendingApply = false
end

---------------------------------------------------------------
-- Pets: their own group, colored like their owner's class.
-- The pet bars are only created the first time pets are turned on
-- (and only out of combat, because they are secure frames).
---------------------------------------------------------------
local function EnsurePetBars()
    if petBarsBuilt then return true end
    if InCombatLockdown() then return false end
    petBarsBuilt = true
    local function make(unit, owner, isRaid, parent, list)
        local b = CreateBar(unit, isRaid, parent)
        b.isPet = true
        b.owner = owner
        list[#list + 1] = b
    end
    make("pet", "player", false, petPartyContainer, petPartyBars)
    for i = 1, 4 do make("partypet" .. i, "party" .. i, false, petPartyContainer, petPartyBars) end
    for i = 1, 40 do make("raidpet" .. i, "raid" .. i, true, petRaidContainer, petRaidBars) end
    ApplyTextOptions()
    ApplyColors()
    ApplyBindings()
    return true
end

local function RefreshPets()
    if not db then return end
    if db.showPets and not petBarsBuilt then
        if not EnsurePetBars() then
            print("RelicHealer: pets will be added as soon as combat ends.")
        end
    end
    SetGroupMode()
    SetUnlocked(handle:IsShown())
    Layout()
    UpdateAll()
end

---------------------------------------------------------------
-- Spell helpers
---------------------------------------------------------------
local function SpellInfo(spell)
    if C_Spell and C_Spell.GetSpellInfo then
        return C_Spell.GetSpellInfo(spell)
    end
end

local function SpellIcon(spell)
    local info = SpellInfo(spell)
    if info and info.iconID then return info.iconID end
    if C_Spell and C_Spell.GetSpellTexture then
        local tex = C_Spell.GetSpellTexture(spell)
        if tex then return tex end
    end
    return QUESTION_ICON
end

local function CollectSpells(showAll)
    local list, seen = {}, {}
    local note

    local helpFn = C_Spell and C_Spell.IsSpellHelpful
    if not helpFn and not showAll then
        showAll = true
        note = "Filter unavailable: showing all spells"
    end

    local bank = (Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player) or 0
    local spellType = Enum.SpellBookItemType and Enum.SpellBookItemType.Spell

    local ok, err = pcall(function()
        local lines = C_SpellBook.GetNumSpellBookSkillLines()
        for i = 1, lines do
            local line = C_SpellBook.GetSpellBookSkillLineInfo(i)
            if line and not line.offSpecID then
                local first = line.itemIndexOffset + 1
                local last = line.itemIndexOffset + line.numSpellBookItems
                for idx = first, last do
                    local item = C_SpellBook.GetSpellBookItemInfo(idx, bank)
                    if item and item.spellID and not item.isPassive
                       and (not spellType or item.itemType == spellType) then
                        local name = item.name
                        if not name then
                            local info = SpellInfo(item.spellID)
                            name = info and info.name
                        end
                        if name and not seen[name] then
                            local helpful = showAll or helpFn(item.spellID)
                            if helpful then
                                seen[name] = true
                                list[#list + 1] = {
                                    name = name,
                                    id = item.spellID,
                                    icon = item.iconID or SpellIcon(item.spellID),
                                }
                            end
                        end
                    end
                end
            end
        end
    end)

    if not ok then
        return {}, "Couldn't read spellbook: " .. tostring(err)
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    return list, note
end

---------------------------------------------------------------
-- Theme: Green (sleek, modern) or Classic (Blizzard look).
-- Only the options window and spell picker are themed.
-- To change the green palette, edit the GREEN table below.
---------------------------------------------------------------
local GREEN = {
    bg       = { 0.035, 0.060, 0.050, 0.97 },
    header   = { 0.050, 0.130, 0.090, 1 },
    border   = { 0.120, 0.620, 0.400, 1 },
    border2  = { 0.140, 0.400, 0.280, 1 },
    accent   = { 0.250, 0.900, 0.550, 1 },
    btn      = { 0.070, 0.150, 0.110, 1 },
    btnHover = { 0.100, 0.280, 0.190, 1 },
    btnSel   = { 0.120, 0.580, 0.370, 1 },
    track    = { 0.090, 0.170, 0.130, 1 },
}
local GREEN_FONT = "Fonts\\ARIALN.TTF"

local function IsGreen() return db and db.theme == "GREEN" end

local fontsMade = false
local function MakeFonts()
    if fontsMade then return end
    fontsMade = true
    local t = CreateFont("RhaanzHealGreenText")
    t:SetFont(GREEN_FONT, 12, "")
    t:SetTextColor(0.88, 0.97, 0.92)
    local h = CreateFont("RhaanzHealGreenHeader")
    h:SetFont(GREEN_FONT, 13, "OUTLINE")
    h:SetTextColor(0.25, 0.90, 0.55)
    local n = CreateFont("RhaanzHealGreenNote")
    n:SetFont(GREEN_FONT, 11, "")
    n:SetTextColor(0.50, 0.66, 0.58)
    local s = CreateFont("RhaanzHealGreenSel")
    s:SetFont(GREEN_FONT, 12, "OUTLINE")
    s:SetTextColor(1, 1, 1)
    local ti = CreateFont("RhaanzHealGreenTitle")
    ti:SetFont(GREEN_FONT, 14, "OUTLINE")
    ti:SetTextColor(0.25, 0.90, 0.55)
end

local function HeaderFont()
    if IsGreen() then MakeFonts() return "RhaanzHealGreenHeader" end
    return "GameFontNormal"
end
local function TextFont()
    if IsGreen() then MakeFonts() return "RhaanzHealGreenText" end
    return "GameFontHighlight"
end
local function NoteFont()
    if IsGreen() then MakeFonts() return "RhaanzHealGreenNote" end
    return "GameFontDisableSmall"
end

local function Flat(frame, bg, border)
    frame:SetBackdrop({ bgFile = FLAT_TEXTURE, edgeFile = FLAT_TEXTURE, edgeSize = 1 })
    frame:SetBackdropColor(bg[1], bg[2], bg[3], bg[4] or 1)
    frame:SetBackdropBorderColor(border[1], border[2], border[3], border[4] or 1)
end

local function NewButton(parent, w, h, text)
    if not IsGreen() then
        local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
        b:SetSize(w, h)
        b:SetText(text or "")
        return b
    end
    MakeFonts()
    local b = CreateFrame("Button", nil, parent, "BackdropTemplate")
    b:SetSize(w, h)
    b:SetNormalFontObject("RhaanzHealGreenText")
    b:SetHighlightFontObject("RhaanzHealGreenText")
    b:SetDisabledFontObject("RhaanzHealGreenSel")
    b:SetText(text or "")
    local hover = false
    function b.Paint()
        if b:IsEnabled() then
            Flat(b, hover and GREEN.btnHover or GREEN.btn, hover and GREEN.accent or GREEN.border2)
        else
            Flat(b, GREEN.btnSel, GREEN.accent)
        end
    end
    b:HookScript("OnEnter", function() hover = true; b.Paint() end)
    b:HookScript("OnLeave", function() hover = false; b.Paint() end)
    pcall(b.HookScript, b, "OnEnable", function() b.Paint() end)
    pcall(b.HookScript, b, "OnDisable", function() b.Paint() end)
    b.Paint()
    return b
end

local function NewCheckbox(parent)
    if not IsGreen() then
        return CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    end
    local cb = CreateFrame("CheckButton", nil, parent, "BackdropTemplate")
    cb:SetSize(18, 18)
    Flat(cb, GREEN.track, GREEN.border2)
    cb:SetCheckedTexture(FLAT_TEXTURE)
    local ct = cb:GetCheckedTexture()
    ct:ClearAllPoints()
    ct:SetPoint("TOPLEFT", 4, -4)
    ct:SetPoint("BOTTOMRIGHT", -4, 4)
    ct:SetVertexColor(GREEN.accent[1], GREEN.accent[2], GREEN.accent[3], 1)
    cb:HookScript("OnEnter", function(self) self:SetBackdropBorderColor(unpack(GREEN.accent)) end)
    cb:HookScript("OnLeave", function(self) self:SetBackdropBorderColor(unpack(GREEN.border2)) end)
    return cb
end

local function NewEditBox(parent, w, h)
    if not IsGreen() then
        local e = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
        e:SetSize(w, h)
        e:SetAutoFocus(false)
        return e
    end
    MakeFonts()
    local e = CreateFrame("EditBox", nil, parent, "BackdropTemplate")
    e:SetSize(w, h)
    Flat(e, GREEN.track, GREEN.border2)
    e:SetFontObject("RhaanzHealGreenText")
    e:SetTextInsets(6, 6, 0, 0)
    e:SetAutoFocus(false)
    e:HookScript("OnEditFocusGained", function(self) self:SetBackdropBorderColor(unpack(GREEN.accent)) end)
    e:HookScript("OnEditFocusLost", function(self) self:SetBackdropBorderColor(unpack(GREEN.border2)) end)
    return e
end

-- a window: Blizzard frame (Classic) or flat green frame with a header bar (Green)
local function NewWindow(name, w, h, title)
    local f
    if IsGreen() then
        MakeFonts()
        f = CreateFrame("Frame", name, UIParent, "BackdropTemplate")
        f:SetSize(w, h)
        Flat(f, GREEN.bg, GREEN.border)

        f.headerBar = f:CreateTexture(nil, "BACKGROUND")
        f.headerBar:SetPoint("TOPLEFT", 1, -1)
        f.headerBar:SetPoint("TOPRIGHT", -1, -1)
        f.headerBar:SetHeight(26)
        f.headerBar:SetColorTexture(unpack(GREEN.header))

        f.headerLine = f:CreateTexture(nil, "ARTWORK")
        f.headerLine:SetPoint("TOPLEFT", f.headerBar, "BOTTOMLEFT", 0, 0)
        f.headerLine:SetPoint("TOPRIGHT", f.headerBar, "BOTTOMRIGHT", 0, 0)
        f.headerLine:SetHeight(1)
        f.headerLine:SetColorTexture(GREEN.accent[1], GREEN.accent[2], GREEN.accent[3], 0.8)

        f.titleText = f:CreateFontString(nil, "OVERLAY", "RhaanzHealGreenTitle")
        f.titleText:SetPoint("LEFT", f.headerBar, "LEFT", 10, 0)

        local close = NewButton(f, 22, 20, "X")
        close:SetPoint("TOPRIGHT", -4, -4)
        close:SetScript("OnClick", function() f:Hide() end)

        f.RHSetTitle = function(text) f.titleText:SetText(text or "") end
    else
        f = CreateFrame("Frame", name, UIParent, "BasicFrameTemplateWithInset")
        f:SetSize(w, h)
        f.RHSetTitle = function(text) if f.TitleText then f.TitleText:SetText(text or "") end end
    end
    f:SetFrameStrata("DIALOG")
    f.RHSetTitle(title)
    return f
end

local function Hdr(parent, text, x, y)
    local fs = parent:CreateFontString(nil, "OVERLAY", HeaderFont())
    fs:SetPoint("TOPLEFT", x, y)
    fs:SetText(text)
    return fs
end

local function Note(parent, text)
    local fs = parent:CreateFontString(nil, "OVERLAY", NoteFont())
    fs:SetPoint("BOTTOMLEFT", 20, 8)
    fs:SetText(text)
    return fs
end

---------------------------------------------------------------
-- Options UI helpers
---------------------------------------------------------------
local ToggleOptions
do
local opt, picker
local RefreshBinds, RefreshTracked

local function MakeSlider(parent, name, label, minV, maxV, x, y, key, onChange)
    local s, text, low, high
    if IsGreen() then
        MakeFonts()
        s = CreateFrame("Slider", name, parent)
        s:SetOrientation("HORIZONTAL")
        s:SetSize(200, 14)
        s:SetPoint("TOPLEFT", x, y)

        s.track = s:CreateTexture(nil, "BACKGROUND")
        s.track:SetPoint("LEFT")
        s.track:SetPoint("RIGHT")
        s.track:SetHeight(4)
        s.track:SetColorTexture(unpack(GREEN.track))

        s.fill = s:CreateTexture(nil, "ARTWORK")
        s.fill:SetPoint("LEFT")
        s.fill:SetHeight(4)
        s.fill:SetWidth(1)
        s.fill:SetColorTexture(GREEN.accent[1], GREEN.accent[2], GREEN.accent[3], 0.85)

        s:SetThumbTexture(FLAT_TEXTURE)
        local th = s:GetThumbTexture()
        th:SetSize(8, 16)
        th:SetVertexColor(GREEN.accent[1], GREEN.accent[2], GREEN.accent[3], 1)

        text = s:CreateFontString(nil, "OVERLAY", "RhaanzHealGreenText")
        text:SetPoint("BOTTOM", s, "TOP", 0, 4)
        low = s:CreateFontString(nil, "OVERLAY", "RhaanzHealGreenNote")
        low:SetPoint("TOPLEFT", s, "BOTTOMLEFT", 0, -2)
        high = s:CreateFontString(nil, "OVERLAY", "RhaanzHealGreenNote")
        high:SetPoint("TOPRIGHT", s, "BOTTOMRIGHT", 0, -2)
    else
        s = CreateFrame("Slider", name, parent, "OptionsSliderTemplate")
        s:SetPoint("TOPLEFT", x, y)
        s:SetWidth(200)
        text = s.Text or _G[name .. "Text"]
        low  = s.Low  or _G[name .. "Low"]
        high = s.High or _G[name .. "High"]
    end

    s:SetMinMaxValues(minV, maxV)
    s:SetValueStep(1)
    if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(true) end
    if low then low:SetText(minV) end
    if high then high:SetText(maxV) end

    local function paintFill(v)
        if s.fill then
            local span = maxV - minV
            local frac = span > 0 and (v - minV) / span or 0
            s.fill:SetWidth(math.max(1, 200 * frac))
        end
    end

    s:SetValue(db[key])
    if text then text:SetText(label .. ": " .. db[key]) end
    paintFill(db[key])
    s:SetScript("OnValueChanged", function(self, v)
        v = math.floor(v + 0.5)
        if text then text:SetText(label .. ": " .. v) end
        paintFill(v)
        if db[key] ~= v then
            db[key] = v
            if onChange then onChange() else Layout() end
        end
    end)
    return s
end

local function MakeSwatch(parent, label, x, y, key)
    local btn = CreateFrame("Button", nil, parent)
    btn:SetSize(22, 22)
    btn:SetPoint("TOPLEFT", x, y)
    btn.border = btn:CreateTexture(nil, "BACKGROUND")
    btn.border:SetAllPoints()
    if IsGreen() then
        btn.border:SetColorTexture(unpack(GREEN.border2))
    else
        btn.border:SetColorTexture(0, 0, 0, 1)
    end
    btn.tex = btn:CreateTexture(nil, "ARTWORK")
    btn.tex:SetPoint("TOPLEFT", 2, -2)
    btn.tex:SetPoint("BOTTOMRIGHT", -2, 2)
    local fs = btn:CreateFontString(nil, "OVERLAY", TextFont())
    fs:SetPoint("LEFT", btn, "RIGHT", 6, 0)
    fs:SetText(label)

    local function paint()
        local c = db.colors[key]
        btn.tex:SetColorTexture(c[1], c[2], c[3], 1)
    end
    paint()

    btn:SetScript("OnClick", function()
        local c = db.colors[key]
        local old = { c[1], c[2], c[3] }
        ColorPickerFrame:SetupColorPickerAndShow({
            r = c[1], g = c[2], b = c[3],
            hasOpacity = false,
            swatchFunc = function()
                local r, g, b = ColorPickerFrame:GetColorRGB()
                c[1], c[2], c[3] = r, g, b
                paint()
                ApplyColors()
            end,
            cancelFunc = function()
                c[1], c[2], c[3] = old[1], old[2], old[3]
                paint()
                ApplyColors()
            end,
        })
    end)
    return btn
end

local function MakeCheck(parent, label, x, y, key, onChange)
    local cb = NewCheckbox(parent)
    local green = IsGreen()
    if green then cb:SetPoint("TOPLEFT", x + 4, y - 4) else cb:SetPoint("TOPLEFT", x, y) end
    local fs = parent:CreateFontString(nil, "OVERLAY", TextFont())
    fs:SetPoint("LEFT", cb, "RIGHT", green and 6 or 2, 0)
    fs:SetText(label)
    cb:SetChecked(db[key])
    cb:SetScript("OnClick", function(self)
        db[key] = self:GetChecked() and true or false
        if onChange then onChange() end
    end)
    return cb
end

-- a button that steps through a list of choices each time it is clicked
local function MakeCycleButton(parent, x, y, w, key, order, labels, prefix, onChange)
    local btn = NewButton(parent, w, 24, "")
    btn:SetPoint("TOPLEFT", x, y)
    local function paint()
        btn:SetText(prefix .. (labels[db[key]] or tostring(db[key])))
    end
    paint()
    btn:SetScript("OnClick", function()
        local idx = 1
        for i, v in ipairs(order) do
            if v == db[key] then idx = i break end
        end
        db[key] = order[idx % #order + 1]
        paint()
        if onChange then onChange() end
    end)
    return btn
end

local function BindSpell(key, spell)
    if InCombatLockdown() then
        print("RelicHealer: can't change bindings in combat")
        return false
    end
    db.binds[key] = spell
    ApplyBindings()
    RefreshBinds()
    return true
end

local function AddTracked(spell)
    for _, n in ipairs(db.tracked) do
        if n == spell then return true end
    end
    if #db.tracked >= 12 then
        print("RelicHealer: tracked buff list is full (12)")
        return false
    end
    table.insert(db.tracked, spell)
    RefreshTracked()
    UpdateAll()
    return true
end

---------------------------------------------------------------
-- Spell picker window
---------------------------------------------------------------
local PICK_COLS, PICK_SIZE, PICK_GAP = 7, 38, 4

local function FillPicker()
    local list, note = CollectSpells(picker.showAll:GetChecked())
    picker.status:SetText(note or (#list .. " spells"))

    for i, s in ipairs(list) do
        local btn = picker.btns[i]
        if not btn then
            btn = CreateFrame("Button", nil, picker.content)
            btn:SetSize(PICK_SIZE, PICK_SIZE)
            btn.icon = btn:CreateTexture(nil, "ARTWORK")
            btn.icon:SetPoint("TOPLEFT", 1, -1)
            btn.icon:SetPoint("BOTTOMRIGHT", -1, 1)
            btn.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
            btn:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
            btn:SetScript("OnClick", function(self)
                if picker.onPick(self.spell) then picker:Hide() end
            end)
            btn:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                if self.spellID then
                    GameTooltip:SetSpellByID(self.spellID)
                else
                    GameTooltip:SetText(self.spell)
                end
                GameTooltip:Show()
            end)
            btn:SetScript("OnLeave", function() GameTooltip:Hide() end)
            picker.btns[i] = btn
        end
        btn.spell, btn.spellID = s.name, s.id
        btn.icon:SetTexture(s.icon)
        local col = (i - 1) % PICK_COLS
        local row = math.floor((i - 1) / PICK_COLS)
        btn:ClearAllPoints()
        btn:SetPoint("TOPLEFT", col * (PICK_SIZE + PICK_GAP), -row * (PICK_SIZE + PICK_GAP))
        btn:Show()
    end
    for i = #list + 1, #picker.btns do picker.btns[i]:Hide() end

    local rows = math.max(1, math.ceil(#list / PICK_COLS))
    picker.content:SetHeight(rows * (PICK_SIZE + PICK_GAP))
end

local function BuildPicker()
    local green = IsGreen()
    picker = NewWindow("RhaanzHealPicker", 350, 430, "")
    picker:SetPoint("TOPLEFT", opt, "TOPRIGHT", 6, 0)
    picker:SetToplevel(true)
    picker:SetClampedToScreen(true)
    picker:EnableMouse(true)
    picker.btns = {}
    tinsert(UISpecialFrames, "RhaanzHealPicker")

    local top = green and -34 or -28

    picker.showAll = NewCheckbox(picker)
    if green then picker.showAll:SetPoint("TOPLEFT", 14, top - 4) else picker.showAll:SetPoint("TOPLEFT", 10, top) end
    local lbl = picker:CreateFontString(nil, "OVERLAY", TextFont())
    lbl:SetPoint("LEFT", picker.showAll, "RIGHT", green and 6 or 2, 0)
    lbl:SetText("Show all spells (not just heals/buffs)")
    picker.showAll:SetScript("OnClick", FillPicker)

    picker.status = picker:CreateFontString(nil, "OVERLAY", NoteFont())
    picker.status:SetPoint("TOPLEFT", 16, top - 26)

    local sf
    if green then
        sf = CreateFrame("ScrollFrame", "RhaanzHealPickerScroll", picker)
        sf:SetPoint("TOPLEFT", 14, top - 44)
        sf:SetPoint("BOTTOMRIGHT", -14, 62)
        sf:EnableMouseWheel(true)
        sf:SetScript("OnMouseWheel", function(self, delta)
            local cur = self:GetVerticalScroll()
            local mx = self:GetVerticalScrollRange()
            self:SetVerticalScroll(math.max(0, math.min(mx, cur - delta * 42)))
        end)
    else
        sf = CreateFrame("ScrollFrame", "RhaanzHealPickerScroll", picker, "UIPanelScrollFrameTemplate")
        sf:SetPoint("TOPLEFT", 12, -70)
        sf:SetPoint("BOTTOMRIGHT", -32, 62)
    end
    picker.content = CreateFrame("Frame", nil, sf)
    picker.content:SetSize(PICK_COLS * (PICK_SIZE + PICK_GAP), 10)
    sf:SetScrollChild(picker.content)

    local tl = picker:CreateFontString(nil, "OVERLAY", NoteFont())
    tl:SetPoint("BOTTOMLEFT", 16, 40)
    tl:SetText("Or type a spell name:")

    local edit = NewEditBox(picker, 220, 22)
    edit:SetPoint("BOTTOMLEFT", 22, 14)
    edit:SetScript("OnEscapePressed", edit.ClearFocus)

    local use = NewButton(picker, 60, 22, "Use")
    use:SetPoint("LEFT", edit, "RIGHT", 8, 0)
    local function useTyped()
        local spell = (edit:GetText() or ""):match("^%s*(.-)%s*$")
        if spell == "" then return end
        if picker.onPick(spell) then
            edit:SetText("")
            edit:ClearFocus()
            picker:Hide()
        end
    end
    use:SetScript("OnClick", useTyped)
    edit:SetScript("OnEnterPressed", useTyped)

    picker:SetScript("OnHide", function() GameTooltip:Hide() end)
end

local function ShowPicker(title, onPick)
    if not picker then BuildPicker() end
    picker.onPick = onPick
    picker.RHSetTitle(title)
    FillPicker()
    picker:Show()
    picker:Raise()
end

---------------------------------------------------------------
-- Options window
---------------------------------------------------------------
local CELL = 40
local COL_STEP, ROW_STEP = 48, 46
local GRID_X, GRID_Y = 118, -34
local TRACK_ROWS = 6

RefreshBinds = function()
    if not opt or not opt.cells then return end
    for _, cell in ipairs(opt.cells) do
        local spell = db.binds[cell.key]
        if spell then
            cell.icon:SetTexture(SpellIcon(spell))
            cell.icon:Show()
            cell.plus:Hide()
        else
            cell.icon:Hide()
            cell.plus:Show()
        end
    end
end

RefreshTracked = function()
    if not opt or not opt.trackRows then return end
    for i = 1, TRACK_ROWS do
        local row, name = opt.trackRows[i], db.tracked[i]
        if name then
            row.name = name
            row.icon:SetTexture(SpellIcon(name))
            row.text:SetText(name)
            row:Show()
        else
            row:Hide()
        end
    end
    local extra = #db.tracked - TRACK_ROWS
    opt.trackMore:SetText(extra > 0 and ("(+" .. extra .. " more, still active)") or "")
end

-- every tab uses the same window size (the height of the tallest one)
local TAB_HEIGHTS = { general = 530, binds = 530, raid = 530, buffs = 530, display = 530, aggro = 530, debuffs = 530 }

local function ShowTab(name)
    for k, frame in pairs(opt.tabs) do frame:SetShown(k == name) end
    for k, btn in pairs(opt.tabButtons) do
        btn:SetEnabled(k ~= name)
        if btn.Paint then btn.Paint() end
    end
    opt:SetHeight(TAB_HEIGHTS[name])
    if name == "binds" then RefreshBinds() end
    if name == "buffs" then RefreshTracked() end
end

local function BuildGeneralTab(tab)
    Hdr(tab, "Party bar size", 20, -6)

    MakeSlider(tab, "RhaanzHealSliderW", "Width",   80, 300, 24, -40, "width")
    MakeSlider(tab, "RhaanzHealSliderH", "Height",  14,  60, 24, -84, "height")
    MakeSlider(tab, "RhaanzHealSliderS", "Spacing",  0,  10, 24, -128, "spacing")

    Hdr(tab, "Colors", 270, -6)
    MakeSwatch(tab, "Shield",        272, -30, "absorb")
    MakeSwatch(tab, "Incoming heal", 272, -60, "incoming")

    Hdr(tab, "Frame", 270, -98)
    local cb = NewCheckbox(tab)
    local green = IsGreen()
    if green then cb:SetPoint("TOPLEFT", 270, -120) else cb:SetPoint("TOPLEFT", 266, -116) end
    local cbText = tab:CreateFontString(nil, "OVERLAY", TextFont())
    cbText:SetPoint("LEFT", cb, "RIGHT", green and 6 or 2, 0)
    cbText:SetText("Unlock frame")
    cb:SetChecked(handle:IsShown())
    cb:SetScript("OnClick", function(self)
        if InCombatLockdown() then self:SetChecked(handle:IsShown()) return end
        SetUnlocked(self:GetChecked())
    end)
    handle:HookScript("OnShow", function() cb:SetChecked(true) end)
    handle:HookScript("OnHide", function() cb:SetChecked(false) end)

    -- test mode: sample frames to drag around
    local testBtn = NewButton(tab, 190, 24, "")
    testBtn:SetPoint("TOPLEFT", 270, -150)
    local previewBtn = NewButton(tab, 190, 24, "")
    previewBtn:SetPoint("TOPLEFT", 270, -180)
    TEST.refresh = function()
        testBtn:SetText(TEST.mode and "Stop test frames" or "Show test frames")
        previewBtn:SetText(TEST.raid and "Preview: Raid (20)" or "Preview: Party")
    end
    TEST.refresh()
    testBtn:SetScript("OnClick", function() SetTestMode(not TEST.mode) end)
    previewBtn:SetScript("OnClick", function()
        TEST.raid = not TEST.raid
        TEST.refresh()
        if TEST.mode then LayoutGhosts() end
    end)

    MakeCheck(tab, "Fade out-of-range players", 16, -166, "rangeFade", UpdateRange)
    MakeCheck(tab, "Sort by role (tank, healer, DPS)", 266, -250, "roleSort", function()
        Layout()
    end)
    MakeCheck(tab, "Horizontal bars (buffs above)", 266, -298, "horizontal", function()
        Layout()
    end)
    MakeCheck(tab, "Move focus bar separately", 266, -274, "focusDetached", function()
        TEST.focusModeChanged()
        Layout()
        if TEST.focusHandle then
            TEST.focusHandle:SetShown(handle:IsShown() and db.focusDetached and not TEST.mode and true or false)
        end
        TEST.updateGrips()
    end)
    MakeCheck(tab, "Show move grips", 266, -226, "showGrips", function() TEST.updateGrips() end)

    Hdr(tab, "Layout", 270, -204)
    Hdr(tab, "Pets", 20, -204)
    MakeCheck(tab, "Show pets (own group, owner's class color)", 16, -222, "showPets", RefreshPets)

    Hdr(tab, "Theme", 20, -264)
    local reloadBtn, hint
    MakeCycleButton(tab, 20, -284, 210, "theme", { "GREEN", "CLASSIC" },
        { GREEN = "Green (sleek)", CLASSIC = "Classic" }, "Theme: ", function()
            reloadBtn:Show()
            hint:Show()
        end)
    reloadBtn = NewButton(tab, 100, 24, "Reload UI")
    reloadBtn:SetPoint("TOPLEFT", 238, -284)
    reloadBtn:SetScript("OnClick", function() ReloadUI() end)
    reloadBtn:Hide()
    hint = tab:CreateFontString(nil, "OVERLAY", NoteFont())
    hint:SetPoint("TOPLEFT", 20, -314)
    hint:SetText("Reload the UI to apply the new theme.")
    hint:Hide()

    Note(tab, "Size changes apply out of combat.")
end

local function BuildBindsTab(tab)
    for c = 1, 5 do
        local fs = tab:CreateFontString(nil, "OVERLAY", HeaderFont())
        fs:SetPoint("TOP", tab, "TOPLEFT", GRID_X + (c - 1) * COL_STEP + CELL / 2, -10)
        fs:SetText(BTN_NAMES[c])
    end

    local green = IsGreen()
    opt.cells = {}
    for r, row in ipairs(MOD_ROWS) do
        local rl = tab:CreateFontString(nil, "OVERLAY", TextFont())
        rl:SetPoint("RIGHT", tab, "TOPLEFT", GRID_X - 10, GRID_Y - (r - 1) * ROW_STEP - CELL / 2)
        rl:SetText(row[2])

        for c = 1, 5 do
            local cell = CreateFrame("Button", nil, tab)
            cell:SetSize(CELL, CELL)
            cell:SetPoint("TOPLEFT", GRID_X + (c - 1) * COL_STEP, GRID_Y - (r - 1) * ROW_STEP)
            cell.key = row[1] .. c

            cell.border = cell:CreateTexture(nil, "BACKGROUND")
            cell.border:SetAllPoints()
            if green then
                cell.border:SetColorTexture(unpack(GREEN.border2))
            else
                cell.border:SetColorTexture(0.3, 0.3, 0.3, 1)
            end
            cell.inner = cell:CreateTexture(nil, "BORDER")
            cell.inner:SetPoint("TOPLEFT", 1, -1)
            cell.inner:SetPoint("BOTTOMRIGHT", -1, 1)
            if green then
                cell.inner:SetColorTexture(0.030, 0.055, 0.045, 1)
            else
                cell.inner:SetColorTexture(0.06, 0.06, 0.06, 1)
            end
            cell.icon = cell:CreateTexture(nil, "ARTWORK")
            cell.icon:SetPoint("TOPLEFT", 2, -2)
            cell.icon:SetPoint("BOTTOMRIGHT", -2, 2)
            cell.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
            cell.plus = cell:CreateFontString(nil, "OVERLAY", "GameFontDisableLarge")
            cell.plus:SetPoint("CENTER")
            cell.plus:SetText("+")
            cell:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")

            cell:RegisterForClicks("LeftButtonUp", "RightButtonUp")
            cell:SetScript("OnClick", function(self, button)
                if InCombatLockdown() then
                    print("RelicHealer: can't change bindings in combat")
                    return
                end
                local key = self.key
                if button == "RightButton" then
                    if db.binds[key] then
                        db.binds[key] = nil
                        ApplyBindings()
                        RefreshBinds()
                    end
                else
                    ShowPicker("Bind: " .. PrettyKey(key), function(spell)
                        return BindSpell(key, spell)
                    end)
                end
            end)
            cell:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:AddLine(PrettyKey(self.key), 1, 1, 1)
                local spell = db.binds[self.key]
                if spell then
                    GameTooltip:AddLine(spell, 0.4, 1, 0.4)
                    GameTooltip:AddLine("Left-click: change   Right-click: clear", 0.7, 0.7, 0.7)
                else
                    GameTooltip:AddLine("Left-click to choose a spell", 0.7, 0.7, 0.7)
                end
                GameTooltip:Show()
            end)
            cell:SetScript("OnLeave", function() GameTooltip:Hide() end)

            opt.cells[#opt.cells + 1] = cell
        end
    end

    Note(tab, "Left-click a slot to pick a spell. Right-click to clear it. Changes apply out of combat.")
end

local function BuildRaidTab(tab)
    Hdr(tab, "Raid frames", 20, -6)

    local modeBtn = NewButton(tab, 210, 24, "")
    modeBtn:SetPoint("TOPLEFT", 20, -28)
    local function paint()
        modeBtn:SetText(db.raidMode == "ROLE" and "Arrange by: Role" or "Arrange by: Raid group")
    end
    paint()
    modeBtn:SetScript("OnClick", function()
        db.raidMode = (db.raidMode == "ROLE") and "GROUP" or "ROLE"
        paint()
        Layout()
    end)

    MakeSlider(tab, "RhaanzHealRaidW",    "Width",                    50, 200, 24, -76,  "raidWidth")
    MakeSlider(tab, "RhaanzHealRaidH",    "Height",                   12,  40, 24, -120, "raidHeight")
    MakeSlider(tab, "RhaanzHealRaidS",    "Spacing",                   0,   8, 24, -164, "raidSpacing")
    MakeSlider(tab, "RhaanzHealRaidC",    "Column spacing",            0,  20, 24, -208, "raidColSpacing")
    MakeSlider(tab, "RhaanzHealRaidRows", "Rows per column (Role)",    3,  10, 24, -252, "raidRows")

    MakeCheck(tab, "Show buff icons on raid bars", 16, -284, "raidAuras", function()
        Layout()
        UpdateAll()
    end)

    Note(tab, "Raid layout changes apply out of combat.")
end

local function BuildBuffsTab(tab)
    MakeCheck(tab, "Show buff icons next to bars", 16, -4, "showAuras", UpdateAll)
    MakeCheck(tab, "Automatically show my HoTs",   16, -30, "showHots", UpdateAll)

    Hdr(tab, "Always show these buffs (matched by name)", 20, -68)

    opt.trackRows = {}
    for i = 1, TRACK_ROWS do
        local row = CreateFrame("Frame", nil, tab)
        row:SetSize(400, 26)
        row:SetPoint("TOPLEFT", 20, -92 - (i - 1) * 30)

        row.icon = row:CreateTexture(nil, "ARTWORK")
        row.icon:SetSize(24, 24)
        row.icon:SetPoint("LEFT", 0, 0)
        row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

        row.text = row:CreateFontString(nil, "OVERLAY", TextFont())
        row.text:SetPoint("LEFT", row.icon, "RIGHT", 8, 0)

        local x = NewButton(row, 22, 22, "X")
        x:SetPoint("RIGHT", 0, 0)
        x:SetScript("OnClick", function()
            for idx, n in ipairs(db.tracked) do
                if n == row.name then table.remove(db.tracked, idx) break end
            end
            RefreshTracked()
            UpdateAll()
        end)
        row:Hide()
        opt.trackRows[i] = row
    end

    opt.trackMore = tab:CreateFontString(nil, "OVERLAY", NoteFont())
    opt.trackMore:SetPoint("TOPLEFT", 20, -92 - TRACK_ROWS * 30)

    local add = NewButton(tab, 120, 24, "Add buff...")
    add:SetPoint("TOPLEFT", 20, -92 - TRACK_ROWS * 30 - 18)
    add:SetScript("OnClick", function()
        ShowPicker("Track a buff", AddTracked)
    end)

    Note(tab, "Icons appear to the right of each bar.")
end

local function BuildDisplayTab(tab)
    local function refreshText()
        ApplyTextOptions()
        UpdateAll()
    end

    Hdr(tab, "Health text", 20, -6)

    MakeCheck(tab, "Show health text", 16, -24, "showHealthText", refreshText)

    local fmtBtn = NewButton(tab, 210, 24, "")
    fmtBtn:SetPoint("TOPLEFT", 20, -56)
    local function paintFmt()
        fmtBtn:SetText("Format: " .. (HEALTH_FORMAT_LABELS[db.healthFormat] or db.healthFormat))
    end
    paintFmt()
    fmtBtn:SetScript("OnClick", function()
        local idx = 1
        for i, f in ipairs(HEALTH_FORMATS) do
            if f == db.healthFormat then idx = i break end
        end
        db.healthFormat = HEALTH_FORMATS[idx % #HEALTH_FORMATS + 1]
        paintFmt()
        refreshText()
    end)

    MakeSlider(tab, "RhaanzHealFontSize", "Font size", 8, 16, 24, -104, "healthFontSize", refreshText)

    Hdr(tab, "Highlights", 20, -146)

    MakeCheck(tab, "Highlight current target", 16, -164, "showTarget", UpdateAllIndicators)
    MakeSwatch(tab, "Target border color", 260, -166, "target")
    MakeCheck(tab, "Highlight bar under mouse", 16, -190, "showMouseover")

    Hdr(tab, "Indicators", 20, -230)

    MakeCheck(tab, "Show raid markers", 16, -248, "showMarkers", UpdateAllIndicators)
    MakeCheck(tab, "Show incoming resurrection", 16, -274, "showRez", UpdateAllIndicators)

    Hdr(tab, "Resource bar", 20, -314)

    MakeCheck(tab, "Show resource bar", 16, -332, "showPower", RefreshPower)
    MakeCheck(tab, "Mana only (hide rage, energy, etc.)", 16, -358, "powerManaOnly", RefreshPower)
    MakeSlider(tab, "RhaanzHealPowerHeight", "Bar height", 2, 12, 24, -404, "powerHeight", RefreshPower)

    Note(tab, "Narrow bars may shorten names to make room for the health text.")
end

local AGGRO_STYLES = { "LINE", "GLOW", "BOTH" }
local AGGRO_STYLE_LABELS = {
    LINE = "Red line border",
    GLOW = "Red glow (inward)",
    BOTH = "Line + glow",
}
local AGGRO_THRESHOLDS = { "TANK", "HIGH" }
local AGGRO_THRESHOLD_LABELS = {
    TANK = "Only when they have aggro",
    HIGH = "Aggro or high threat",
}

local function BuildAggroTab(tab)
    Hdr(tab, "Aggro border", 20, -6)

    MakeCheck(tab, "Show aggro border", 16, -24, "showAggro", RefreshAggro)

    MakeCycleButton(tab, 20, -56, 260, "aggroStyle", AGGRO_STYLES, AGGRO_STYLE_LABELS,
        "Style: ", RefreshAggro)
    MakeCycleButton(tab, 20, -88, 260, "aggroThreshold", AGGRO_THRESHOLDS, AGGRO_THRESHOLD_LABELS,
        "Show: ", RefreshAggro)

    MakeSwatch(tab, "Aggro color", 24, -124, "aggro")

    MakeSlider(tab, "RhaanzHealAggroThick", "Line thickness", 1, 4, 24, -166, "aggroThickness", RefreshAggro)
    MakeSlider(tab, "RhaanzHealAggroGlowSize", "Glow size", 3, 14, 24, -210, "aggroGlowSize", RefreshAggro)
    MakeSlider(tab, "RhaanzHealAggroGlow", "Glow strength (%)", 10, 100, 24, -254, "aggroGlowAlpha", RefreshAggro)

    Note(tab, "A targeted player with aggro shows the gold border plus the red glow.")
end

local DEBUFF_MODES = { "DISPELLABLE", "ALL" }
local DEBUFF_MODE_LABELS = {
    DISPELLABLE = "Only debuffs I can dispel",
    ALL = "All dispel-type debuffs",
}

local function BuildDebuffsTab(tab)
    local reloadBtn, hint
    local function needReload()
        reloadBtn:Show()
        hint:Show()
    end

    Hdr(tab, "Dispellable debuffs", 20, -6)

    MakeCheck(tab, "Show dispellable debuffs", 16, -24, "showDebuffs", RefreshDebuffs)
    MakeCheck(tab, "Tint the whole bar by debuff type", 16, -50, "debuffTint", RefreshDebuffs)
    MakeSlider(tab, "RhaanzHealDebuffTint", "Tint strength (%)", 10, 80, 24, -96, "debuffTintAlpha", RefreshDebuffs)

    MakeCheck(tab, "Show debuff icons along the bottom", 16, -138, "debuffIcons", RefreshDebuffs)
    MakeSlider(tab, "RhaanzHealDebuffIconSize", "Icon size (% of bar height)", 20, 50, 24, -184, "debuffIconPct", needReload)
    MakeSlider(tab, "RhaanzHealDebuffMax", "Max icons", 1, 4, 24, -228, "debuffMax", RefreshDebuffs)

    Hdr(tab, "Debuff type colors", 20, -272)
    MakeSwatch(tab, "Magic",   24,  -294, "magic")
    MakeSwatch(tab, "Curse",   170, -294, "curse")
    MakeSwatch(tab, "Disease", 24,  -322, "disease")
    MakeSwatch(tab, "Poison",  170, -322, "poison")

    MakeCycleButton(tab, 20, -360, 280, "debuffMode", DEBUFF_MODES, DEBUFF_MODE_LABELS, "Show: ", needReload)
    reloadBtn = NewButton(tab, 100, 24, "Reload UI")
    reloadBtn:SetPoint("TOPLEFT", 310, -360)
    reloadBtn:SetScript("OnClick", function() ReloadUI() end)
    reloadBtn:Hide()
    hint = tab:CreateFontString(nil, "OVERLAY", NoteFont())
    hint:SetPoint("TOPLEFT", 20, -392)
    hint:SetText("Reload the UI to apply icon size or the Show mode.")
    hint:Hide()

    Note(tab, "Drawn by the game's own widgets, so it works in combat. /rh debufftest previews the colors.")
end

local function BuildOptions()
    opt = NewWindow("RhaanzHealOptions", 480, TAB_HEIGHTS.general, "RelicHealer")
    opt:SetPoint("CENTER")
    opt:SetMovable(true)
    opt:EnableMouse(true)
    opt:RegisterForDrag("LeftButton")
    opt:SetScript("OnDragStart", opt.StartMoving)
    opt:SetScript("OnDragStop", opt.StopMovingOrSizing)
    opt:SetClampedToScreen(true)
    tinsert(UISpecialFrames, "RhaanzHealOptions")
    opt:HookScript("OnHide", function() if picker then picker:Hide() end end)

    local green = IsGreen()
    local tabsY = green and -34 or -30
    local contentY = green and -66 or -62

    opt.tabs, opt.tabButtons = {}, {}
    local defs = {
        { "general", "General",        64 },
        { "binds",   "Click Bindings", 100 },
        { "raid",    "Raid",           44 },
        { "buffs",   "Buffs",          48 },
        { "display", "Display",        58 },
        { "aggro",   "Aggro",          48 },
        { "debuffs", "Debuffs",        62 },
    }
    local prev
    for _, d in ipairs(defs) do
        local btn = NewButton(opt, d[3], 24, d[2])
        if prev then btn:SetPoint("LEFT", prev, "RIGHT", 4, 0)
        else btn:SetPoint("TOPLEFT", 14, tabsY) end
        btn:SetScript("OnClick", function() ShowTab(d[1]) end)
        opt.tabButtons[d[1]] = btn
        prev = btn

        local tab = CreateFrame("Frame", nil, opt)
        tab:SetPoint("TOPLEFT", 8, contentY)
        tab:SetPoint("BOTTOMRIGHT", -8, 8)
        opt.tabs[d[1]] = tab
    end

    BuildGeneralTab(opt.tabs.general)
    BuildBindsTab(opt.tabs.binds)
    BuildRaidTab(opt.tabs.raid)
    BuildBuffsTab(opt.tabs.buffs)
    BuildDisplayTab(opt.tabs.display)
    BuildAggroTab(opt.tabs.aggro)
    BuildDebuffsTab(opt.tabs.debuffs)
    ShowTab("general")
end

function ToggleOptions()
    if not db then return end
    if not opt then
        BuildOptions()
        opt:Show()      -- first open: build it and show it, don't toggle
        return
    end
    opt:SetShown(not opt:IsShown())
end
end -- options window

---------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------
function Chars.copyFrom(arg)
    if InCombatLockdown() then
        print("RelicHealer: can't do that in combat")
        return
    end
    local names = {}
    for k in pairs(db.chars) do
        if k ~= Chars.key then names[#names + 1] = k end
    end
    table.sort(names)
    arg = (arg or ""):lower()
    if arg == "" then
        print("RelicHealer: this character is " .. Chars.key .. ". Saved characters:")
        if #names == 0 then print("  (none yet)") end
        for _, k in ipairs(names) do print("  " .. k) end
        if #names > 0 then print("Use /rh copyfrom Name-Realm to copy their spells to this character.") end
        return
    end
    local found
    for _, k in ipairs(names) do
        if k:lower() == arg or k:lower():match("^" .. arg:gsub("%p", "%%%0") .. "%-") then
            found = k
            break
        end
    end
    if not found then
        print("RelicHealer: no saved character matches '" .. arg .. "'. Type /rh copyfrom to list them.")
        return
    end
    local src = db.chars[found]
    Chars.copyInto(db.binds, src.binds)
    Chars.copyInto(db.tracked, src.tracked)
    Chars.copyInto(db.learned, src.learned)
    ApplyBindings()
    if RefreshBinds then pcall(RefreshBinds) end
    if RefreshTracked then pcall(RefreshTracked) end
    UpdateAll()
    print("RelicHealer: copied spells from " .. found .. ". Spells this class can't cast will simply do nothing; clear or change them in the options.")
end

SLASH_RHAANZHEAL1 = "/rh"
SlashCmdList["RHAANZHEAL"] = function(msg)
    msg = msg or ""
    local cmd = (msg:match("^(%S*)") or ""):lower()

    if cmd == "" or cmd == "config" or cmd == "options" then
        ToggleOptions()
    elseif cmd == "auradiag" then
        AuraDiag()
    elseif cmd == "debuffdiag" then
        DebuffDiag()
    elseif cmd == "debufftest" then
        StartDebuffPreview()
    elseif cmd == "learned" then
        if db then ShowLearned() end
    elseif cmd == "copyfrom" or cmd == "chars" then
        if db then Chars.copyFrom(msg:match("^%S*%s+(.-)%s*$")) end
    elseif cmd == "test" then
        SetTestMode(not TEST.mode)
    elseif cmd == "unlock" or cmd == "lock" or cmd == "reset" then
        if InCombatLockdown() then
            print("RelicHealer: can't do that in combat")
            return
        end
        if cmd == "unlock" then
            SetUnlocked(true)
        elseif cmd == "lock" then
            SetUnlocked(false)
        else
            container:ClearAllPoints()
            container:SetPoint("TOPLEFT", UIParent, "CENTER", -70, 120)
            if db then db.pos = nil; db.petPos = nil; db.focusPos = nil end
            ApplyPetPosition()
            TEST.applyFocus()
        end
    else
        print("RelicHealer commands: /rh (options), /rh debufftest, /rh debuffdiag, /rh learned, /rh copyfrom, /rh auradiag, /rh test, /rh unlock, /rh lock, /rh reset, /rhmap")
    end
end

---------------------------------------------------------------
-- Events
---------------------------------------------------------------
local f = CreateFrame("Frame")
f:RegisterEvent("ADDON_LOADED")
f:RegisterEvent("PLAYER_ENTERING_WORLD")
f:RegisterEvent("GROUP_ROSTER_UPDATE")
f:RegisterEvent("PLAYER_ROLES_ASSIGNED")
f:RegisterEvent("PLAYER_REGEN_ENABLED")
f:RegisterEvent("PLAYER_REGEN_DISABLED")
f:RegisterEvent("PLAYER_FOCUS_CHANGED")
f:RegisterEvent("PLAYER_TARGET_CHANGED")
f:RegisterEvent("RAID_TARGET_UPDATE")
f:RegisterEvent("INCOMING_RESURRECT_CHANGED")
f:RegisterEvent("UNIT_PET")
f:RegisterEvent("UNIT_HEALTH")
f:RegisterEvent("UNIT_MAXHEALTH")
f:RegisterEvent("UNIT_NAME_UPDATE")
f:RegisterEvent("UNIT_HEAL_PREDICTION")
f:RegisterEvent("UNIT_ABSORB_AMOUNT_CHANGED")
f:RegisterEvent("UNIT_AURA")
f:RegisterEvent("UNIT_CONNECTION")
f:RegisterEvent("UNIT_POWER_UPDATE")
f:RegisterEvent("UNIT_MAXPOWER")
f:RegisterEvent("UNIT_DISPLAYPOWER")
f:RegisterEvent("UNIT_THREAT_SITUATION_UPDATE")
f:SetScript("OnEvent", function(self, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 ~= "RelicHealer" then return end
        RhaanzHealDB = RhaanzHealDB or {}
        db = RhaanzHealDB
        Merge(db, DEFAULTS)
        Chars.select()
        if db.pos then
            container:ClearAllPoints()
            container:SetPoint(db.pos[1], UIParent, db.pos[2], db.pos[3], db.pos[4])
        end
        SetGroupMode()
        ApplyPetPosition()
        FindRaidSelf()
        if db.showPets then EnsurePetBars() end
        ApplyTextOptions()
        Layout()
        ApplyColors()
        ApplyBindings()
        TEST.updateGrips()
        return
    end
    if not db then return end

    if event == "PLAYER_REGEN_DISABLED" then
        TEST.updateGrips()
        if TEST.mode then
            SetTestMode(false)
            print("RelicHealer: test mode ended (entering combat).")
        end
        return
    end

    if event == "PLAYER_REGEN_ENABLED" then
        auraBlindCombat = false     -- real aura data is readable again
        pending = nil
        if pendingGroupMode then SetGroupMode() end
        if db.showPets and not petBarsBuilt then EnsurePetBars() end
        if pendingApply then ApplyBindings() end
        if pendingLayout then Layout() end
        TEST.updateGrips()
        UpdateAll()
        EnsureDebuffRows()          -- build any debuff widgets that were waiting for combat to end
        return
    end

    if event == "GROUP_ROSTER_UPDATE" or event == "PLAYER_ROLES_ASSIGNED"
       or event == "PLAYER_ENTERING_WORLD" then
        SetGroupMode()
        FindRaidSelf()
        Layout()
        UpdateAll()
        EnsureDebuffRows()
        return
    end

    if event == "PLAYER_TARGET_CHANGED" or event == "RAID_TARGET_UPDATE" then
        UpdateAllIndicators()
        return
    end

    if event == "INCOMING_RESURRECT_CHANGED" then
        local b = byUnit[arg1]
        if b then Stage("indicators", UpdateIndicators, b) end
        return
    end

    if event == "UNIT_PET" then
        if db.showPets and petBarsBuilt then
            Layout()
            for _, b in ipairs(petPartyBars) do UpdateBar(b) end
            for _, b in ipairs(petRaidBars) do
                if b:IsShown() then UpdateBar(b) end
            end
        end
        return
    end

    if event == "UNIT_THREAT_SITUATION_UPDATE" then
        if arg1 then
            local b = byUnit[arg1]
            if b then Stage("aggro", UpdateAggro, b) end
        else
            for _, b in ipairs(bars) do
                if b:IsShown() then Stage("aggro", UpdateAggro, b) end
            end
        end
        return
    end

    -- resource changes only touch the resource bar (these events fire a lot)
    if event == "UNIT_POWER_UPDATE" or event == "UNIT_MAXPOWER" or event == "UNIT_DISPLAYPOWER" then
        local b = byUnit[arg1]
        if b then Stage("resource bar", UpdatePower, b) end
        if arg1 == "player" and raidSelf then Stage("resource bar", UpdatePower, raidSelf) end
        return
    end

    if event:sub(1, 5) == "UNIT_" then
        local b = byUnit[arg1]
        if b then UpdateBar(b) end
        if arg1 == "player" and raidSelf then UpdateBar(raidSelf) end
        return
    end
    UpdateAll()
end)

---------------------------------------------------------------
-- Minimap button
---------------------------------------------------------------
do
local MM_ICON = "Interface\\AddOns\\RelicHealer\\RH"   -- RH.tga (no extension here)
local atan2 = math.atan2 or math.atan

local mm = CreateFrame("Button", "RhaanzHealMinimapButton", Minimap)
mm:SetSize(31, 31)
mm:SetFrameStrata("MEDIUM")
mm:SetFrameLevel(8)
mm:RegisterForClicks("LeftButtonUp", "RightButtonUp")
mm:RegisterForDrag("LeftButton")
mm:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

local mmBG = mm:CreateTexture(nil, "BACKGROUND")
mmBG:SetSize(20, 20)
mmBG:SetPoint("TOPLEFT", 7, -5)
mmBG:SetTexture("Interface\\Minimap\\UI-Minimap-Background")

local mmIcon = mm:CreateTexture(nil, "ARTWORK")
mmIcon:SetSize(19, 19)
mmIcon:SetPoint("TOPLEFT", 6, -5)
mmIcon:SetTexture(MM_ICON)
pcall(mmIcon.SetMask, mmIcon, "Interface\\CharacterFrame\\TempPortraitAlphaMask")  -- crops a square image to a circle

local mmBorder = mm:CreateTexture(nil, "OVERLAY")
mmBorder:SetSize(53, 53)
mmBorder:SetPoint("TOPLEFT")
mmBorder:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

local function MMPlace()
    local angle = (db and db.minimap and db.minimap.angle) or 225
    local rad = math.rad(angle)
    local r = Minimap:GetWidth() / 2 + 5
    mm:ClearAllPoints()
    mm:SetPoint("CENTER", Minimap, "CENTER", math.cos(rad) * r, math.sin(rad) * r)
end

mm:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", function()
        local cx, cy = Minimap:GetCenter()
        local scale = Minimap:GetEffectiveScale()
        local mx, my = GetCursorPosition()
        mx, my = mx / scale, my / scale
        if db and db.minimap then
            db.minimap.angle = math.deg(atan2(my - cy, mx - cx))
        end
        MMPlace()
    end)
end)
mm:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)

mm:SetScript("OnClick", function(self, button)
    if button == "RightButton" then
        if InCombatLockdown() then
            print("RelicHealer: can't lock/unlock in combat")
        else
            SetUnlocked(not handle:IsShown())
        end
    else
        ToggleOptions()
    end
end)

mm:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("RelicHealer", 1, 1, 1)
    GameTooltip:AddLine("Left-click: options", 0.7, 0.7, 0.7)
    GameTooltip:AddLine("Right-click: lock / unlock frame", 0.7, 0.7, 0.7)
    GameTooltip:AddLine("Drag: move this button", 0.7, 0.7, 0.7)
    GameTooltip:Show()
end)
mm:SetScript("OnLeave", function() GameTooltip:Hide() end)

mm:Hide()   -- shown at login, once saved settings are loaded

local mmInit = CreateFrame("Frame")
mmInit:RegisterEvent("PLAYER_LOGIN")
mmInit:SetScript("OnEvent", function()
    if not db then return end
    db.minimap = db.minimap or {}
    db.minimap.angle = db.minimap.angle or 225
    MMPlace()
    mm:SetShown(not db.minimap.hide)
end)

-- /rhmap shows or hides the minimap button
SLASH_RHAANZHEALMAP1 = "/rhmap"
SlashCmdList["RHAANZHEALMAP"] = function()
    if not db then return end
    db.minimap = db.minimap or { angle = 225 }
    db.minimap.hide = not db.minimap.hide
    mm:SetShown(not db.minimap.hide)
    print("RelicHealer: minimap button " .. (db.minimap.hide and "hidden" or "shown") .. ".")
end
end -- minimap button
