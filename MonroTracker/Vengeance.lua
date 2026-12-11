local ADDON_NAME, ns = ...

-- Vengeance Demon Hunter: a Fury bar, a Soul Fragments bar (one pip per fragment) and a Voidfall stack icon.
--
-- All three numbers are hidden from addon code in combat, so nothing here reads or compares them in Lua:
--  * Fury is a unit power. Status bars accept the hidden value and fill themselves; the split line glow is a set of status
--    bars whose range is just below the line up to it, as on the runic power bar.
--  * Soul Fragments (as pips, or as an icon with the count like a buff) are the cast count of Soul Cleave (C_Spell.GetSpellCastCount(228477), as EllesmereUI reads them), also
--    hidden in combat. Each pip is a status bar over the range (i - 1, i), so it fills once you have i fragments. The count
--    changes without a power event, so the bar polls it ten times a second while shown. (EllesmereUI notes that on 12.2 the
--    status bars refuse this count; there the number text still shows it.)
--  * Voidfall (Annihilator hero talent) is a buff. As with Bone Shield, an engine aura container draws its icon and stack
--    count from the real buff in or out of combat; its stack text goes through a number formatter that turns it gold at
--    vfReadyAt stacks, so the engine makes that comparison too. The three spell IDs below are the ones MiniAuras lists
--    under "Voidfall"; which one is the stacking buff is not known yet (/mtr vengeancedebug lists the ones on you).

local FURY = Enum.PowerType.Fury or 17
local SOUL_CLEAVE = 228477
local VENGEANCE_SPEC = 581
local VOIDFALL_IDS = { 1256301, 1256302, 1256322 }
local DEFAULT_FURY_MAX = 100
local MAX_PIPS = 6
local POLL = 0.1 -- seconds between soul fragment reads
local PREVIEW_FURY, PREVIEW_SOULS, PREVIEW_VOIDFALL = 70, 4, 2
local FALLBACK_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"
local REBUILD_DELAY = 0.5

local furyFrame, furyBar, furyText, furySplit, furyGlow, furyGlowAnim
local furyGlowBars = {}
local lastFuryMax = DEFAULT_FURY_MAX

local soulFrame, soulBars, soulText, soulGlow, soulGlowAnim
local gate, lit, soulIcon, soulCount, soulEmpty
local soulGlowBars = {}
local pips = {}
local shownPips = 0

local vfFrame, vfUnlockBg, vfEmpty, vfPreview, vfPreviewIcon, vfPreviewCount
local vfActive, vfPending, vfError
local vfBuilt = {}

local function IsDemonHunter()
	return select(2, UnitClass("player")) == "DEMONHUNTER"
end

local function IsVengeance()
	if not IsDemonHunter() then
		return false
	end
	local getSpec = C_SpecializationInfo and C_SpecializationInfo.GetSpecialization or GetSpecialization
	local getInfo = C_SpecializationInfo and C_SpecializationInfo.GetSpecializationInfo or GetSpecializationInfo
	local index = getSpec and getSpec()
	if not index or not getInfo then
		return false
	end
	return getInfo(index) == VENGEANCE_SPEC
end

ns.IsVengeance = IsVengeance

-- Shared look ----------------------------------------------------------------------------------------------------------

-- A pulsing border just outside `owner`, made of status bars that only fill once a value reaches a threshold (see the
-- callers). `list` receives the bars so their range and value can be set.
local function MakeGateGlow(owner, list, r, g, b)
	local glow = CreateFrame("Frame", nil, owner)
	glow:SetAllPoints()
	glow:SetFrameLevel(owner:GetFrameLevel() + 10)
	glow:Hide()
	local function GateBar()
		local s = CreateFrame("StatusBar", nil, glow)
		s:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
		s:GetStatusBarTexture():SetBlendMode("ADD")
		s:SetMinMaxValues(0, 1)
		s:SetValue(0)
		list[#list + 1] = s
		return s
	end
	local function Ring(o, t, a)
		local function Edge(p1, x1, y1, p2, x2, y2, w, h)
			local s = GateBar()
			s:SetStatusBarColor(r, g, b, a)
			s:SetPoint(p1, owner, p1, x1, y1)
			s:SetPoint(p2, owner, p2, x2, y2)
			if w then
				s:SetWidth(w)
			end
			if h then
				s:SetHeight(h)
			end
		end
		Edge("TOPLEFT", -o, o, "TOPRIGHT", o, o, nil, t)
		Edge("BOTTOMLEFT", -o, -o, "BOTTOMRIGHT", o, -o, nil, t)
		Edge("TOPLEFT", -o, o, "BOTTOMLEFT", -o, -o, t, nil)
		Edge("TOPRIGHT", o, o, "BOTTOMRIGHT", o, -o, t, nil)
	end
	Ring(8, 3, 0.45) -- soft outer halo
	Ring(4, 4, 1) -- bright border
	local anim = glow:CreateAnimationGroup()
	anim:SetLooping("BOUNCE")
	local fade = anim:CreateAnimation("Alpha")
	fade:SetFromAlpha(1)
	fade:SetToAlpha(0.35)
	fade:SetDuration(0.4)
	fade:SetSmoothing("IN_OUT")
	return glow, anim
end

local function SetGate(glow, anim, list, on, at, value)
	if not on then
		glow:Hide()
		return
	end
	glow:Show()
	if not anim:IsPlaying() then
		anim:Play()
	end
	for _, s in ipairs(list) do
		s:SetMinMaxValues(at - 0.5, at)
		s:SetValue(value)
	end
end

local function UnlockBg(f)
	local t = f:CreateTexture(nil, "BORDER")
	t:SetAllPoints()
	t:SetColorTexture(0.1, 0.8, 0.3, 0.35)
	return t
end

local function ShowFor(enabled, combatOnly)
	if not enabled then
		return false
	end
	if ns.IsPreview() then
		return true
	end
	if not IsVengeance() then
		return false
	end
	return not combatOnly or ns.InCombat()
end

-- Fury bar -------------------------------------------------------------------------------------------------------------

-- The maximum as a plain number for placing the split line: the client may hide it in combat, then the last one seen.
local function FuryMaxNumber(max)
	local ok, n = pcall(function()
		return max + 0
	end)
	if ok and type(n) == "number" and not (issecretvalue and issecretvalue(n)) and n > 0 then
		lastFuryMax = n
	end
	return lastFuryMax
end

local function UpdateFury()
	if not furyFrame or not furyFrame:IsShown() then
		return
	end
	local db = ns.db
	local max = UnitPowerMax("player", FURY)
	local cur = UnitPower("player", FURY)
	if ns.IsPreview() and not IsVengeance() then
		max, cur = DEFAULT_FURY_MAX, PREVIEW_FURY
	end
	local maxNumber = FuryMaxNumber(max)
	local split = db.furySplit
	furySplit:SetShown(split > 0)
	if split > 0 then
		local x = (db.furyWidth - 2) * math.min(split / maxNumber, 1)
		furySplit:ClearAllPoints()
		furySplit:SetPoint("TOP", furyBar, "TOPLEFT", x, 0)
		furySplit:SetPoint("BOTTOM", furyBar, "BOTTOMLEFT", x, 0)
	end
	SetGate(furyGlow, furyGlowAnim, furyGlowBars, db.furyGlow and split > 0, split, ns.IsPreview() and split or cur)
	-- StatusBar setters accept hidden values, so no arithmetic on them here.
	furyBar:SetMinMaxValues(0, max)
	furyBar:SetValue(cur)
	if db.furyShowText then
		if not pcall(function()
			furyText:SetFormattedText("%d", cur)
		end) then
			furyText:SetText("")
		end
	end
end

function ns.ApplyFury()
	if not furyFrame then
		return
	end
	local db = ns.db
	furyFrame:SetSize(db.furyWidth, db.furyHeight)
	ns.PlaceFrame(furyFrame, "furyX", "furyY")
	furyBar:SetStatusBarColor(db.furyColor.r, db.furyColor.g, db.furyColor.b, 1)
	furyText:SetFont(ns.DEFAULT_FONT, math.max(8, math.floor(db.furyHeight * 0.7)), "OUTLINE")
	furyText:SetShown(db.furyShowText)
	furyFrame:EnableMouse(ns.unlocked)
	furyFrame.unlockBg:SetShown(ns.unlocked)
	furyFrame:SetShown(ShowFor(db.furyEnabled, db.furyCombatOnly))
	UpdateFury()
end

local function InitFury()
	furyFrame = CreateFrame("Frame", "MonroTrackerFury", UIParent)
	furyFrame:SetFrameStrata("MEDIUM")
	ns.MakeDraggable(furyFrame, "furyX", "furyY")
	local back = furyFrame:CreateTexture(nil, "BACKGROUND")
	back:SetAllPoints()
	back:SetColorTexture(0, 0, 0, 0.6)
	furyFrame.unlockBg = UnlockBg(furyFrame)

	furyBar = CreateFrame("StatusBar", nil, furyFrame)
	furyBar:SetPoint("TOPLEFT", 1, -1)
	furyBar:SetPoint("BOTTOMRIGHT", -1, 1)
	furyBar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
	furyBar:SetMinMaxValues(0, DEFAULT_FURY_MAX)
	furyBar:SetValue(0)

	local splitFrame = CreateFrame("Frame", nil, furyFrame)
	splitFrame:SetAllPoints()
	splitFrame:SetFrameLevel(furyBar:GetFrameLevel() + 1)
	furySplit = splitFrame:CreateTexture(nil, "OVERLAY")
	furySplit:SetColorTexture(1, 1, 1, 0.9)
	furySplit:SetWidth(2)

	furyText = splitFrame:CreateFontString(nil, "OVERLAY")
	furyText:SetPoint("CENTER")
	furyText:SetFont(ns.DEFAULT_FONT, 14, "OUTLINE")

	furyGlow, furyGlowAnim = MakeGateGlow(furyFrame, furyGlowBars, 0.85, 0.45, 1)

	local events = CreateFrame("Frame")
	events:RegisterUnitEvent("UNIT_POWER_UPDATE", "player")
	events:RegisterUnitEvent("UNIT_POWER_FREQUENT", "player")
	events:RegisterUnitEvent("UNIT_MAXPOWER", "player")
	events:SetScript("OnEvent", UpdateFury)
end

-- Soul Fragments -------------------------------------------------------------------------------------------------------
--
-- Two styles (db.sfStyle): "bar", one pip per fragment, or "icon", the Soul Fragments icon with the count in its corner
-- like a buff. Both are drawn inside `lit`, a frame that clips its children. With "hide when you have none" (sfHideEmpty)
-- `lit` reaches only as far as the fill of `gate`, an invisible status bar over the range 0..1 fed the hidden count: the
-- fill is empty at 0 fragments and full from 1, so everything inside `lit` is cut away exactly while you have none. The
-- engine sizes the fill, so this needs no comparison in Lua either.

local SOUL_ICON_IDS = { 203981, 204255, SOUL_CLEAVE } -- Soul Fragments buff, Soul Fragment, then Soul Cleave as a fallback

local function ReadSouls()
	if not (C_Spell and C_Spell.GetSpellCastCount) then
		return 0
	end
	local ok, n = pcall(C_Spell.GetSpellCastCount, SOUL_CLEAVE)
	return ok and n or 0
end

local function SoulTexture()
	for _, id in ipairs(SOUL_ICON_IDS) do
		local tex = C_Spell.GetSpellTexture(id)
		if tex then
			return tex
		end
	end
	return FALLBACK_ICON
end

local function IsIconStyle()
	return ns.db.sfStyle == "icon"
end

local function LayoutPips(n)
	local db = ns.db
	local gap = db.sfGap
	local width = (db.sfWidth - gap * (n - 1)) / n
	for i, pip in ipairs(pips) do
		if i <= n then
			pip:ClearAllPoints()
			pip:SetPoint("TOPLEFT", soulBars, "TOPLEFT", (i - 1) * (width + gap), 0)
			pip:SetSize(width, db.sfHeight)
			pip:Show()
		else
			pip:Hide()
		end
	end
	shownPips = n
end

local function UpdateSouls()
	if not soulFrame or not soulFrame:IsShown() then
		return
	end
	local db = ns.db
	local cur = ReadSouls()
	if ns.IsPreview() then
		cur = IsVengeance() and cur or PREVIEW_SOULS
		gate:SetValue(1) -- always visible while positioning or styling
	else
		gate:SetValue(cur)
	end
	SetGate(soulGlow, soulGlowAnim, soulGlowBars, db.sfGlow, db.sfGlowAt, ns.IsPreview() and db.sfGlowAt or cur)
	if IsIconStyle() then
		if not pcall(function()
			soulCount:SetFormattedText("%d", cur)
		end) then
			soulCount:SetText("")
		end
		return
	end
	for i = 1, shownPips do
		pips[i].fill:SetValue(cur)
		pips[i].full:SetValue(cur)
	end
	if db.sfShowNumber then
		if not pcall(function()
			soulText:SetFormattedText("%d", cur)
		end) then
			soulText:SetText("")
		end
	end
end

function ns.ApplySouls()
	if not soulFrame then
		return
	end
	local db = ns.db
	local icon = IsIconStyle()
	ns.PlaceFrame(soulFrame, "sfX", "sfY")

	-- The clipped area covers the frame and, for the bar's number, the space right of it.
	local extraX, extraY = 0, 0
	if icon then
		soulFrame:SetSize(db.sfIconSize, db.sfIconSize)
	else
		soulFrame:SetSize(db.sfWidth, db.sfHeight)
		if db.sfShowNumber then
			extraX = db.sfFontSize * 2 + 12
			extraY = math.max(0, math.ceil((db.sfFontSize - db.sfHeight) / 2) + 4)
		end
	end
	gate:ClearAllPoints()
	gate:SetPoint("TOPLEFT", soulFrame, "TOPLEFT", 0, extraY)
	gate:SetPoint("BOTTOMRIGHT", soulFrame, "BOTTOMRIGHT", extraX, -extraY)
	lit:ClearAllPoints()
	lit:SetPoint("TOPLEFT", gate, "TOPLEFT")
	if db.sfHideEmpty then
		lit:SetPoint("BOTTOMRIGHT", gate:GetStatusBarTexture(), "BOTTOMRIGHT")
	else
		lit:SetPoint("BOTTOMRIGHT", gate, "BOTTOMRIGHT")
	end

	-- Bar style
	soulBars:SetShown(not icon)
	soulText:SetShown(not icon and db.sfShowNumber)
	soulText:SetFont(ns.DEFAULT_FONT, db.sfFontSize, "OUTLINE")
	local n = math.max(1, math.min(db.sfPips, MAX_PIPS))
	for _, pip in ipairs(pips) do
		pip.fill:SetStatusBarColor(db.sfColor.r, db.sfColor.g, db.sfColor.b, 1)
		pip.full:SetStatusBarColor(db.sfFullColor.r, db.sfFullColor.g, db.sfFullColor.b, 1)
		pip.full:SetShown(db.sfFullHighlight)
		pip.full:SetMinMaxValues(n - 1, n)
	end

	-- Icon style
	local tex = SoulTexture()
	soulIcon:SetTexture(tex)
	soulIcon:SetShown(icon)
	soulCount:SetShown(icon)
	soulCount:SetFont(ns.DEFAULT_FONT, db.sfIconFontSize, "OUTLINE")
	soulEmpty:SetTexture(tex)
	soulEmpty:SetShown(icon and db.sfIconShowEmpty and not db.sfHideEmpty)

	soulFrame:EnableMouse(ns.unlocked)
	soulFrame.unlockBg:SetShown(ns.unlocked)
	soulFrame:SetShown(ShowFor(db.sfEnabled, db.sfCombatOnly))
	LayoutPips(n)
	UpdateSouls()
end

local function InitSouls()
	soulFrame = CreateFrame("Frame", "MonroTrackerSoulFragments", UIParent)
	soulFrame:SetFrameStrata("MEDIUM")
	ns.MakeDraggable(soulFrame, "sfX", "sfY")
	soulFrame.unlockBg = UnlockBg(soulFrame)

	-- Dim icon while you have no fragments (icon style): outside `lit`, so it is never cut away.
	soulEmpty = soulFrame:CreateTexture(nil, "ARTWORK")
	soulEmpty:SetAllPoints()
	soulEmpty:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	soulEmpty:SetDesaturated(true)
	soulEmpty:SetAlpha(0.35)

	gate = CreateFrame("StatusBar", nil, soulFrame)
	gate:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
	gate:SetStatusBarColor(0, 0, 0, 0)
	gate:SetMinMaxValues(0, 1)
	gate:SetValue(0)

	lit = CreateFrame("Frame", nil, soulFrame)
	lit:SetClipsChildren(true)
	lit:SetFrameLevel(soulFrame:GetFrameLevel() + 2)

	-- Bar style: the pips are laid out against `soulBars`, which keeps the frame's size however much `lit` is cut.
	soulBars = CreateFrame("Frame", nil, lit)
	soulBars:SetAllPoints(soulFrame)
	for i = 1, MAX_PIPS do
		local pip = CreateFrame("Frame", nil, soulBars)
		pip:Hide()
		local back = pip:CreateTexture(nil, "BACKGROUND")
		back:SetAllPoints()
		back:SetColorTexture(0, 0, 0, 0.6)
		pip.fill = CreateFrame("StatusBar", nil, pip)
		pip.fill:SetPoint("TOPLEFT", 1, -1)
		pip.fill:SetPoint("BOTTOMRIGHT", -1, 1)
		pip.fill:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
		pip.fill:SetMinMaxValues(i - 1, i)
		pip.fill:SetValue(0)
		-- Lights up over the fill only while the last pip is full: no comparison against the hidden count needed.
		pip.full = CreateFrame("StatusBar", nil, pip)
		pip.full:SetPoint("TOPLEFT", 1, -1)
		pip.full:SetPoint("BOTTOMRIGHT", -1, 1)
		pip.full:SetFrameLevel(pip.fill:GetFrameLevel() + 1)
		pip.full:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
		pip.full:SetMinMaxValues(MAX_PIPS - 1, MAX_PIPS)
		pip.full:SetValue(0)
		pips[i] = pip
	end

	-- Text and icon sit on a frame above the pips; the bar's number to the right of the pips, the icon's count in its
	-- lower right corner as on the game's buff icons.
	local top = CreateFrame("Frame", nil, lit)
	top:SetAllPoints(soulFrame)
	top:SetFrameLevel(lit:GetFrameLevel() + 12)
	soulText = top:CreateFontString(nil, "OVERLAY")
	soulText:SetPoint("LEFT", soulFrame, "RIGHT", 8, 0)
	soulText:SetFont(ns.DEFAULT_FONT, 20, "OUTLINE")
	soulIcon = top:CreateTexture(nil, "ARTWORK")
	soulIcon:SetAllPoints(soulFrame)
	soulIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	soulCount = top:CreateFontString(nil, "OVERLAY")
	soulCount:SetPoint("BOTTOMRIGHT", soulFrame, "BOTTOMRIGHT", -2, 2)
	soulCount:SetJustifyH("RIGHT")
	soulCount:SetFont(ns.DEFAULT_FONT, 20, "OUTLINE")

	soulGlow, soulGlowAnim = MakeGateGlow(soulFrame, soulGlowBars, 0.7, 0.4, 1)

	local elapsed = 0
	soulFrame:SetScript("OnUpdate", function(_, dt)
		elapsed = elapsed + dt
		if elapsed >= POLL then
			elapsed = 0
			UpdateSouls()
		end
	end)
end

-- Voidfall icon (engine aura container) --------------------------------------------------------------------------------

local function VoidfallTexture()
	for _, id in ipairs(VOIDFALL_IDS) do
		local tex = C_Spell.GetSpellTexture(id)
		if tex then
			return tex
		end
	end
	return FALLBACK_ICON
end

local function VoidfallSignature()
	local db = ns.db
	return table.concat({ db.vfFontSize, db.vfReadyAt, db.vfReadyColor and 1 or 0 }, "|")
end

-- "%d" in white, and from `readyAt` stacks on in gold, compared by the engine. Falls back to plain "%d", then to nothing.
local function StackFormatter(readyAt, colored)
	if not (C_StringUtil and C_StringUtil.CreateNumericRuleFormatter and Enum.NumericRuleFormatRounding) then
		return nil
	end
	local Down = Enum.NumericRuleFormatRounding.Down
	local f = C_StringUtil.CreateNumericRuleFormatter()
	if colored and readyAt > 0 then
		local ok = pcall(f.SetBreakpoints, f, {
			{ threshold = 0, format = "%d", step = 1, rounding = Down },
			{ threshold = readyAt, format = "|cffffc31a%d|r", step = 1, rounding = Down },
		})
		if ok then
			return f
		end
	end
	local ok = pcall(f.SetBreakpoints, f, { { threshold = 0, format = "%d", step = 1, rounding = Down } })
	return ok and f or nil
end

-- Runs once per button, in the only window where the engine lets addon code touch it.
local function InitVoidfallButton(entry, button, style)
	entry.button = button
	button:SetAllPoints(vfFrame)
	pcall(button.SetMouseClickEnabled, button, false)
	pcall(button.SetMouseMotionEnabled, button, false)

	local icon = button:CreateTexture(nil, "ARTWORK")
	icon:SetAllPoints(button)
	icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

	local carrier = CreateFrame("Frame", nil, button)
	carrier:SetAllPoints(button)
	carrier:SetFrameLevel(button:GetFrameLevel() + 5)
	carrier:EnableMouse(false)
	local count = carrier:CreateFontString(nil, "OVERLAY")
	count:SetFont(ns.DEFAULT_FONT, style.fontSize, "THICKOUTLINE")
	count:SetPoint("CENTER", button, "CENTER", 0, 0)

	button:SetIcon(icon)
	local formatter = StackFormatter(style.readyAt, style.readyColor)
	local ok, err = pcall(button.SetApplicationCount, button, count, formatter and { formatter = formatter } or {})
	if not ok then
		entry.note = "stack text refused: " .. tostring(err)
	end
end

local function BuildVoidfall(signature)
	if not C_AddOns.IsAddOnLoaded("Blizzard_AuraContainer") then
		C_AddOns.LoadAddOn("Blizzard_AuraContainer")
	end
	local db = ns.db
	local style = { fontSize = db.vfFontSize, readyAt = db.vfReadyAt, readyColor = db.vfReadyColor }
	local ids = {}
	for _, id in ipairs(VOIDFALL_IDS) do
		ids[id] = true
	end
	local entry = { signature = signature }
	local ok, err = pcall(function()
		local container = CreateFrame("AuraContainer", nil, vfFrame, "CustomAuraContainerTemplate")
		container:SetPoint("CENTER", vfFrame, "CENTER", 0, 0)
		container:SetSize(1, 1)
		container:AddAuraSlot("voidfall", "HELPFUL", {
			candidateFilters = { includeSpellIDs = ids },
			initializeFrame = function(button)
				local okInit, errInit = pcall(InitVoidfallButton, entry, button, style)
				if not okInit then
					entry.note = tostring(errInit)
				end
			end,
		})
		container:SetUnit("player")
		container:UpdateAllAuras()
		container:SetFrameLevel(vfFrame:GetFrameLevel() + 3)
		entry.container = container
	end)
	if not ok then
		vfError = tostring(err)
		return nil
	end
	vfError = nil
	return entry
end

local function ActivateVoidfall(signature)
	local entry = vfBuilt[signature]
	if not entry then
		entry = BuildVoidfall(signature)
		if not entry then
			return
		end
		vfBuilt[signature] = entry
	end
	if vfActive and vfActive ~= entry then
		vfActive.container:Hide()
	end
	vfActive = entry
	entry.container:SetShown(not ns.IsPreview())
end

function ns.ApplyVoidfall()
	if not vfFrame then
		return
	end
	local db = ns.db
	vfFrame:SetSize(db.vfSize, db.vfSize)
	ns.PlaceFrame(vfFrame, "vfX", "vfY")
	vfFrame:EnableMouse(ns.unlocked)
	vfUnlockBg:SetShown(ns.unlocked)
	local show = ShowFor(db.vfEnabled, db.vfCombatOnly)
	vfFrame:SetShown(show)
	if not show then
		return
	end
	local previewing = ns.IsPreview()
	local tex = VoidfallTexture()
	vfEmpty:SetTexture(tex)
	vfEmpty:SetShown(db.vfShowEmpty and not previewing)
	vfPreviewIcon:SetTexture(tex)
	vfPreviewCount:SetFont(ns.DEFAULT_FONT, db.vfFontSize, "THICKOUTLINE")
	vfPreview:SetShown(previewing)

	local signature = VoidfallSignature()
	if not vfActive then
		ActivateVoidfall(signature)
	elseif vfActive.signature ~= signature and vfPending ~= signature then
		vfPending = signature
		C_Timer.After(REBUILD_DELAY, function()
			vfPending = nil
			if vfFrame:IsShown() and VoidfallSignature() == signature then
				ActivateVoidfall(signature)
			end
		end)
	end
	if vfActive then
		vfActive.container:SetShown(not previewing)
	end
end

local function InitVoidfall()
	vfFrame = CreateFrame("Frame", "MonroTrackerVoidfall", UIParent)
	vfFrame:SetFrameStrata("MEDIUM")
	ns.MakeDraggable(vfFrame, "vfX", "vfY")
	vfUnlockBg = UnlockBg(vfFrame)

	-- Dim icon under the engine's button: seen while you have no Voidfall, covered by the real icon once you do.
	vfEmpty = vfFrame:CreateTexture(nil, "ARTWORK")
	vfEmpty:SetAllPoints()
	vfEmpty:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	vfEmpty:SetDesaturated(true)
	vfEmpty:SetAlpha(0.35)

	vfPreview = CreateFrame("Frame", nil, vfFrame)
	vfPreview:SetAllPoints()
	vfPreview:SetFrameLevel(vfFrame:GetFrameLevel() + 6)
	vfPreview:Hide()
	vfPreviewIcon = vfPreview:CreateTexture(nil, "ARTWORK")
	vfPreviewIcon:SetAllPoints()
	vfPreviewIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	vfPreviewCount = vfPreview:CreateFontString(nil, "OVERLAY")
	vfPreviewCount:SetFont(ns.DEFAULT_FONT, 24, "THICKOUTLINE")
	vfPreviewCount:SetPoint("CENTER")
	vfPreviewCount:SetText(tostring(PREVIEW_VOIDFALL))
end

-- Soul Fragment glows on the action bars (Spirit Bomb, Soul Cleave) -----------------------------------------------------
--
-- Each rule glows the bar buttons of one spell once you hold at least its number of Soul Fragments, and can add a second,
-- distinct glow while Voidfall is at its "ready" stacks (by default only on Spirit Bomb, and only together with the
-- fragments). Both numbers are hidden in combat, so the engine decides what is seen:
--  * Fragments: the glow lies inside `soulClip`, a frame that clips its children and reaches only as far as the fill of
--    `gate`, an invisible status bar over (at - 1, at) fed the hidden count: empty below `at`, full from it.
--  * Voidfall: an engine aura container per button holds one Voidfall slot whose stack text goes through a formatter that
--    prints nothing below the ready stacks and a long run of letters from them on. That text (invisible) is laid along the
--    bottom of the glow area, and `vfClip` reaches from the area's top left to the text's bottom right, so it is empty
--    while the text is empty. When Voidfall drops, the engine hides its button but the text keeps its last width, so
--    `vfClip` also takes its alpha from the button's (hidden) shown state through SetAlphaFromBoolean.
-- Nesting `vfClip` inside `soulClip` makes the Voidfall glow need the fragments as well.

local SPIRIT_BOMB = 247454
local GLOW_RULES = {
	{ key = "bomb", name = "Spirit Bomb", spellID = SPIRIT_BOMB, on = "glowBombEnabled", at = "glowBombAt",
		style = "glowBombStyle", color = "glowBombColor", void = "glowBombVoid" },
	{ key = "cleave", name = "Soul Cleave", spellID = SOUL_CLEAVE, on = "glowCleaveEnabled", at = "glowCleaveAt",
		style = "glowCleaveStyle", color = "glowCleaveColor", void = "glowCleaveVoid" },
}
ns.SOUL_GLOW_RULES = GLOW_RULES
ns.SOUL_GLOW_STYLES = {
	{ key = "proc", name = "Blizzard proc" },
	{ key = "pulse", name = "Pulsing border" },
}
local PROC_ATLAS = "UI-HUD-ActionBar-Proc-Loop-Flipbook"
local VOID_WIDE = string.rep("W", 40) -- with the 64 px font, far wider than any glow area
local glowEntries = {} -- bar button -> entry, see GlowEntry
local glowRefresh = 0

local function HasProcAtlas()
	return C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(PROC_ATLAS) ~= nil
end

-- A glow drawn around `button`: the game's proc flipbook, or a pulsing border; tinted by StyleVisual.
local function GlowVisual(parent, button)
	local f = CreateFrame("Frame", nil, parent)
	f:SetPoint("CENTER", button, "CENTER")
	f.hasAtlas = HasProcAtlas()
	f.proc = f:CreateTexture(nil, "OVERLAY")
	f.proc:SetAllPoints()
	f.procAnim = f.proc:CreateAnimationGroup()
	if f.hasAtlas then
		f.proc:SetAtlas(PROC_ATLAS)
		f.procAnim:SetLooping("REPEAT")
		local flip = f.procAnim:CreateAnimation("FlipBook")
		flip:SetFlipBookRows(6)
		flip:SetFlipBookColumns(5)
		flip:SetFlipBookFrames(30)
		flip:SetDuration(1)
	end
	f.border = f:CreateTexture(nil, "OVERLAY")
	f.border:SetAllPoints()
	f.border:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
	f.border:SetBlendMode("ADD")
	f.borderAnim = f:CreateAnimationGroup()
	f.borderAnim:SetLooping("BOUNCE")
	local fade = f.borderAnim:CreateAnimation("Alpha")
	fade:SetFromAlpha(1)
	fade:SetToAlpha(0.3)
	fade:SetDuration(0.45)
	fade:SetSmoothing("IN_OUT")
	return f
end

local function StyleVisual(f, button, style, color)
	local w, h = button:GetSize()
	local proc = style == "proc" and f.hasAtlas
	local scale = proc and 1.4 or 1.8
	f:SetSize(w * scale, h * scale)
	f.proc:SetShown(proc)
	f.border:SetShown(not proc)
	f.proc:SetDesaturated(true) -- so the tint is the chosen colour, not gold mixed with it
	f.proc:SetVertexColor(color.r, color.g, color.b, 1)
	f.border:SetVertexColor(color.r, color.g, color.b, 1)
	if proc then
		f.borderAnim:Stop()
		if not f.procAnim:IsPlaying() then
			f.procAnim:Play()
		end
	else
		f.procAnim:Stop()
		if not f.borderAnim:IsPlaying() then
			f.borderAnim:Play()
		end
	end
end

-- Keeps `vfClip` empty (zero size) until a Voidfall text exists to measure it by.
local function CloseVoidClip(entry)
	entry.vfClip:ClearAllPoints()
	entry.vfClip:SetPoint("TOPLEFT", entry.gate, "TOPLEFT")
	entry.vfClip:SetPoint("BOTTOMRIGHT", entry.gate, "TOPLEFT")
end

local function VoidFormatter(at)
	if not (C_StringUtil and C_StringUtil.CreateNumericRuleFormatter) then
		return nil
	end
	local f = C_StringUtil.CreateNumericRuleFormatter()
	local ok = pcall(f.SetBreakpoints, f, { { threshold = 0, format = "" }, { threshold = at, format = VOID_WIDE } })
	return ok and f or nil
end

-- The engine slot that measures Voidfall for one button; rebuilt when the ready stacks change.
local function BuildVoidSlot(entry, at)
	if entry.vf and entry.vf.container then
		entry.vf.container:Hide()
	end
	entry.vf = { at = at }
	CloseVoidClip(entry)
	local formatter = VoidFormatter(at)
	if not formatter then
		entry.vf.note = "the client has no number rule formatter, or refused the rule"
		return
	end
	if not C_AddOns.IsAddOnLoaded("Blizzard_AuraContainer") then
		C_AddOns.LoadAddOn("Blizzard_AuraContainer")
	end
	local ids = {}
	for _, id in ipairs(VOIDFALL_IDS) do
		ids[id] = true
	end
	local vf = entry.vf
	local ok, err = pcall(function()
		local container = CreateFrame("AuraContainer", nil, entry.holder, "CustomAuraContainerTemplate")
		container:SetPoint("CENTER", entry.holder, "CENTER")
		container:SetSize(1, 1)
		container:AddAuraSlot("voidfallglow", "HELPFUL", {
			candidateFilters = { includeSpellIDs = ids },
			initializeFrame = function(button)
				local okInit, errInit = pcall(function()
					vf.button = button
					button:SetAllPoints(entry.holder)
					pcall(button.SetMouseClickEnabled, button, false)
					pcall(button.SetMouseMotionEnabled, button, false)
					local carrier = CreateFrame("Frame", nil, button)
					carrier:SetAllPoints(button)
					carrier:EnableMouse(false)
					local text = carrier:CreateFontString(nil, "OVERLAY")
					text:SetFont(ns.DEFAULT_FONT, 64, "")
					text:SetAlpha(0)
					text:SetPoint("BOTTOMLEFT", entry.gate, "BOTTOMLEFT")
					button:SetApplicationCount(text, { formatter = formatter })
					vf.text = text
					entry.vfClip:ClearAllPoints()
					entry.vfClip:SetPoint("TOPLEFT", entry.gate, "TOPLEFT")
					entry.vfClip:SetPoint("BOTTOMRIGHT", text, "BOTTOMRIGHT")
				end)
				if not okInit then
					vf.note = tostring(errInit)
				end
			end,
		})
		container:SetUnit("player")
		container:UpdateAllAuras()
		vf.container = container
	end)
	if not ok then
		vf.note = tostring(err)
	end
end

local function GlowEntry(button)
	local entry = glowEntries[button]
	if entry then
		return entry
	end
	entry = {}
	entry.holder = CreateFrame("Frame", nil, button)
	entry.holder:SetAllPoints(button)
	entry.holder:SetFrameLevel(button:GetFrameLevel() + 12)
	entry.gate = CreateFrame("StatusBar", nil, entry.holder)
	entry.gate:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
	entry.gate:SetStatusBarColor(0, 0, 0, 0)
	entry.gate:SetMinMaxValues(0, 1)
	entry.gate:SetValue(0)
	entry.soulClip = CreateFrame("Frame", nil, entry.holder)
	entry.soulClip:SetClipsChildren(true)
	entry.soulClip:SetPoint("TOPLEFT", entry.gate, "TOPLEFT")
	entry.soulClip:SetPoint("BOTTOMRIGHT", entry.gate:GetStatusBarTexture(), "BOTTOMRIGHT")
	entry.soulVisual = GlowVisual(entry.soulClip, button)
	entry.vfClip = CreateFrame("Frame", nil, entry.soulClip)
	entry.vfClip:SetClipsChildren(true)
	entry.vfClip:SetFrameLevel(entry.soulClip:GetFrameLevel() + 4)
	entry.vfVisual = GlowVisual(entry.vfClip, button)
	CloseVoidClip(entry)
	glowEntries[button] = entry
	return entry
end

local function GlowActive()
	local db = ns.db
	return db.glowSoulsEnabled and (IsVengeance() or ns.IsPreview()) and ns.ButtonsHoldingSpell ~= nil
end

-- Attaches glows to the buttons holding a rule's spell and styles them; detaches the rest. Cheap enough for twice a second.
local function SyncSoulGlows()
	local db = ns.db
	local active = GlowActive()
	local wanted = {}
	if active then
		for _, rule in ipairs(GLOW_RULES) do
			if db[rule.on] then
				local ids, names = { [rule.spellID] = true }, {}
				local override = C_Spell.GetOverrideSpell and C_Spell.GetOverrideSpell(rule.spellID)
				if override and not (issecretvalue and issecretvalue(override)) then
					ids[override] = true
				end
				local name = C_Spell.GetSpellName(rule.spellID)
				if name and not (issecretvalue and issecretvalue(name)) then
					names[name] = true
				end
				for _, button in ipairs(ns.ButtonsHoldingSpell(ids, names)) do
					wanted[button] = rule
				end
			end
		end
	end
	for button, entry in pairs(glowEntries) do
		if not wanted[button] then
			entry.holder:Hide()
			entry.rule = nil
		end
	end
	local previewing = ns.IsPreview()
	for button, rule in pairs(wanted) do
		local entry = GlowEntry(button)
		entry.rule = rule
		entry.holder:Show()
		-- The glow area: the button plus room for the glow around it.
		local w, h = button:GetSize()
		local m = math.max(w, h) * 0.45
		entry.gate:ClearAllPoints()
		entry.gate:SetPoint("TOPLEFT", button, "TOPLEFT", -m, m)
		entry.gate:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", m, -m)
		local at = db[rule.at]
		entry.gate:SetMinMaxValues(at - 1, at)
		StyleVisual(entry.soulVisual, button, db[rule.style], db[rule.color])
		StyleVisual(entry.vfVisual, button, db.glowVoidStyle, db.glowVoidColor)

		local void = db.glowVoidEnabled and db[rule.void]
		entry.vfClip:SetShown(void and true or false)
		entry.vfClip:SetParent(db.glowVoidNeedsSouls and entry.soulClip or entry.holder)
		entry.vfClip:SetFrameLevel(entry.soulClip:GetFrameLevel() + 4)
		if void and previewing then
			entry.vfClip:ClearAllPoints()
			entry.vfClip:SetPoint("TOPLEFT", entry.gate, "TOPLEFT")
			entry.vfClip:SetPoint("BOTTOMRIGHT", entry.gate, "BOTTOMRIGHT")
			entry.previewOpen = true
		elseif void then
			if not entry.vf or entry.vf.at ~= db.glowVoidAt then
				BuildVoidSlot(entry, db.glowVoidAt) -- closes the clip; the slot's text reopens it once Voidfall is seen
			elseif entry.previewOpen then
				if entry.vf.text then
					entry.vfClip:ClearAllPoints()
					entry.vfClip:SetPoint("TOPLEFT", entry.gate, "TOPLEFT")
					entry.vfClip:SetPoint("BOTTOMRIGHT", entry.vf.text, "BOTTOMRIGHT")
				else
					CloseVoidClip(entry)
				end
			end
			entry.previewOpen = nil
		end
	end
end

-- Ten times a second: feed the hidden counts to the gates.
local function FeedSoulGlows()
	local previewing = ns.IsPreview()
	local souls = ReadSouls()
	for _, entry in pairs(glowEntries) do
		if entry.rule and entry.holder:IsShown() then
			local _, at = entry.gate:GetMinMaxValues()
			entry.gate:SetValue(previewing and at or souls)
			if previewing then
				entry.vfClip:SetAlpha(1)
			elseif entry.vf and entry.vf.button then
				local ok, shown = pcall(entry.vf.button.IsShown, entry.vf.button)
				if not (ok and pcall(entry.vfClip.SetAlphaFromBoolean, entry.vfClip, shown, 1, 0)) then
					entry.vfClip:SetAlpha(1) -- no way to follow the button: the text width alone decides
					entry.noAlpha = true
				end
			end
		end
	end
end

function ns.ApplySoulGlows()
	SyncSoulGlows()
	FeedSoulGlows()
end

local function SoulGlowDebug(Show)
	local db = ns.db
	print(("  Soul Fragment glows: %s; Spirit Bomb %s at %d, Soul Cleave %s at %d; Voidfall glow %s at %d stacks (needs fragments: %s)"):format(
		db.glowSoulsEnabled and "on" or "off", db.glowBombEnabled and "on" or "off", db.glowBombAt,
		db.glowCleaveEnabled and "on" or "off", db.glowCleaveAt, db.glowVoidEnabled and "on" or "off", db.glowVoidAt,
		tostring(db.glowVoidNeedsSouls)))
	local n = 0
	for button, entry in pairs(glowEntries) do
		if entry.rule then
			n = n + 1
			local fill = entry.gate:GetStatusBarTexture()
			local vf = entry.vf
			print(("    %s on %s%s: gate %s (fill %s of %s); Voidfall slot %s, button %s, text %s, alpha follows button %s, problem %s"):format(
				entry.rule.name, button:GetName() or "?", button:IsVisible() and "" or " (hidden)", Show(entry.gate:GetValue()),
				Show(fill and fill:GetWidth()), Show(entry.gate:GetWidth()), vf and vf.container and "built" or "none",
				tostring(vf and vf.button ~= nil or false), tostring(vf and vf.text ~= nil or false), tostring(not entry.noAlpha),
				tostring(vf and vf.note)))
		end
	end
	if n == 0 then
		print("    no bar button holds Spirit Bomb or Soul Cleave (or the glows are off / not Vengeance)")
	end
end

local function InitSoulGlows()
	local driver = CreateFrame("Frame")
	local elapsed = 0
	driver:SetScript("OnUpdate", function(_, dt)
		elapsed = elapsed + dt
		glowRefresh = glowRefresh + dt
		if glowRefresh >= 0.5 then
			glowRefresh = 0
			SyncSoulGlows()
		end
		if elapsed >= POLL then
			elapsed = 0
			FeedSoulGlows()
		end
	end)
end

-- Entry points ---------------------------------------------------------------------------------------------------------

function ns.ApplyVengeance()
	ns.ApplyFury()
	ns.ApplySouls()
	ns.ApplyVoidfall()
	ns.ApplySoulGlows()
end

-- /mtr vengeancedebug
function ns.VengeanceDebug()
	ns.Print("Vengeance debug")
	if not furyFrame then
		print("  only created on a Demon Hunter")
		return
	end
	local db = ns.db
	local function Show(v)
		if issecretvalue and issecretvalue(v) then
			return "hidden"
		end
		return tostring(v)
	end
	print(("  Vengeance spec: %s; in combat: %s"):format(tostring(IsVengeance()), tostring(ns.InCombat())))
	print(("  Fury bar: %s, shown %s; fury %s of %s (split at %d, last readable max %s)"):format(db.furyEnabled and "on" or "off",
		tostring(furyFrame:IsShown()), Show(UnitPower("player", FURY)), Show(UnitPowerMax("player", FURY)), db.furySplit,
		tostring(lastFuryMax)))
	print(("  Soul Fragments: %s, style %s, hide at 0 %s, shown %s; count read %s (GetSpellCastCount %s); %d pips"):format(
		db.sfEnabled and "on" or "off", tostring(db.sfStyle), tostring(db.sfHideEmpty), tostring(soulFrame:IsShown()),
		Show(ReadSouls()), tostring(C_Spell and C_Spell.GetSpellCastCount ~= nil), shownPips))
	local fill = gate:GetStatusBarTexture()
	print(("    visible part: gate value %s, fill width %s of %s"):format(Show(gate:GetValue()), Show(fill and fill:GetWidth()),
		Show(gate:GetWidth())))
	print(("  Voidfall icon: %s, shown %s; engine display %s (%s); button %s; problem: %s"):format(db.vfEnabled and "on" or "off",
		tostring(vfFrame:IsShown()), vfActive and "live" or "NOT built", vfActive and vfActive.signature or "-",
		tostring(vfActive and vfActive.button ~= nil or false), tostring((vfActive and vfActive.note) or vfError)))
	for _, id in ipairs(VOIDFALL_IDS) do
		local ok, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, id)
		local state
		if not ok then
			state = "error"
		elseif aura == nil then
			state = "not on you (or hidden)"
		else
			state = "ON YOU, stacks " .. Show(aura.applications)
		end
		local name = C_Spell.GetSpellName and C_Spell.GetSpellName(id)
		print(("    %d %s: %s"):format(id, tostring(name), state))
	end
	SoulGlowDebug(Show)
end

function ns.InitVengeance()
	InitFury()
	InitSouls()
	InitVoidfall()
	InitSoulGlows()
	local events = CreateFrame("Frame")
	events:RegisterEvent("PLAYER_ENTERING_WORLD")
	events:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED")
	events:RegisterEvent("SPELLS_CHANGED")
	events:SetScript("OnEvent", ns.ApplyVengeance)
end
