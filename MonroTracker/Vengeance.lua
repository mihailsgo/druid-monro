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
-- Voidfall is three buffs (combat log, 12.1.7): 1256301 holds the stacks you build (1-2); at 3 it is replaced by 1256302,
-- "ready", which Spirit Bomb / Soul Cleave spend (3 -> 2 -> 1 -> gone within half a second); 1256322 then counts the meteors
-- in flight (1-3) for about five seconds. Only the first two are the stacks: the meteor buff read as stacks would show
-- 1-3 right after spending, so it is left out of every display.
local VOIDFALL_IDS = { 1256301, 1256302 }
local VOIDFALL_DEBUG_IDS = { { 1256301, "building, 1-2 stacks" }, { 1256302, "ready, 3 stacks" }, { 1256322, "meteors falling (not stacks)" } }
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

-- `width` (optional): how far below `at` the bars start to fill, for values far larger than Fury (Stagger is in health).
local function SetGate(glow, anim, list, on, at, value, width)
	if not on then
		glow:Hide()
		return
	end
	glow:Show()
	if not anim:IsPlaying() then
		anim:Play()
	end
	for _, s in ipairs(list) do
		s:SetMinMaxValues(at - (width or 0.5), at)
		s:SetValue(value)
	end
end

-- Runs `fn` protected. A part that fails on every frame or power update would flood the game's "AddOns are experiencing a
-- large number of errors" warning, so each part prints its first error in chat, keeps the latest in
-- MonroTrackerDB.vengeanceErrors (and /mtr vengeancedebug), and after MAX_FAILS errors in a row rests for PAUSE seconds,
-- then tries again. (It used to stop until /reload: one refused call in a dungeon froze the fragment glows for the rest
-- of the session, 2026-12-14.) `who` (optional) is another file's own label, saved-errors key, debug command and guard list
-- (Brewmaster.lua).
local MAX_FAILS = 10
local PAUSE = 10
local guards = {}
local VENGEANCE = { label = "Vengeance", store = "vengeanceErrors", command = "vengeancedebug", guards = guards }

local function Remember(name, err, count, who)
	local store = (who or VENGEANCE).store
	if MonroTrackerDB then
		MonroTrackerDB[store] = MonroTrackerDB[store] or {}
		MonroTrackerDB[store][name] = { err = tostring(err), count = count, when = date and date("%Y-%m-%d %H:%M:%S") }
	end
end

local function Guard(name, fn, who)
	who = who or VENGEANCE
	local st = { name = name, fails = 0, total = 0, pauses = 0 }
	who.guards[#who.guards + 1] = st
	return function(...)
		if st.pausedUntil then
			if GetTime() < st.pausedUntil then
				return
			end
			st.pausedUntil = nil
		end
		local ok, err = pcall(fn, ...)
		if ok then
			st.fails = 0
			return
		end
		st.fails = st.fails + 1
		st.total = st.total + 1
		st.err = tostring(err)
		Remember(name, st.err, st.total, who)
		if st.total == 1 then
			ns.Print(("%s %s failed: %s"):format(who.label, name, st.err))
		end
		if st.fails >= MAX_FAILS then
			st.fails = 0
			st.pauses = st.pauses + 1
			st.pausedUntil = GetTime() + PAUSE
			if st.pauses == 1 then
				ns.Print(("%s %s keeps failing, retrying every %d s (/mtr %s for details)"):format(who.label, name, PAUSE,
					who.command))
			end
		end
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
	events:SetScript("OnEvent", Guard("Fury bar", UpdateFury))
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
	if not ok then
		return 0
	end
	if issecretvalue and issecretvalue(n) then
		return n -- no truth test or comparison on a hidden value
	end
	return type(n) == "number" and n or 0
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
		if not IsVengeance() then
			cur = PREVIEW_SOULS
		end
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
	local update = Guard("Soul Fragments", UpdateSouls)
	soulFrame:SetScript("OnUpdate", function(_, dt)
		elapsed = elapsed + dt
		if elapsed >= POLL then
			elapsed = 0
			update()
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
--    prints one narrow character below the ready stacks and a long run of letters from them on (never an empty text,
--    as EllesmereUI's gates do). That text (invisible) starts VOID_PAD left of the glow area, along its bottom, so the
--    narrow one ends before the area and the long one runs far past it; `vfClip` reaches from left of the area to the
--    text's bottom right, so it covers the area only while the text is long. When Voidfall drops the text keeps its last
--    width; the stacks always run out through 1 (combat log: 3 -> 2 -> 1 -> gone), which is narrow, so the clip is closed
--    then too.
-- Nesting `vfClip` inside `soulClip` makes the Voidfall glow need the fragments as well.
--
-- The engine's rules (12.1, as EllesmereUI documents them; the "Anchoring disallowed ... UntrustedLayoutScriptExecution"
-- error in MonroTrackerDB.vengeanceErrors was the first one):
--  * An aura container stamps a layout aspect on everything in it, and only a frame that carries the aspect from its
--    creation may anchor to that content. So the clips that follow the stack text are made with Blizzard's
--    DisableUntrustedLayoutScriptsTemplate (AspectFrame); a plain frame anchored to the text was refused.
--  * In combat the engine's button refuses every call from addon code outside its creation window (IsShown included),
--    and the frames the engine content hangs from may not be moved, shown or hidden. So the glow area is placed once
--    (again only out of combat), holders go by alpha in combat, and nothing reads the engine's button in combat.
--  * A frame anchored to the engine's content takes that refusal along with it, for itself and everything under it:
--    in dungeon combat `vfClip`:SetAlpha() and its glow's SetSize() failed with "Attempt to access forbidden object"
--    (MonroTrackerDB.vengeanceErrors, 2026-12-14), and each failure ended the whole update, so the fragment glows of
--    the other buttons froze. (EllesmereUI: "Once owned by the aura engine, these regions may become forbidden".) So
--    nothing touches `vfClip` or its glow in combat: its alpha goes through `vfSwitch`, a plain frame it hangs from,
--    and its glow is styled only out of combat, when the look changed. Ancestors and siblings stay usable.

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
	{ key = "frame", name = "Thick border" },
	{ key = "both", name = "Proc + thick border" },
	{ key = "flash", name = "Flashing border" },
}
local PROC_ATLAS = "UI-HUD-ActionBar-Proc-Loop-Flipbook"
local BORDER_TEX = "Interface\\Buttons\\UI-ActionButton-Border"
local WHITE = "Interface\\Buttons\\WHITE8X8"
local MAX_BRIGHT = 3 -- stacked copies of a glow, the extra ones added (brighter)
-- The Voidfall gate's stack text (see above). At VOID_FONT the narrow text is far shorter than VOID_PAD and the long one
-- some 2400 wide: far past any glow area, yet short of VOID_REACH, the far end of an inverse clip, so no clip is ever
-- thousands of screens wide or turned inside out.
local VOID_FONT = 32
local VOID_PAD = 48
local VOID_NARROW = "."
local VOID_WIDE = string.rep("W", 80)
local VOID_REACH = 4000
local glowEntries = {} -- bar button -> entry, see GlowEntry
local glowRefresh = 0

local function HasProcAtlas()
	return C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(PROC_ATLAS) ~= nil
end

-- Size, brightness and border width of the glows (the Glow look page); `look` (optional) brings a glow's own size and
-- brightness ({ scale = percent, bright = 1-3 }), as the Untethered Rage icon's.
local function GlowLook(look)
	local db = ns.db
	local scale = math.max(0.5, ((look and look.scale) or db.glowSoulScale or 140) / 100)
	local bright = math.max(1, math.min(MAX_BRIGHT, (look and look.bright) or db.glowSoulBright or 2))
	local thick = math.max(1, db.glowSoulThick or 4)
	return scale, bright, thick
end

-- Room around a button for its glows, so the clip frames never cut a glow off.
local function GlowMargin(button, look)
	local w, h = button:GetSize()
	local scale, _, thick = GlowLook(look)
	return math.max(w, h) * math.max(0.45, (1.8 * scale - 1) / 2) + thick + 4
end

-- A glow drawn around `button`, in one of the styles of ns.SOUL_GLOW_STYLES; styled by StyleVisual. Each look has
-- MAX_BRIGHT copies so the brightness setting can stack them, and the thick border is four solid edges.
local function GlowVisual(parent, button)
	local f = CreateFrame("Frame", nil, parent)
	f:SetPoint("CENTER", button, "CENTER")
	f.hasAtlas = HasProcAtlas()
	f.procs, f.borders, f.edges = {}, {}, {}
	for i = 1, MAX_BRIGHT do
		local p = f:CreateTexture(nil, "OVERLAY")
		p:SetAllPoints()
		if i > 1 then
			p:SetBlendMode("ADD")
		end
		if f.hasAtlas then
			p:SetAtlas(PROC_ATLAS)
			local g = p:CreateAnimationGroup()
			g:SetLooping("REPEAT")
			local flip = g:CreateAnimation("FlipBook")
			flip:SetFlipBookRows(6)
			flip:SetFlipBookColumns(5)
			flip:SetFlipBookFrames(30)
			flip:SetDuration(1)
			p.anim = g
		end
		f.procs[i] = p
		local bd = f:CreateTexture(nil, "OVERLAY")
		bd:SetAllPoints()
		bd:SetTexture(BORDER_TEX)
		bd:SetBlendMode("ADD")
		f.borders[i] = bd
	end
	for i = 1, 4 do
		local e = f:CreateTexture(nil, "OVERLAY", nil, 7)
		e:SetTexture(WHITE)
		f.edges[i] = e
	end
	f.pulse = f:CreateAnimationGroup()
	f.pulse:SetLooping("BOUNCE")
	local fade = f.pulse:CreateAnimation("Alpha")
	fade:SetFromAlpha(1)
	fade:SetToAlpha(0.55)
	fade:SetDuration(0.45)
	fade:SetSmoothing("IN_OUT")
	-- "Flashing border": the same borders, blinking hard and fast.
	f.flash = f:CreateAnimationGroup()
	f.flash:SetLooping("BOUNCE")
	local blink = f.flash:CreateAnimation("Alpha")
	blink:SetFromAlpha(1)
	blink:SetToAlpha(0.1)
	blink:SetDuration(0.25)
	return f
end

local function PlaceEdges(f, button, t)
	local top, bottom, left, right = f.edges[1], f.edges[2], f.edges[3], f.edges[4]
	for _, e in ipairs(f.edges) do
		e:ClearAllPoints()
	end
	top:SetPoint("BOTTOMLEFT", button, "TOPLEFT", -t, 0)
	top:SetPoint("TOPRIGHT", button, "TOPRIGHT", t, t)
	bottom:SetPoint("TOPLEFT", button, "BOTTOMLEFT", -t, 0)
	bottom:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", t, -t)
	left:SetPoint("TOPRIGHT", button, "TOPLEFT", 0, 0)
	left:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", -t, 0)
	right:SetPoint("TOPLEFT", button, "TOPRIGHT", 0, 0)
	right:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", t, 0)
end

-- What a style draws on `f`: the proc flipbook (when the client has its atlas), the soft border (pulse, or proc without
-- the atlas) and the thick edges.
local function StyleParts(f, style)
	local wantsProc = style == "proc" or style == "both"
	return wantsProc and f.hasAtlas, style == "pulse" or style == "flash" or (wantsProc and not f.hasAtlas),
		style == "frame" or style == "both" or style == "flash"
end

-- The fading animation a style runs on the whole glow, if any: the fast blink for "flash", the slow pulse for the soft
-- border and the thick border.
local function FadeGroup(f, style)
	if style == "flash" then
		return f.flash
	end
	local _, soft = StyleParts(f, style)
	if soft or style == "frame" then
		return f.pulse
	end
end

local function StyleVisual(f, button, style, color, look)
	local scale, bright, thick = GlowLook(look)
	local w, h = button:GetSize()
	local proc, soft, edges = StyleParts(f, style)
	local base = proc and 1.4 or 1.8
	f:SetSize(w * base * scale, h * base * scale)
	local r, g, b = color.r, color.g, color.b
	for i = 1, MAX_BRIGHT do
		local p, bd = f.procs[i], f.borders[i]
		local on = i <= bright
		p:SetShown(proc and on)
		p:SetDesaturated(true) -- so the tint is the chosen colour, not gold mixed with it
		p:SetVertexColor(r, g, b, 1)
		if p.anim then
			if proc and on then
				if not p.anim:IsPlaying() then
					p.anim:Play()
				end
			else
				p.anim:Stop()
			end
		end
		bd:SetShown(soft and on)
		bd:SetVertexColor(r, g, b, 1)
	end
	if edges then
		PlaceEdges(f, button, thick)
	end
	for _, e in ipairs(f.edges) do
		e:SetShown(edges)
		e:SetVertexColor(r, g, b, 1)
	end
	local fade = FadeGroup(f, style)
	for _, group in ipairs({ f.pulse, f.flash }) do
		if group == fade then
			if not group:IsPlaying() then
				group:Play()
			end
		else
			group:Stop()
		end
	end
end

-- The animation groups StyleVisual starts for `style` (the same tests), for an engine button that runs them itself.
local function VisualGroups(f, style, look)
	local proc = StyleParts(f, style)
	local _, bright = GlowLook(look)
	local groups = {}
	for i = 1, bright do
		if proc and f.procs[i].anim then
			groups[#groups + 1] = f.procs[i].anim
		end
	end
	groups[#groups + 1] = FadeGroup(f, style)
	return groups
end

-- Hands a glow's animation groups to the engine's button, which starts them each time it shows the buff and stops them
-- when it hides it. A client without the call keeps them running here instead (the glow still shows only with the buff,
-- as it is inside that button). Notes the count on `slot` for the debug lines.
local function HandOverGroups(slot, engineButton, groups)
	slot.groups = #groups
	for _, group in ipairs(groups) do
		group:Stop()
		if not (engineButton.AddAuraShownAnimation and pcall(engineButton.AddAuraShownAnimation, engineButton, group)) then
			group:Play()
			slot.unbound = true
		end
	end
end

-- Styles a glow under `vfClip` (refused in combat once the clip follows the engine's stack text, see above): out of
-- combat only, only when the look changed (`key` holds the last look applied, on the entry), and a refusal is noted
-- rather than raised.
local function StyleClipped(entry, key, visual, button, style, color)
	if InCombatLockdown() then
		return
	end
	local scale, bright, thick = GlowLook()
	local w, h = button:GetSize()
	local look = table.concat({ tostring(style), color.r, color.g, color.b, scale, bright, thick, w, h }, "|")
	if entry[key] == look then
		return
	end
	local ok, err = pcall(StyleVisual, visual, button, style, color)
	if ok then
		entry[key] = look
		entry.styleNote = nil
	else
		entry.styleNote = tostring(err)
	end
end

-- A frame that may anchor to the engine's stack text: it carries the engine's layout aspect from birth (see above). The
-- aspect only stops the frame's own OnSizeChanged scripts, which nothing here uses. Returns the frame and whether it
-- got the aspect (a client without the template gets a plain frame, whose anchor to the text is then refused).
local ASPECT_TEMPLATE = "DisableUntrustedLayoutScriptsTemplate"
local function AspectFrame(parent)
	local known = C_XMLUtil and C_XMLUtil.GetTemplateInfo and C_XMLUtil.GetTemplateInfo(ASPECT_TEMPLATE)
	if known then
		local ok, f = pcall(CreateFrame, "Frame", nil, parent, ASPECT_TEMPLATE)
		if ok and f then
			return f, true
		end
	end
	return CreateFrame("Frame", nil, parent), false
end

-- Places the glow area around the button. The engine's stack text hangs from it, so once that exists it is only moved
-- out of combat (and only when the size changed); SetPoint on the two corners replaces them without clearing first,
-- so a refused call cannot leave the area without anchors.
local function PlaceGate(entry, button)
	local m = GlowMargin(button)
	if entry.gateMargin == m or (entry.gateMargin and InCombatLockdown()) then
		return
	end
	local ok, err = pcall(function()
		entry.gate:SetPoint("TOPLEFT", button, "TOPLEFT", -m, m)
		entry.gate:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", m, -m)
	end)
	if ok then
		entry.gateMargin = m
	else
		entry.gateNote = tostring(err)
	end
end

-- Shows or hides a holder (it holds an engine container): by alpha, plus the shown state when that changes, which
-- the client may refuse in combat.
local function ShowHolder(entry, on)
	entry.holder:SetAlpha(on and 1 or 0)
	if entry.holder:IsShown() ~= on then
		pcall(entry.holder.SetShown, entry.holder, on)
	end
end

-- Keeps `vfClip` empty (zero size) until a Voidfall text exists to measure it by.
local function CloseVoidClip(entry)
	entry.vfClip:ClearAllPoints()
	entry.vfClip:SetPoint("TOPLEFT", entry.gate, "TOPLEFT")
	entry.vfClip:SetPoint("BOTTOMRIGHT", entry.gate, "TOPLEFT")
end

-- The whole glow area: the inverse (Metamorphosis) clip before any Voidfall has been seen, i.e. 0 stacks.
local function OpenVoidClip(entry)
	entry.vfClip:ClearAllPoints()
	entry.vfClip:SetPoint("TOPLEFT", entry.gate, "TOPLEFT")
	entry.vfClip:SetPoint("BOTTOMRIGHT", entry.gate, "BOTTOMRIGHT")
end

local function ResetVoidClip(entry)
	if entry.inverse then
		OpenVoidClip(entry)
	else
		CloseVoidClip(entry)
	end
end

-- VOID_NARROW below `openFrom` stacks, VOID_WIDE from it on.
local function VoidFormatter(openFrom)
	if not (C_StringUtil and C_StringUtil.CreateNumericRuleFormatter) then
		return nil
	end
	local R = Enum.NumericRuleFormatRounding
	local rounding = R and R.Down
	local f = C_StringUtil.CreateNumericRuleFormatter()
	local ok = pcall(f.SetBreakpoints, f, {
		{ threshold = 0, format = VOID_NARROW, rounding = rounding },
		{ threshold = math.max(1, openFrom), format = VOID_WIDE, rounding = rounding },
	})
	return ok and f or nil
end

-- Lays `vfClip` against the slot's stack text. Normal: from left of the text's start to the text's end, so it covers the
-- glow area only while the text is long. Inverse (`entry.inverse`, the Metamorphosis glow): from the text's end to
-- VOID_REACH, so it covers the area only while the text is narrow. Both always keep a positive width.
local function AnchorVoidClip(entry, text)
	entry.vfClip:ClearAllPoints()
	if entry.inverse then
		entry.vfClip:SetPoint("BOTTOMLEFT", text, "BOTTOMRIGHT")
		entry.vfClip:SetPoint("TOPRIGHT", entry.gate, "TOPLEFT", VOID_REACH, 0)
	else
		entry.vfClip:SetPoint("TOPLEFT", entry.gate, "TOPLEFT", -VOID_PAD - 8, 0)
		entry.vfClip:SetPoint("BOTTOMRIGHT", text, "BOTTOMRIGHT")
	end
end

-- The engine slot that measures Voidfall for one button; its text turns long from `openFrom` stacks (default `at`).
-- Rebuilt when `at` changes.
local function BuildVoidSlot(entry, at, openFrom)
	if entry.vf and entry.vf.container then
		entry.vf.container:Hide()
	end
	entry.vf = { at = at }
	local okReset, errReset = pcall(ResetVoidClip, entry) -- out of combat only (the callers check), so normally accepted
	if not okReset then
		entry.vf.note = "clip reset refused: " .. tostring(errReset)
		return
	end
	local formatter = VoidFormatter(openFrom or at)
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
					text:SetFont(ns.DEFAULT_FONT, VOID_FONT, "")
					text:SetWordWrap(false)
					text:SetJustifyH("LEFT")
					text:SetAlpha(0)
					text:SetPoint("BOTTOMLEFT", entry.gate, "BOTTOMLEFT", -VOID_PAD, 0)
					button:SetApplicationCount(text, { formatter = formatter })
					vf.text = text
					AnchorVoidClip(entry, text)
					vf.anchored = true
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
	-- The Voidfall glow's on/off switch: a plain frame between the fragment clip and `vfClip`, the one part of that
	-- chain addon code may still touch in combat.
	entry.vfSwitch = CreateFrame("Frame", nil, entry.soulClip)
	entry.vfSwitch:SetAllPoints(entry.holder)
	entry.vfSwitch:SetFrameLevel(entry.soulClip:GetFrameLevel() + 4)
	entry.vfSwitch:SetAlpha(0)
	entry.vfClip, entry.aspect = AspectFrame(entry.vfSwitch)
	entry.vfClip:SetClipsChildren(true)
	entry.vfVisual = GlowVisual(entry.vfClip, button)
	-- The preview's Voidfall glow, on a frame of its own so the clip never has to be moved off the stack text.
	entry.vfPreview = CreateFrame("Frame", nil, entry.soulClip)
	entry.vfPreview:SetAllPoints(entry.holder)
	entry.vfPreview:SetFrameLevel(entry.soulClip:GetFrameLevel() + 4)
	entry.vfPreview:SetAlpha(0)
	entry.vfPreviewVisual = GlowVisual(entry.vfPreview, button)
	entry.vfParent = entry.soulClip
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
		if not wanted[button] and entry.rule then
			ShowHolder(entry, false)
			entry.rule = nil
		end
	end
	for button, rule in pairs(wanted) do
		local entry = GlowEntry(button)
		entry.rule = rule
		ShowHolder(entry, true)
		PlaceGate(entry, button) -- the glow area: the button plus room for the glow around it
		local at = db[rule.at]
		entry.at = at
		entry.gate:SetMinMaxValues(at - 1, at)
		StyleVisual(entry.soulVisual, button, db[rule.style], db[rule.color])
		StyleClipped(entry, "vfLook", entry.vfVisual, button, db.glowVoidStyle, db.glowVoidColor)
		StyleVisual(entry.vfPreviewVisual, button, db.glowVoidStyle, db.glowVoidColor)

		entry.void = (db.glowVoidEnabled and db[rule.void]) and true or false
		-- Moving the Voidfall glow in or out of the fragment clip moves the engine-bound `vfClip` too: out of combat only.
		local parent = db.glowVoidNeedsSouls and entry.soulClip or entry.holder
		if entry.vfParent ~= parent and not InCombatLockdown() and pcall(function()
			local level = entry.soulClip:GetFrameLevel() + 4
			entry.vfSwitch:SetParent(parent)
			entry.vfSwitch:SetFrameLevel(level)
			entry.vfPreview:SetParent(parent)
			entry.vfPreview:SetFrameLevel(level)
		end) then
			entry.vfParent = parent
		end
		-- A container is only made out of combat; it closes the clip, and the slot's text opens it once Voidfall is seen.
		if entry.void and not InCombatLockdown() and (not entry.vf or entry.vf.at ~= db.glowVoidAt) then
			BuildVoidSlot(entry, db.glowVoidAt)
		end
	end
end

-- Turns a Voidfall / Metamorphosis glow on or off by its switch's alpha. A refusal is noted on the entry and in
-- MonroTrackerDB.vengeanceErrors["glow switch"] but not raised: it must not hold up the fragment gates.
local switchFails = 0
local function SetSwitch(entry, frame, on)
	local ok, err = pcall(frame.SetAlpha, frame, on and 1 or 0)
	if ok then
		entry.switchNote = nil
		return
	end
	entry.switchNote = tostring(err)
	switchFails = switchFails + 1
	Remember("glow switch", err, switchFails)
	if switchFails == 1 then
		ns.Print("Vengeance glow switch refused: " .. tostring(err))
	end
end

-- Ten times a second: feed the hidden count to each button's gate, each on its own so one refused call cannot stop the
-- others (the first error is raised after all of them are fed, for the Guard to note), then set the Voidfall switches.
local function FeedSoulGlows()
	local previewing = ns.IsPreview()
	local souls = ReadSouls()
	local firstErr
	for _, entry in pairs(glowEntries) do
		if entry.rule and entry.at then
			local ok, err = pcall(entry.gate.SetValue, entry.gate, previewing and entry.at or souls)
			entry.feedNote = not ok and tostring(err) or nil
			firstErr = firstErr or (not ok and err) or nil
			SetSwitch(entry, entry.vfSwitch, entry.void and not previewing)
			SetSwitch(entry, entry.vfPreview, entry.void and previewing)
		end
	end
	if firstErr then
		error(firstErr, 0)
	end
end

-- Metamorphosis glow: Metamorphosis glows while Voidfall is at or below glowMetaMax stacks (none or 1 by default), so
-- it is pressed before the stacks are spent, unless Metamorphosis is on cooldown (see MetaReadyAlpha below) or, with
-- glowMetaDuringFree off, already up. One inverse clip, `vfClip`: the slot's stack text is narrow up to glowMetaMax
-- stacks and a long run of letters above, and the clip starts where the text ends, so it covers the glow area only while
-- the text is narrow. No Voidfall is covered too: before any is seen the clip is open over the whole area, and when the
-- buff drops the text keeps the width of its last count, which is always 1 (the ready buff is spent 3 -> 2 -> 1 -> gone,
-- and the building buff only leaves at 2 when the ready one replaces it at 3). That is also why the limit is at least 1.
-- Nothing asks the engine's button whether it is shown: in combat it refuses the call. Vengeance's Metamorphosis is
-- 187827 on live buttons, 191427 is the shared (Havoc) ID some bars store; both match.
local METAMORPHOSIS_IDS = { 187827, 191427 }
local metaEntries = {}

local function MetaMax()
	return math.max(1, ns.db.glowMetaMax or 1)
end

-- Metamorphosis already up: a paid Metamorphosis cast on top of a running one restarts it at 20 s and the time left is
-- lost (combat logs 2026-12-15: a free one, then the paid one 6 s later, at 13:40:21 and 18:36:55, about 4 s lost each
-- time); a free one (Untethered Rage, 10 s) adds its time on top (five casts, each ending about 30 s after the paid one).
-- The buff is hidden in combat, so two things stand in for it:
--  * the cooldown: a paid Metamorphosis starts it, so the glow always needs Metamorphosis off cooldown (MetaReadyAlpha).
--  * a cast clock (ns.MetaClockLeft, AbilityGlow.lua): a free one leaves the cooldown alone, so every Metamorphosis cast
--    counts for the 10 s a free one lasts, added on top of what is left, like the buff.
-- With glowMetaDuringFree (on by default since 2026-12-24) the clock is not used, so the glow shows during a free one.
-- Every Metamorphosis gives 3 Voidfall, so the stack limit keeps the glow dark until those are spent, and it then comes on
-- for the paid one: in Warcraft Logs keys at +23 and +24, 32 of 36 paid ones that came ready during a running
-- Metamorphosis were pressed before it ended, typically 6-7 s after the free one with a Spirit Bomb in between (at +20 to
-- +22 it was 9 of 30). Off, the clock holds the glow off until the free one is over.
local function Readable(v)
	return v ~= nil and not (issecretvalue and issecretvalue(v))
end

-- The plain cooldown's time left can include the global cooldown, which is never longer than this. When that time is all
-- the client gives (no isActive, no isOnGCD), up to this much left counts as ready, so the glow does not blink off with
-- every global cooldown; it may then come on this much early.
local GCD_LONGEST = 1.6
local metaTimeCurves = {}

-- Alpha 1 ("ready", or with `cooling` 0) up to `grace` seconds left, the other way round past that.
local function CooldownTimeCurve(cooling, grace)
	local key = (cooling and "cooling " or "ready ") .. grace
	local curve = metaTimeCurves[key]
	if not curve then
		local ready, running = cooling and 0 or 1, cooling and 1 or 0
		curve = C_CurveUtil.CreateCurve()
		if grace > 0 then
			curve:AddPoint(0, ready)
		end
		curve:AddPoint(grace, ready)
		curve:AddPoint(grace + 0.001, running)
		metaTimeCurves[key] = curve
	end
	return curve
end

-- What the client says about one of Metamorphosis's two timers: true (running) or false (not), a duration object when it
-- gives only the time left (turned into a secret alpha through a curve), "gcd" (only the global cooldown), "none" (not a
-- charge spell) or nil (no answer).
local function RechargeReading(id)
	local charges = C_Spell.GetSpellCharges and C_Spell.GetSpellCharges(id)
	if not charges then
		return "none"
	end
	if Readable(charges.isActive) then
		return charges.isActive and true or false
	end
	if C_Spell.GetSpellChargeDuration and C_CurveUtil and C_CurveUtil.CreateCurve then
		local duration = C_Spell.GetSpellChargeDuration(id)
		if duration then
			return duration
		end
	end
	return nil
end

local function CooldownReading(id)
	local info = C_Spell.GetSpellCooldown and C_Spell.GetSpellCooldown(id)
	if info and Readable(info.isOnGCD) and info.isOnGCD then
		return "gcd"
	end
	if info and Readable(info.isActive) then
		return info.isActive and true or false
	end
	if C_Spell.GetSpellCooldownDuration and C_CurveUtil and C_CurveUtil.CreateCurve then
		local duration = C_Spell.GetSpellCooldownDuration(id)
		if duration then
			return duration
		end
	end
	return nil
end

local READING_TEXT = { [true] = "running", [false] = "not running", gcd = "global cooldown only",
	none = "none (not a charge spell)" }

local function ReadingText(r)
	if r == nil then
		return "unknown"
	end
	return READING_TEXT[r] or "time left (hidden, as an alpha)"
end

local function IsDuration(r)
	return r ~= nil and type(r) ~= "boolean" and type(r) ~= "string"
end

-- The alpha for "Metamorphosis is off cooldown" (or with `cooling`, "on cooldown"), or nil to keep the last one (only the
-- global cooldown is running), plus how it was read (for /mtr vengeancedebug), plus a second alpha for a second gate
-- frame nested in the first (always a number, 1 when there is nothing for it).
-- Metamorphosis is a charge spell on current clients (one charge), and its recharge is not always where its cooldown is:
--  * 2026-12-16: the recharge ran and the plain cooldown stayed empty; reading only the cooldown kept the glow on with
--    1:46 left. So the recharge was read first, and alone.
--  * 2026-12-18: the glow was on with 44 s showing on the button (screenshot). The ready glow of the Glow page was on
--    too, and its tracker had measured Metamorphosis's recharge at 11.6 s on 12-17 (it is about 70 s): the client said
--    the recharge had stopped while the cooldown went on.
-- So both are read, and either one running is enough to keep the glow off. The client reports whether each runs
-- (isActive) even in combat; failing that it turns the time left into an alpha itself (a duration object through a
-- curve, as CooldownManagerCentered does), which is secret: only for SetAlpha. Two such alphas cannot be combined in
-- code, so the second goes to its own gate frame; nested frames multiply their alphas, so the glow needs both to say
-- ready. With `cooling` (either one running) the recharge's is used. Unknown counts as 1 either way (the glow stays as it
-- was before this gate).
local function MetaReadyAlpha(cooling)
	local id = METAMORPHOSIS_IDS[1]
	local recharge, cooldown = RechargeReading(id), CooldownReading(id)
	local how = ("recharge %s, cooldown %s"):format(ReadingText(recharge), ReadingText(cooldown))
	local ready, running = cooling and 0 or 1, cooling and 1 or 0
	if recharge == true or cooldown == true then
		return running, how, 1
	end
	-- The alphas may be secret, so whether there is one is kept apart (a secret cannot even be compared with nil).
	local first, second, haveFirst = nil, 1, false
	if IsDuration(recharge) then
		first, haveFirst = recharge:EvaluateRemainingDuration(CooldownTimeCurve(cooling, 0)), true
	end
	if IsDuration(cooldown) then
		local alpha = cooldown:EvaluateRemainingDuration(CooldownTimeCurve(cooling, GCD_LONGEST))
		if not haveFirst then
			first, haveFirst = alpha, true
		elseif cooling then
			how = how .. " (both hidden: the recharge's used)"
		else
			second = alpha
		end
	end
	if haveFirst then
		return first, how, second
	end
	-- Only plain answers from here: neither timer is running, or there is no answer.
	if recharge == nil then
		return 1, how, 1 -- a charge spell whose recharge cannot be read
	end
	if recharge == "none" then
		if cooldown == "gcd" then
			return nil, how, 1
		elseif cooldown == nil then
			return 1, how, 1
		end
	end
	return ready, how, 1
end

-- MetaReadyAlpha's "keep the last alpha" (nil), told apart from a secret alpha without comparing the secret.
local function KeepLast(alpha)
	if issecretvalue and issecretvalue(alpha) then
		return false
	end
	return alpha == nil
end

local function MetaEntry(button)
	local entry = metaEntries[button]
	if entry then
		return entry
	end
	entry = { inverse = true }
	entry.holder = CreateFrame("Frame", nil, button)
	entry.holder:SetAllPoints(button)
	entry.holder:SetFrameLevel(button:GetFrameLevel() + 12)
	entry.gate = CreateFrame("Frame", nil, entry.holder) -- the glow area; the Voidfall slot lays its text along it
	entry.preview = CreateFrame("Frame", nil, entry.holder)
	entry.preview:SetAllPoints(entry.holder)
	entry.previewVisual = GlowVisual(entry.preview, button)
	entry.readyGate = CreateFrame("Frame", nil, entry.holder) -- Metamorphosis off cooldown, as an alpha (MetaReadyAlpha)
	entry.readyGate:SetAllPoints(entry.holder)
	-- The second alpha MetaReadyAlpha gives (both timers hidden); nested, so the two multiply.
	entry.readyGate2 = CreateFrame("Frame", nil, entry.readyGate)
	entry.readyGate2:SetAllPoints(entry.holder)
	entry.vfSwitch = CreateFrame("Frame", nil, entry.readyGate2) -- on/off for `vfClip`, which is refused in combat
	entry.vfSwitch:SetAllPoints(entry.holder)
	entry.vfSwitch:SetAlpha(0)
	entry.vfClip, entry.aspect = AspectFrame(entry.vfSwitch)
	entry.vfClip:SetClipsChildren(true)
	entry.lowVisual = GlowVisual(entry.vfClip, button)
	OpenVoidClip(entry)
	metaEntries[button] = entry
	return entry
end

-- A list of spell IDs (with their overrides) and their names, as ns.ButtonsHoldingSpell takes them.
local function BarSpells(list)
	local ids, names = {}, {}
	for _, id in ipairs(list) do
		ids[id] = true
		local override = C_Spell.GetOverrideSpell and C_Spell.GetOverrideSpell(id)
		if override and not (issecretvalue and issecretvalue(override)) then
			ids[override] = true
		end
		local name = C_Spell.GetSpellName(id)
		if name and not (issecretvalue and issecretvalue(name)) then
			names[name] = true
		end
	end
	return ids, names
end

local function MetaSpells()
	return BarSpells(METAMORPHOSIS_IDS)
end

local function SyncMetaGlows()
	local db = ns.db
	local wanted = {}
	if db.glowMetaEnabled and (IsVengeance() or ns.IsPreview()) and ns.ButtonsHoldingSpell then
		for _, button in ipairs(ns.ButtonsHoldingSpell(MetaSpells())) do
			wanted[button] = true
		end
	end
	for button, entry in pairs(metaEntries) do
		if not wanted[button] and entry.on then
			ShowHolder(entry, false)
			entry.on = nil
		end
	end
	local max = MetaMax()
	for button in pairs(wanted) do
		local entry = MetaEntry(button)
		entry.on = true
		ShowHolder(entry, true)
		PlaceGate(entry, button)
		StyleVisual(entry.previewVisual, button, db.glowMetaStyle, db.glowMetaColor)
		StyleClipped(entry, "lowLook", entry.lowVisual, button, db.glowMetaStyle, db.glowMetaColor)
		if not InCombatLockdown() and (not entry.vf or entry.vf.at ~= max) then
			BuildVoidSlot(entry, max, max + 1) -- opens the clip (no Voidfall seen yet) until the slot's text exists
		end
	end
end

local function FeedMetaGlows()
	local previewing = ns.IsPreview()
	local heldOff = not ns.db.glowMetaDuringFree and ns.MetaClockLeft() > 0
	local ready, ready2, keep, readyErr = 1, 1, false, nil
	if not previewing then
		local ok, value, _, value2 = pcall(MetaReadyAlpha)
		if ok then
			ready, ready2, keep = value, value2, KeepLast(value)
		else
			readyErr = value
		end
	end
	for _, entry in pairs(metaEntries) do
		if entry.on then
			SetSwitch(entry, entry.preview, previewing)
			if not keep then
				local ok, err = pcall(entry.readyGate.SetAlpha, entry.readyGate, ready)
				local ok2, err2 = pcall(entry.readyGate2.SetAlpha, entry.readyGate2, ready2)
				entry.readyNote = not ok and tostring(err) or not ok2 and tostring(err2)
					or readyErr and tostring(readyErr) or nil
			end
			-- Without a slot the stacks are unknown, so no glow rather than a constant one.
			SetSwitch(entry, entry.vfSwitch, not previewing and not heldOff and entry.vf and entry.vf.container)
		end
	end
end

-- "yes"/"NO" for whether a frame carries the engine's layout aspect (needed to anchor to the stack text).
local function AspectText(entry)
	return entry.aspect and "yes" or "NO (the clip cannot follow the stack text)"
end

-- obj:method() for the debug lines, or "refused" when the client will not answer (engine frames in combat).
local function Ask(obj, method)
	if not obj then
		return nil
	end
	local ok, v = pcall(obj[method], obj)
	if not ok then
		return "refused"
	end
	return v -- may be secret: only Show() it, never test it
end

-- Where the debug lines go: chat, or a saved snapshot (SaveGlowSnapshot).
local debugOut = print

local function ShowValue(v)
	if issecretvalue and issecretvalue(v) then
		return "hidden"
	end
	return tostring(v)
end

-- obj:method() - base:baseMethod(), rounded, for the debug lines: where an edge sits against the glow area's left edge.
local function Offset(obj, method, base, baseMethod)
	local a, b = Ask(obj, method), Ask(base, baseMethod)
	if issecretvalue and (issecretvalue(a) or issecretvalue(b)) then
		return "hidden" -- tested before anything compares them
	end
	if a == nil or b == nil then
		return "none"
	end
	if type(a) ~= "number" or type(b) ~= "number" then
		return "refused"
	end
	return ("%+d"):format(math.floor(a - b + 0.5))
end

-- The slot's stack text and the clip, measured from the glow area's left edge (the narrow text ends near -39, the long
-- one some 2300 further right; an open inverse clip starts left of 0, a closed one far right of the area).
local function ClipGeometry(entry)
	local vf = entry.vf
	return ("area width %s, text %s..%s, clip %s..%s"):format(ShowValue(Ask(entry.gate, "GetWidth")),
		Offset(vf and vf.text, "GetLeft", entry.gate, "GetLeft"), Offset(vf and vf.text, "GetRight", entry.gate, "GetLeft"),
		Offset(entry.vfClip, "GetLeft", entry.gate, "GetLeft"), Offset(entry.vfClip, "GetRight", entry.gate, "GetLeft"))
end

-- The refusals an entry noted, for the debug lines: glow area placement, a restyle of a clipped glow, the last update.
local function EntryNotes(entry)
	local out = {}
	if entry.gateNote then
		out[#out + 1] = "; glow area: " .. entry.gateNote
	end
	if entry.styleNote then
		out[#out + 1] = "; restyle refused: " .. entry.styleNote
	end
	if entry.feedNote then
		out[#out + 1] = "; update refused: " .. entry.feedNote
	end
	if entry.readyNote then
		out[#out + 1] = "; cooldown gate: " .. entry.readyNote
	end
	if entry.switchNote then
		out[#out + 1] = "; switch refused: " .. entry.switchNote
	end
	return table.concat(out)
end

local function MetaGlowDebug(Show)
	local db = ns.db
	debugOut(("  Metamorphosis glow: %s, up to %d Voidfall stacks, during a free one %s, style %s"):format(
		db.glowMetaEnabled and "on" or "off", MetaMax(), db.glowMetaDuringFree and "on" or "off",
		tostring(db.glowMetaStyle)))
	local okReady, ready, how, ready2 = pcall(MetaReadyAlpha)
	local left = ns.MetaClockLeft()
	debugOut(("    held off: Metamorphosis up by our casts %s; off-cooldown alpha %s"):format(
		left > 0 and ("%s, %.1f s left"):format(db.glowMetaDuringFree and "no (glows during a free one)" or "yes", left)
			or "no",
		okReady and (KeepLast(ready) and ("kept (from %s)"):format(tostring(how))
			or ("%s x %s (from %s)"):format(Show(ready), Show(ready2), tostring(how)))
			or ("error " .. tostring(ready))))
	local n = 0
	for button, entry in pairs(metaEntries) do
		if entry.on then
			n = n + 1
			local vf = entry.vf
			debugOut(("    on %s%s: glow switch %s (holder %s, cooldown gate %s, clip shown %s), open width %s (0 = closed: Voidfall above the limit); Voidfall slot %s, Voidfall seen %s, clip on its text %s, stack text width %s; %s; aspect %s; problem %s%s"):format(
				button:GetName() or "?", button:IsVisible() and "" or " (hidden)", Show(Ask(entry.vfSwitch, "GetAlpha")),
				Show(entry.holder:GetAlpha()),
				Show(Ask(entry.readyGate, "GetAlpha")) .. " x " .. Show(Ask(entry.readyGate2, "GetAlpha")),
				Show(Ask(entry.vfClip, "IsVisible")),
				Show(Ask(entry.vfClip, "GetWidth")), vf and vf.container and "built" or "none", tostring(vf and vf.button ~= nil or false),
				tostring(vf and vf.anchored or false), Show(Ask(vf and vf.text, "GetStringWidth")), ClipGeometry(entry),
				AspectText(entry), tostring(vf and vf.note), EntryNotes(entry)))
		end
	end
	if n == 0 then
		debugOut("    no bar button holds Metamorphosis (or the glow is off / not Vengeance)")
	end
end

function ns.ApplySoulGlows()
	SyncSoulGlows()
	FeedSoulGlows()
	SyncMetaGlows()
	FeedMetaGlows()
end

local function SoulGlowDebug(Show)
	local db = ns.db
	debugOut(("  Soul Fragment glows: %s; Spirit Bomb %s at %d, Soul Cleave %s at %d; Voidfall glow %s at %d stacks (needs fragments: %s)"):format(
		db.glowSoulsEnabled and "on" or "off", db.glowBombEnabled and "on" or "off", db.glowBombAt,
		db.glowCleaveEnabled and "on" or "off", db.glowCleaveAt, db.glowVoidEnabled and "on" or "off", db.glowVoidAt,
		tostring(db.glowVoidNeedsSouls)))
	local n = 0
	for button, entry in pairs(glowEntries) do
		if entry.rule then
			n = n + 1
			local fill = entry.gate:GetStatusBarTexture()
			local vf = entry.vf
			debugOut(("    %s on %s%s: gate %s (fill %s of %s); Voidfall glow %s (switch %s), slot %s, Voidfall seen %s, clip on its text %s, open width %s; %s; aspect %s; problem %s%s"):format(
				entry.rule.name, button:GetName() or "?", button:IsVisible() and "" or " (hidden)", Show(Ask(entry.gate, "GetValue")),
				Show(Ask(fill, "GetWidth")), Show(Ask(entry.gate, "GetWidth")), entry.void and "on" or "off",
				Show(Ask(entry.vfSwitch, "GetAlpha")), vf and vf.container and "built" or "none", tostring(vf and vf.button ~= nil or false),
				tostring(vf and vf.anchored or false), Show(Ask(entry.vfClip, "GetWidth")), ClipGeometry(entry), AspectText(entry),
				tostring(vf and vf.note), EntryNotes(entry)))
		end
	end
	if n == 0 then
		debugOut("    no bar button holds Spirit Bomb or Soul Cleave (or the glows are off / not Vengeance)")
	end
end

-- Untethered Rage: a free Metamorphosis ---------------------------------------------------------------------------------
--
-- Untethered Rage (1270476) is a 12 s buff that lets you cast Metamorphosis without its cooldown; casting Metamorphosis
-- removes it (combat logs 2026-12-15, the user's Vengeance DH). It never stacks (301 in the 12-15..12-18 logs, never two
-- at once), and Metamorphosis itself is one charge (paid casts never under 69.5 s apart).
-- On 2026-12-16 the user reported that pressing a free Meta with Metamorphosis ready started its cooldown, so the icon and
-- the bar glow were shown only while Metamorphosis was on cooldown (urOnlyOnCooldown). The logs say otherwise: in all
-- three clear cases (no paid cast in the 2 minutes before) the press used Untethered Rage and a paid Meta followed 12-25 s
-- later. So with Metamorphosis ready a free one is a second Meta to press ("two stacks", the user, 2026-12-18), and the
-- option is off by default; on, an addon frame between each display and its engine container takes the alpha of
-- MetaReadyAlpha(true), fed ten times a second (FeedUntethered). Like the other buffs it is hidden from addon code in
-- combat, so the engine draws both displays:
--  * An icon with the time left, as the Voidfall icon: an aura container on a frame of ours, whose button the engine shows
--    only while the buff is on you.
--  * A glow on the Metamorphosis bar buttons. It is made inside the engine's button for the buff, so it shows exactly
--    while the buff is up. Its animations are handed to that button (AddAuraShownAnimation, 12.1.5, as on the external
--    defensives row), which plays them while it shows the buff and stops them after. Addon code may touch the button only
--    while the engine makes it, so the look is baked in: a new look (style, colour, glow size, the bar button's size) gets
--    a new container, out of combat, once the look has held for REBUILD_DELAY (a colour dragged in the picker would
--    otherwise make one per step).
--  * A glow around the icon (asked for 2026-12-16, with a choice of looks to pick from): made inside the icon's own
--    engine button the same way, so it shows exactly with the icon. Its look is baked in too: the icon is rebuilt for a
--    new one. While previewing, a copy of ours shows the look as it is changed.
-- Any Demon Hunter spec: without the buff the engine shows nothing.

local UNTETHERED_RAGE = 1270476
-- The time shows tenths below 3 seconds and turns red below UR_WARN. 4 s is the last moment to hold a free one: in the
-- 24 top Vengeance runs of 2026-12 (Warcraft Logs, +22 to +24) half were pressed within 2 s and 9 in 10 within 8 s of the
-- 12, and 4 of 1,027 ran out; the user lost about 1 in 5 (26 of 129). The same UR_WARN starts the red countdown on the
-- Metamorphosis bar buttons (urBarCountdown, see the bar glows below).
local UR_DECIMALS, UR_WARN = 3, 4
local PREVIEW_UR_TIME = "8"
local urFrame, urUnlockBg, urEmpty, urPreview, urPreviewIcon, urPreviewTime, urPreviewGlow
local urGate -- holds the icon's engine containers; its alpha is "Metamorphosis on cooldown" (see FeedUntethered)
local urGateNote -- how that was last read, or why it failed (for /mtr vengeancedebug)
local urActive, urPending, urError
local urBuilt = {}

local function ShowForAnySpec(enabled, combatOnly)
	if not enabled then
		return false
	end
	if ns.IsPreview() then
		return true
	end
	return IsDemonHunter() and (not combatOnly or ns.InCombat())
end

local function UrTexture()
	return C_Spell.GetSpellTexture(UNTETHERED_RAGE) or C_Spell.GetSpellTexture(METAMORPHOSIS_IDS[1]) or FALLBACK_ICON
end

-- The icon glow's own size and brightness (GlowLook's `look`).
local function UrGlowLook()
	return { scale = ns.db.urGlowScale, bright = ns.db.urGlowBright }
end

-- Everything baked into the icon's engine button, so a change can be told apart. The glow's size follows the icon's.
local function UrSignature()
	local db = ns.db
	local parts = { db.urSwipe and 1 or 0, db.urShowTimer and 1 or 0, db.urTimerFontSize, db.urGlow and 1 or 0 }
	if db.urGlow then
		local c = db.urGlowColor
		local scale, bright, thick = GlowLook(UrGlowLook())
		for _, v in ipairs({ tostring(db.urGlowStyle), c.r, c.g, c.b, scale, bright, thick, db.urSize }) do
			parts[#parts + 1] = v
		end
	end
	return table.concat(parts, "|")
end

-- Runs once per icon button, in the only window where the engine lets addon code touch it.
local function InitUrButton(entry, button, style)
	entry.button = button
	button:SetAllPoints(urFrame)
	pcall(button.SetMouseClickEnabled, button, false)
	pcall(button.SetMouseMotionEnabled, button, false)

	local icon = button:CreateTexture(nil, "ARTWORK")
	icon:SetAllPoints(button)
	icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

	-- The cooldown is also the button's duration source, so the time text needs it even with the swipe off.
	local cooldown = CreateFrame("Cooldown", nil, button, "CooldownFrameTemplate")
	cooldown:SetAllPoints(button)
	cooldown:SetReverse(true)
	cooldown:SetDrawEdge(false)
	cooldown:SetHideCountdownNumbers(true)
	if cooldown.SetDrawSwipe then
		cooldown:SetDrawSwipe(style.swipe)
	end

	local timer
	if style.showTimer then
		local carrier = CreateFrame("Frame", nil, button)
		carrier:SetAllPoints(button)
		carrier:SetFrameLevel(cooldown:GetFrameLevel() + 5)
		carrier:EnableMouse(false)
		timer = carrier:CreateFontString(nil, "OVERLAY")
		timer:SetFont(ns.DEFAULT_FONT, style.timerFontSize, "OUTLINE") -- before the engine writes into it
		timer:SetPoint("CENTER", button, "CENTER", 0, 0)
	end

	button:SetIcon(icon)
	button:SetDurationCooldown(cooldown)
	if timer and not (ns.RegisterTimerText and ns.RegisterTimerText(button, timer, UR_DECIMALS, UR_WARN)) then
		entry.note = "time text refused"
	end

	-- Over the swipe, under the time text. Sized from our frame: the engine's button has no size of its own yet.
	if style.glow then
		local visual = GlowVisual(button, urFrame)
		visual:SetFrameLevel(cooldown:GetFrameLevel() + 2)
		StyleVisual(visual, urFrame, style.glowStyle, style.glowColor, style.glowLook)
		HandOverGroups(entry, button, VisualGroups(visual, style.glowStyle, style.glowLook))
		entry.glow = true
	end
end

local function BuildUr(signature)
	if not C_AddOns.IsAddOnLoaded("Blizzard_AuraContainer") then
		C_AddOns.LoadAddOn("Blizzard_AuraContainer")
	end
	local db = ns.db
	local c = db.urGlowColor
	-- Copies: the engine may make its button later, after another change.
	local style = { swipe = db.urSwipe, showTimer = db.urShowTimer, timerFontSize = db.urTimerFontSize, glow = db.urGlow,
		glowStyle = db.urGlowStyle, glowColor = { r = c.r, g = c.g, b = c.b }, glowLook = UrGlowLook() }
	local entry = { signature = signature }
	local ok, err = pcall(function()
		local container = CreateFrame("AuraContainer", nil, urGate, "CustomAuraContainerTemplate")
		container:SetPoint("CENTER", urFrame, "CENTER", 0, 0)
		container:SetSize(1, 1)
		container:AddAuraSlot("untetheredrage", "HELPFUL", {
			candidateFilters = { includeSpellIDs = { [UNTETHERED_RAGE] = true } },
			initializeFrame = function(button)
				local okInit, errInit = pcall(InitUrButton, entry, button, style)
				if not okInit then
					entry.note = tostring(errInit)
				end
			end,
		})
		container:SetUnit("player")
		container:UpdateAllAuras()
		container:SetFrameLevel(urFrame:GetFrameLevel() + 3)
		entry.container = container
	end)
	if not ok then
		urError = tostring(err)
		return nil
	end
	urError = nil
	return entry
end

-- Shows or hides an icon container only when that changes (it holds engine content, which the client may refuse to show or
-- hide in combat; a refusal is caught and tried again on the next apply).
local function ShowUrContainer(entry, on)
	if entry.shownState ~= on and pcall(entry.container.SetShown, entry.container, on) then
		entry.shownState = on
	end
end

local function ActivateUr(signature)
	local entry = urBuilt[signature]
	if not entry then
		entry = BuildUr(signature)
		if not entry then
			return
		end
		urBuilt[signature] = entry
	end
	if urActive and urActive ~= entry then
		ShowUrContainer(urActive, false)
	end
	urActive = entry
	ShowUrContainer(entry, not ns.IsPreview())
end

-- The icon's frame holds an engine container, so in combat it is switched by alpha ("only in combat"); it is shown or
-- hidden only when the feature is turned on or off, and a refusal of that is caught.
local function ApplyUrIcon()
	if not urFrame then
		return
	end
	local db = ns.db
	urFrame:SetSize(db.urSize, db.urSize)
	ns.PlaceFrame(urFrame, "urX", "urY")
	urFrame:EnableMouse(ns.unlocked)
	urUnlockBg:SetShown(ns.unlocked)
	local enabled = ShowForAnySpec(db.urEnabled, false)
	if urFrame:IsShown() ~= enabled then
		pcall(urFrame.SetShown, urFrame, enabled)
	end
	urFrame:SetAlpha(ShowForAnySpec(db.urEnabled, db.urCombatOnly) and 1 or 0)
	if not enabled then
		return
	end
	local previewing = ns.IsPreview()
	local tex = UrTexture()
	urEmpty:SetTexture(tex)
	urEmpty:SetShown(db.urShowEmpty and not previewing)
	urPreviewIcon:SetTexture(tex)
	urPreviewTime:SetFont(ns.DEFAULT_FONT, db.urTimerFontSize, "OUTLINE")
	urPreviewTime:SetShown(db.urShowTimer)
	urPreview:SetShown(previewing)
	-- The preview's glow follows every change at once (the real one is rebuilt once a look has held, below).
	urPreviewGlow:SetShown(previewing and db.urGlow)
	if previewing and db.urGlow then
		StyleVisual(urPreviewGlow, urFrame, db.urGlowStyle, db.urGlowColor, UrGlowLook())
	end

	local signature = UrSignature()
	if not urActive then
		ActivateUr(signature)
	elseif urActive.signature ~= signature and urPending ~= signature and not InCombatLockdown() then
		-- Out of combat only: a look changed in combat is built when combat ends (every setting is applied again then).
		urPending = signature
		C_Timer.After(REBUILD_DELAY, function()
			urPending = nil
			if urFrame:IsShown() and UrSignature() == signature and not InCombatLockdown() then
				ActivateUr(signature)
			end
		end)
	end
	if urActive then
		ShowUrContainer(urActive, not previewing)
	end
end

local function InitUrIcon()
	urFrame = CreateFrame("Frame", "MonroTrackerUntetheredRage", UIParent)
	urFrame:SetFrameStrata("MEDIUM")
	ns.MakeDraggable(urFrame, "urX", "urY")
	urUnlockBg = UnlockBg(urFrame)

	-- Dim icon under the engine's button: seen while you have no Untethered Rage, covered by the real icon once you do.
	urEmpty = urFrame:CreateTexture(nil, "ARTWORK")
	urEmpty:SetAllPoints()
	urEmpty:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	urEmpty:SetDesaturated(true)
	urEmpty:SetAlpha(0.35)

	urGate = CreateFrame("Frame", nil, urFrame)
	urGate:SetAllPoints()
	urGate:SetFrameLevel(urFrame:GetFrameLevel() + 1)

	urPreview = CreateFrame("Frame", nil, urFrame)
	urPreview:SetAllPoints()
	urPreview:SetFrameLevel(urFrame:GetFrameLevel() + 6)
	urPreview:Hide()
	urPreviewIcon = urPreview:CreateTexture(nil, "ARTWORK")
	urPreviewIcon:SetAllPoints()
	urPreviewIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	urPreviewGlow = GlowVisual(urPreview, urFrame)
	urPreviewGlow:SetFrameLevel(urPreview:GetFrameLevel() + 1)
	local timeCarrier = CreateFrame("Frame", nil, urPreview) -- over the glow, as on the real icon
	timeCarrier:SetAllPoints()
	timeCarrier:SetFrameLevel(urPreview:GetFrameLevel() + 3)
	urPreviewTime = timeCarrier:CreateFontString(nil, "OVERLAY")
	urPreviewTime:SetFont(ns.DEFAULT_FONT, 18, "OUTLINE")
	urPreviewTime:SetPoint("CENTER")
	urPreviewTime:SetText(PREVIEW_UR_TIME)
end

-- Glows on a bar spell while a buff is on you --------------------------------------------------------------------------
--
-- Each rule lights the bar buttons of `spells` while one of its buffs (`auras`) is on you. The glow is made inside the
-- engine's own button for the buff (see the Untethered Rage notes above), so the engine shows it exactly while the buff is
-- up, in combat too.
--  * Untethered Rage: a free Metamorphosis (`gated`, by choice only while it is on cooldown: see the notes above). With
--    `countdown` on (urBarCountdown) the bar buttons also get a red countdown in the last UR_WARN seconds: a duration text
--    on the same engine button whose colour curve is transparent above UR_WARN, so the engine shows it only then, in
--    combat too. The glow's animations cannot change with the time left (the engine plays them for the whole buff), so
--    the countdown is the warning that it is about to run out.
--  * Felfire Fist (talent): Infernal Strike places a Sigil of Flame where you land, out of combat or within 5 s of entering
--    combat. Two buffs (combat logs 2026-12-15): 1265751 while out of combat (refreshed about every 5 s, so it is up the whole
--    time between pulls) and 1265759, the 5 s window once combat starts; an Infernal Strike in it removes it and a Sigil of
--    Flame is placed without being cast (Sigil of Flame energize at the same moment, its damage when you land). Infernal
--    Strike glows while either buff is on you, so out of combat it glows the whole time (asked for, 2026-12-16).

local FELFIRE_FIST_COMBAT, FELFIRE_FIST_IDLE = 1265759, 1265751
local INFERNAL_STRIKE = 189110

local AURA_GLOWS = {
	{ key = "ur", name = "Untethered Rage", spellName = "Metamorphosis", spells = METAMORPHOSIS_IDS, on = "glowUrEnabled",
		style = "glowUrStyle", color = "glowUrColor", gated = true, countdown = "urBarCountdown",
		auras = function()
			return { UNTETHERED_RAGE }
		end },
	{ key = "ff", name = "Felfire Fist", spellName = "Infernal Strike", spells = { INFERNAL_STRIKE }, on = "glowFfEnabled",
		style = "glowFfStyle", color = "glowFfColor",
		auras = function()
			return { FELFIRE_FIST_COMBAT, FELFIRE_FIST_IDLE }
		end },
}
local auraGlowEntries = {} -- rule key -> bar button -> entry, see AuraGlowEntry
for _, rule in ipairs(AURA_GLOWS) do
	auraGlowEntries[rule.key] = {}
end

-- Everything that decides a glow's look (the buffs watched included), so a change can be told apart.
local function AuraGlowLook(rule, button)
	local db = ns.db
	local scale, bright, thick = GlowLook()
	local w, h = button:GetSize()
	local c = db[rule.color]
	return table.concat({ table.concat(rule.auras(db), ","), tostring(db[rule.style]), c.r, c.g, c.b, scale, bright, thick,
		math.floor(w + 0.5), math.floor(h + 0.5), rule.countdown and db[rule.countdown] and 1 or 0 }, "|")
end

local function AuraGlowEntry(rule, button)
	local entry = auraGlowEntries[rule.key][button]
	if entry then
		return entry
	end
	entry = {}
	entry.holder = CreateFrame("Frame", nil, button)
	entry.holder:SetAllPoints(button)
	entry.holder:SetFrameLevel(button:GetFrameLevel() + 14) -- over the low-Voidfall glow (+12)
	entry.gate = CreateFrame("Frame", nil, entry.holder) -- a gated rule's condition, as an alpha (FeedUntethered)
	entry.gate:SetAllPoints(entry.holder)
	entry.live = CreateFrame("Frame", nil, entry.gate) -- holds the engine's glow; dark while previewing
	entry.live:SetAllPoints(entry.holder)
	entry.preview = CreateFrame("Frame", nil, entry.holder)
	entry.preview:SetAllPoints(entry.holder)
	entry.preview:SetAlpha(0)
	entry.previewVisual = GlowVisual(entry.preview, button)
	if rule.countdown then
		-- What the countdown looks like in its last seconds, while previewing (the real one is the engine's).
		local carrier = CreateFrame("Frame", nil, entry.preview)
		carrier:SetAllPoints(entry.preview)
		carrier:SetFrameLevel(entry.preview:GetFrameLevel() + 6)
		entry.previewCountdown = carrier:CreateFontString(nil, "OVERLAY")
		entry.previewCountdown:SetFont(ns.DEFAULT_FONT, 18, "THICKOUTLINE") -- a font before any text; sized in SyncAuraGlow
		entry.previewCountdown:SetPoint("CENTER", button, "CENTER", 0, 0)
		entry.previewCountdown:SetTextColor(1, 0.15, 0.15, 1)
		entry.previewCountdown:SetText("3.2")
	end
	auraGlowEntries[rule.key][button] = entry
	return entry
end

-- Runs once, in the engine button's creation window: the glow is made and styled, and its animations handed over.
-- The countdown's font size: about half the bar button's height, so it reads over the icon without hiding all of it.
local function CountdownFontSize(barButton)
	local h = barButton:GetHeight() or 0
	return math.max(12, math.floor(h * 0.5 + 0.5))
end

-- The red countdown on a bar button (urBarCountdown), in the engine button's creation window.
local function InitCountdown(slot, engineButton, barButton)
	-- The duration source for the text: a cooldown that draws nothing (no swipe, edge, bling or numbers of its own).
	local cooldown = CreateFrame("Cooldown", nil, engineButton, "CooldownFrameTemplate")
	cooldown:SetAllPoints(barButton)
	cooldown:SetReverse(true)
	cooldown:SetDrawEdge(false)
	cooldown:SetHideCountdownNumbers(true)
	if cooldown.SetDrawSwipe then
		cooldown:SetDrawSwipe(false)
	end
	if cooldown.SetDrawBling then
		cooldown:SetDrawBling(false)
	end
	local carrier = CreateFrame("Frame", nil, engineButton) -- over the glow
	carrier:SetAllPoints(barButton)
	carrier:SetFrameLevel(engineButton:GetFrameLevel() + 20)
	carrier:EnableMouse(false)
	local text = carrier:CreateFontString(nil, "OVERLAY")
	text:SetFont(ns.DEFAULT_FONT, CountdownFontSize(barButton), "THICKOUTLINE") -- before the engine writes into it
	text:SetPoint("CENTER", barButton, "CENTER", 0, 0)
	text:SetTextColor(1, 1, 1, 0)
	engineButton:SetDurationCooldown(cooldown)
	if ns.RegisterWarningText and ns.RegisterWarningText(engineButton, text, UR_DECIMALS, UR_WARN) then
		slot.countdown = true
	else
		text:Hide()
		slot.countdownNote = "countdown refused by the client (the glow still works)"
	end
end

local function InitAuraGlowButton(slot, live, engineButton, barButton, style, color, countdown)
	slot.button = engineButton
	engineButton:SetAllPoints(live)
	pcall(engineButton.SetMouseClickEnabled, engineButton, false)
	pcall(engineButton.SetMouseMotionEnabled, engineButton, false)
	-- The engine's button is made for an icon; this one has no size or alpha, so only the glow is seen on the bar.
	local icon = engineButton:CreateTexture(nil, "BACKGROUND")
	icon:SetPoint("CENTER")
	icon:SetSize(1, 1)
	icon:SetAlpha(0)
	engineButton:SetIcon(icon)
	local visual = GlowVisual(engineButton, barButton)
	StyleVisual(visual, barButton, style, color)
	HandOverGroups(slot, engineButton, VisualGroups(visual, style))
	if countdown then
		-- Its own pcall: a refusal here must not cost the glow, which is already made and handed over.
		local ok, err = pcall(InitCountdown, slot, engineButton, barButton)
		if not ok then
			slot.countdownNote = "countdown: " .. tostring(err)
		end
	end
end

local function BuildAuraGlowSlot(rule, entry, barButton, look)
	if entry.slot and entry.slot.container then
		entry.slot.container:Hide()
	end
	local db = ns.db
	local style, c = db[rule.style], db[rule.color]
	local color = { r = c.r, g = c.g, b = c.b } -- a copy: the engine may make its button later, after another change
	local countdown = rule.countdown and db[rule.countdown] and true or false
	local ids = {}
	for _, id in ipairs(rule.auras(db)) do
		ids[id] = true
	end
	local slot = { look = look }
	entry.slot = slot
	if not C_AddOns.IsAddOnLoaded("Blizzard_AuraContainer") then
		C_AddOns.LoadAddOn("Blizzard_AuraContainer")
	end
	local live = entry.live
	local ok, err = pcall(function()
		local container = CreateFrame("AuraContainer", nil, live, "CustomAuraContainerTemplate")
		container:SetPoint("CENTER", live, "CENTER")
		container:SetSize(1, 1)
		container:AddAuraSlot("auraglow" .. rule.key, "HELPFUL", {
			candidateFilters = { includeSpellIDs = ids },
			initializeFrame = function(engineButton)
				local okInit, errInit = pcall(InitAuraGlowButton, slot, live, engineButton, barButton, style, color, countdown)
				if not okInit then
					slot.note = tostring(errInit)
				end
			end,
		})
		container:SetUnit("player")
		container:UpdateAllAuras()
		slot.container = container
	end)
	if not ok then
		slot.note = tostring(err)
	end
end

-- Attaches one rule's glow to the buttons holding its spell and keeps its look.
local function SyncAuraGlow(rule)
	local db = ns.db
	local entries = auraGlowEntries[rule.key]
	local wanted = {}
	if db[rule.on] and ns.ButtonsHoldingSpell then
		for _, button in ipairs(ns.ButtonsHoldingSpell(BarSpells(rule.spells))) do
			wanted[button] = true
		end
	end
	for button, entry in pairs(entries) do
		if not wanted[button] and entry.on then
			ShowHolder(entry, false)
			entry.on = nil
		end
	end
	local previewing = ns.IsPreview()
	local now = GetTime()
	for button in pairs(wanted) do
		local entry = AuraGlowEntry(rule, button)
		entry.on = true
		ShowHolder(entry, true)
		StyleVisual(entry.previewVisual, button, db[rule.style], db[rule.color])
		if entry.previewCountdown then
			entry.previewCountdown:SetFont(ns.DEFAULT_FONT, CountdownFontSize(button), "THICKOUTLINE")
			entry.previewCountdown:SetShown(db[rule.countdown] and true or false)
		end
		SetSwitch(entry, entry.preview, previewing)
		SetSwitch(entry, entry.live, not previewing)
		local look = AuraGlowLook(rule, button)
		if not InCombatLockdown() and not (entry.slot and entry.slot.look == look) then
			if entry.wantLook ~= look then
				entry.wantLook, entry.wantSince = look, now
			end
			if not entry.slot or now - entry.wantSince >= REBUILD_DELAY then
				BuildAuraGlowSlot(rule, entry, button, look)
			end
		end
	end
end

-- Every rule, twice a second and on every settings change. One rule failing does not hold up the others.
local function SyncAuraGlows()
	local firstErr
	for _, rule in ipairs(AURA_GLOWS) do
		local ok, err = pcall(SyncAuraGlow, rule)
		if not ok then
			firstErr = firstErr or (rule.name .. ": " .. tostring(err))
		end
	end
	if firstErr then
		error(firstErr, 0)
	end
end

function ns.ApplyUntethered()
	ApplyUrIcon()
	SyncAuraGlows()
end

-- Ten times a second: the icon and the gated bar glows get "Metamorphosis on cooldown" as their alpha, or 1 with the
-- setting off, while previewing, or for a Demon Hunter without it. Each SetAlpha on its own, so one refused call cannot
-- stop the others.
local function FeedUntethered()
	local alpha, how = 1, "off"
	if ns.db.urOnlyOnCooldown and not ns.IsPreview() and IsDemonHunter() then
		local ok, value, readHow = pcall(MetaReadyAlpha, true)
		if not ok then
			alpha, how = 1, "error: " .. tostring(value)
		elseif KeepLast(value) then
			return -- only the global cooldown: keep the last
		else
			alpha, how = value, readHow -- may be secret: only for SetAlpha
		end
	end
	urGateNote = how
	if urGate then
		local ok, err = pcall(urGate.SetAlpha, urGate, alpha)
		if not ok then
			urGateNote = how .. "; refused: " .. tostring(err)
		end
	end
	for _, rule in ipairs(AURA_GLOWS) do
		if rule.gated then
			for _, entry in pairs(auraGlowEntries[rule.key]) do
				if entry.on then
					local ok, err = pcall(entry.gate.SetAlpha, entry.gate, alpha)
					entry.gateNote = not ok and tostring(err) or nil
				end
			end
		end
	end
end

local function AuraState(id)
	local ok, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, id)
	return not ok and "error" or aura == nil and "not on you (or hidden)" or "ON YOU"
end

local function UrDebug(Show)
	local db = ns.db
	debugOut(("  Untethered Rage %d (%s): %s"):format(UNTETHERED_RAGE, Show(C_Spell.GetSpellName(UNTETHERED_RAGE)),
		AuraState(UNTETHERED_RAGE)))
	debugOut(("  Felfire Fist: %d (in combat) %s, %d (out of combat) %s"):format(FELFIRE_FIST_COMBAT,
		AuraState(FELFIRE_FIST_COMBAT), FELFIRE_FIST_IDLE, AuraState(FELFIRE_FIST_IDLE)))
	debugOut(("  Untethered Rage icon: %s, shown %s; engine display %s (%s); button %s; problem: %s"):format(
		db.urEnabled and "on" or "off", tostring(urFrame ~= nil and urFrame:IsShown()), urActive and "live" or "NOT built",
		urActive and urActive.signature or "-", tostring(urActive and urActive.button ~= nil or false),
		tostring((urActive and urActive.note) or urError)))
	debugOut(("  Untethered Rage only while Metamorphosis is on cooldown: %s; gate alpha %s (read from %s)"):format(
		db.urOnlyOnCooldown and "on" or "off", urGate and Show(Ask(urGate, "GetAlpha")) or "-", tostring(urGateNote)))
	debugOut(("  Untethered Rage icon glow: %s, style %s; on the live button %s, animations handed over %s%s"):format(
		db.urGlow and "on" or "off", tostring(db.urGlowStyle), tostring(urActive and urActive.glow or false),
		tostring(urActive and urActive.groups or 0),
		urActive and urActive.unbound and " (the client refused them: played by us)" or ""))
	for _, rule in ipairs(AURA_GLOWS) do
		debugOut(("  %s glow on %s: %s, style %s, buffs %s"):format(rule.name, rule.spellName,
			db[rule.on] and "on" or "off", tostring(db[rule.style]), table.concat(rule.auras(db), ", ")))
		local n = 0
		for button, entry in pairs(auraGlowEntries[rule.key]) do
			if entry.on then
				n = n + 1
				local slot = entry.slot
				debugOut(("    on %s%s: slot %s, engine button made %s, animations handed over %s%s; live alpha %s%s; problem %s%s"):format(
					button:GetName() or "?", button:IsVisible() and "" or " (hidden)", slot and slot.container and "built" or "none",
					tostring(slot and slot.button ~= nil or false), tostring(slot and slot.groups or 0),
					slot and slot.unbound and " (the client refused them: played by us)" or "", Show(Ask(entry.live, "GetAlpha")),
					rule.gated and (", gate alpha " .. Show(Ask(entry.gate, "GetAlpha"))) or "",
					tostring(slot and (slot.note or slot.countdownNote) or entry.gateNote), EntryNotes(entry)))
				if rule.countdown then
					debugOut(("      countdown in the last %d s: %s"):format(UR_WARN, not db[rule.countdown] and "off"
						or slot and slot.countdown and "registered" or tostring(slot and slot.countdownNote or "not built yet")))
				end
			end
		end
		if n == 0 then
			debugOut(("    no bar button holds %s (or the glow is off)"):format(rule.spellName))
		end
	end
end

local function InitSoulGlows()
	local driver = CreateFrame("Frame")
	local elapsed = 0
	local sync, feed = Guard("fragment glows (setup)", SyncSoulGlows), Guard("fragment glows", FeedSoulGlows)
	local syncMeta, feedMeta = Guard("Metamorphosis glow (setup)", SyncMetaGlows), Guard("Metamorphosis glow", FeedMetaGlows)
	local syncAura = Guard("buff glows (Untethered Rage, Felfire Fist)", SyncAuraGlows)
	local feedUr = Guard("Untethered Rage cooldown gate", FeedUntethered)
	driver:SetScript("OnUpdate", function(_, dt)
		elapsed = elapsed + dt
		glowRefresh = glowRefresh + dt
		if glowRefresh >= 0.5 then
			glowRefresh = 0
			sync()
			syncMeta()
			syncAura()
		end
		if elapsed >= POLL then
			elapsed = 0
			feed()
			feedMeta()
			feedUr()
		end
	end)
end

local wasVengeance = false -- at the last apply: at logout the client seems not to tell the spec any more

-- The glow debug lines, kept in MonroTrackerDB.vengeanceDiag[why] (a second after combat ends, and at logout / reload),
-- so a glow that misbehaved can be looked at from the saved file without copying chat.
local function SaveGlowSnapshot(why)
	if not (MonroTrackerDB and ns.db and (wasVengeance or IsVengeance())) then
		return
	end
	local lines = {}
	debugOut = function(line)
		lines[#lines + 1] = line
	end
	local ok, err = pcall(function()
		local auras = {}
		for _, id in ipairs(VOIDFALL_IDS) do
			local okAura, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, id)
			auras[#auras + 1] = ("%d %s"):format(id, not okAura and "error"
				or aura == nil and "absent" or ("stacks " .. ShowValue(aura.applications)))
		end
		lines[#lines + 1] = "  Voidfall now: " .. table.concat(auras, ", ")
		SoulGlowDebug(ShowValue)
		MetaGlowDebug(ShowValue)
		UrDebug(ShowValue)
		if ns.FieryBrandIconDebug then
			ns.FieryBrandIconDebug(ShowValue, debugOut)
		end
	end)
	debugOut = print
	if not ok then
		lines[#lines + 1] = "snapshot failed: " .. tostring(err)
	end
	MonroTrackerDB.vengeanceDiag = MonroTrackerDB.vengeanceDiag or {}
	MonroTrackerDB.vengeanceDiag[why] = { when = date and date("%Y-%m-%d %H:%M:%S"), lines = lines }
end

local function InitGlowSnapshots()
	local f = CreateFrame("Frame")
	f:RegisterEvent("PLAYER_REGEN_ENABLED")
	f:RegisterEvent("PLAYER_LOGOUT")
	local save = Guard("glow snapshot", SaveGlowSnapshot)
	f:SetScript("OnEvent", function(_, event)
		if event == "PLAYER_LOGOUT" then
			save("logout or reload")
		else
			C_Timer.After(1, function()
				save("after combat")
			end)
		end
	end)
end

-- Entry points ---------------------------------------------------------------------------------------------------------

-- Shared with FieryBrand.lua, ConsumeMagic.lua and Brewmaster.lua, which load after this file.
ns.VengeanceKit = {
	Guard = Guard,
	MakeGateGlow = MakeGateGlow,
	SetGate = SetGate,
	BarSpells = BarSpells,
	GlowMargin = GlowMargin,
	UnlockBg = UnlockBg,
	GlowVisual = GlowVisual,
	StyleVisual = StyleVisual,
	VisualGroups = VisualGroups,
	HandOverGroups = HandOverGroups,
	CooldownReading = CooldownReading,
	CooldownTimeCurve = CooldownTimeCurve,
	GCD_LONGEST = GCD_LONGEST,
}

function ns.ApplyVengeance()
	wasVengeance = IsVengeance()
	ns.ApplyFury()
	ns.ApplySouls()
	ns.ApplyVoidfall()
	ns.ApplySoulGlows()
	ns.ApplyUntethered()
	if ns.ApplyFieryBrandIcon then
		ns.ApplyFieryBrandIcon()
	end
	if ns.ApplyConsumeMagic then
		ns.ApplyConsumeMagic()
	end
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
	for _, pair in ipairs(VOIDFALL_DEBUG_IDS) do
		local id, what = pair[1], pair[2]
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
		print(("    %d %s (%s): %s"):format(id, tostring(name), what, state))
	end
	SoulGlowDebug(Show)
	MetaGlowDebug(Show)
	UrDebug(Show)
	if ns.FieryBrandIconDebug then
		ns.FieryBrandIconDebug(Show, print)
	end
	if ns.ConsumeMagicDebug then
		ns.ConsumeMagicDebug(Show, print)
	end
	local any = false
	for _, st in ipairs(guards) do
		if st.total > 0 then
			any = true
			local resting = st.pausedUntil and GetTime() < st.pausedUntil
			print(("  ERRORS in %s: %d, rested %d times%s; last: %s"):format(st.name, st.total, st.pauses,
				resting and " (resting now)" or "", st.err))
		end
	end
	if not any then
		print("  no errors caught since /reload")
	end
end

function ns.InitVengeance()
	InitFury()
	InitSouls()
	InitVoidfall()
	InitUrIcon()
	if ns.InitFieryBrandIcon then
		ns.InitFieryBrandIcon()
	end
	if ns.InitConsumeMagic then
		ns.InitConsumeMagic()
	end
	InitSoulGlows()
	InitGlowSnapshots()
	local events = CreateFrame("Frame")
	events:RegisterEvent("PLAYER_ENTERING_WORLD")
	events:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED")
	events:RegisterEvent("SPELLS_CHANGED")
	events:SetScript("OnEvent", Guard("setup", ns.ApplyVengeance))
end
