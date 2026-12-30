local ADDON_NAME, ns = ...

-- Brewmaster Monk: a Stagger bar, a Purifying Brew icon, a Celestial Brew / Celestial Infusion icon, a Shuffle tracker,
-- an energy bar, and glows on the action bar buttons for special situations and three ready cooldowns (never for the plain
-- rotation). Built from the
-- pieces of the other tank displays (Vengeance.lua, FieryBrand.lua, BoneShield.lua), for the 12.1.7 client.
--
-- What the client gives in combat, and how each part copes when it hides it:
--  * Stagger (UnitStagger, in health points) is hidden from addon code at times in instanced combat (EllesmereUI). Status
--    bars take the hidden value, so the bar fills by itself. "Is it moderate / heavy" is asked of the client too: an
--    invisible status bar whose range ends at the limit is full from the limit on and empty below it, and a frame that
--    clips its children is as wide as that bar's fill. What lies inside the clip (the yellow and the red copy of the bar,
--    the purify glow) is seen from the limit on. Those limits are parts of your maximum health, which the client does not
--    hide on 12.1.7 as far as we know; if it does, the last one read is used.
--  * The percent text needs a division, which a hidden value refuses. A curve can do it (Curve:Evaluate), but only from
--    12.2; on 12.1.7 the text shows the amount instead (AbbreviateNumbers takes hidden values) while Stagger is hidden.
--  * Purifying Brew: whether a recharge runs and whether the spell is on cooldown are not hidden, and with two charges
--    that gives the count (as on the Fiery Brand icon). The addon's own cast count (Tracker.lua) is not asked: other
--    casts shorten the recharge (Keg Smash, Tiger Palm), so that count runs late.
--  * Celestial Brew's or Celestial Infusion's buff and Shuffle are drawn by engine aura containers (BoneShield.lua says how).
--
-- What the limits and the glows go by: 12 Mythic+ keys at +23 and +24 by 12 of the best Brewmasters on Warcraft Logs, in
-- all 8 dungeons (read 2026-12-30, the first 6 to 10 minutes of each; all Master of Harmony with Celestial Infusion).
-- Their rotation, which nothing here points at: Tiger Palm right after Blackout Kick, then Breath of Fire or Blackout Kick,
-- then Keg Smash, then a plain Tiger Palm (the README has the numbers). What the glows are for is where they leave it, or
-- what they do not let go to waste:
--  * Empty Barrel (a brew can give it: Celestial and Fortifying Brew always do, the others about one time in five) makes
--    the next Keg Smash much stronger. With it up, Keg Smash goes before a ready Breath of Fire or Blackout Kick in about
--    half of the cases instead of 12% and 23%. 98% of the barrels were used.
--  * Purifying Brew: 86% of presses at Heavy Stagger, but at these keys Stagger is heavy most of the time, so a glow from
--    there on would be lit for 60% of the fight. From 150%, or from 100% with every charge in hand: 21% of the time and 54%
--    of their presses. Stagger is over 100% of maximum health for 40% of the time and over 200% for 8%.
--  * Celestial Infusion has two charges with these talents. They held both for 14% of the time, about 4 s at once.
--  * Black Ox Brew: with no Celestial charge left in 54 of 78 presses and a Purifying Brew charge spent in nearly all of
--    them (charges are not in the log: estimated). The glow waited for that at first; the user wants it whenever the brew is
--    ready (2026-12-30).
--  * Touch of Death: used by all 12.
--  * Invoke Niuzao: a two-minute cooldown, pressed about every 135 s. It glows while ready, also at the user's request, and so does
--    Leg Sweep.

local BREWMASTER_SPEC = 268
local PURIFYING_BREW = 119582
local CELESTIAL_BREW = 322507 -- the spell and its buff
local CELESTIAL_INFUSION = 1241059 -- the talent that takes its place, and its buff
local SHUFFLE = 215479 -- the buff
local BLACK_OX_BREW = 115399
local KEG_SMASH = 121253
local EMPTY_BARREL = 1265307 -- the buff
local TOUCH_OF_DEATH = 322109
local INVOKE_NIUZAO = 132578
local LEG_SWEEP = 119381
local ENERGY = Enum.PowerType.Energy or 3
local DEFAULT_ENERGY_MAX = 100
local POLL = 0.1 -- seconds between reads
local SYNC = 0.5 -- seconds between looks for the bar buttons
local REBUILD_DELAY = 0.5 -- seconds a changed look must stay put before an engine display is rebuilt
local GATE_WIDTH = 0.001 -- how far below a Stagger limit its gate starts to fill, as a part of maximum health
local CEIL_BIAS = 0.499 -- "%.0f" of the remaining time + this reads as whole seconds rounded up
local CURVE_SPAN = 600 -- seconds the countdown curve covers
local TIME_DECIMALS = 3 -- the engine's times show tenths below this many seconds
local TIME_LOW = 3 -- the Celestial buff's time turns red below this many
local PREVIEW_PERIOD = 2 -- seconds each preview state shows
local PREVIEW_STAGGER = { 18, 42, 74 } -- light, moderate, heavy (percent)
local PREVIEW_HEALTH = 1000000
local PREVIEW_ENERGY = 65
local FALLBACK_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"
local WARNING_MARK = "Interface\\DialogFrame\\UI-Dialog-Icon-AlertNew" -- as the Bone Shield warning
local BAR_TEXTURE = "Interface\\TargetingFrame\\UI-StatusBar"
local WHITE = "Interface\\Buttons\\WHITE8X8"
local COLOR_SPARE = { 0.35, 1, 0.35 } -- every charge in hand
local COLOR_LAST = { 1, 0.82, 0 } -- some
local COLOR_NONE = { 1, 0.2, 0.2 } -- none

local kit -- ns.VengeanceKit: helpers shared with Vengeance.lua (loaded first)
local errors = { label = "Brewmaster", store = "brewErrors", command = "brewdebug", guards = {} }
local ready = false

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v)
end

local function Show(v)
	if IsSecret(v) then
		return "hidden"
	end
	return tostring(v)
end

local function IsBrewmaster()
	if not ns.IsMonk() then
		return false
	end
	local getSpec = C_SpecializationInfo and C_SpecializationInfo.GetSpecialization or GetSpecialization
	local getInfo = C_SpecializationInfo and C_SpecializationInfo.GetSpecializationInfo or GetSpecializationInfo
	local index = getSpec and getSpec()
	if not index or not getInfo then
		return false
	end
	return getInfo(index) == BREWMASTER_SPEC
end

ns.IsBrewmaster = IsBrewmaster

local function Known(id)
	if IsPlayerSpell then
		local ok, known = pcall(IsPlayerSpell, id)
		return not ok or known ~= false
	end
	return true
end

local function ShowFor(enabled, combatOnly)
	if not enabled then
		return false
	end
	if ns.IsPreview() then
		return true
	end
	return IsBrewmaster() and (not combatOnly or ns.InCombat())
end

-- 0, 1, 2 in turn: the state the samples show while you place or style them.
local function PreviewPhase()
	return math.floor(GetTime() / PREVIEW_PERIOD) % 3
end

-- Stagger --------------------------------------------------------------------------------------------------------------

local lastMaxHealth -- the last maximum health that could be read

local function MaxHealth()
	local max = UnitHealthMax("player")
	if not IsSecret(max) and max ~= nil and max > 0 then
		lastMaxHealth = max
	end
	return lastMaxHealth
end

-- How much damage is staggered: a number, possibly hidden (only for status bars and the text).
local function ReadStagger()
	local amount = UnitStagger and UnitStagger("player")
	if IsSecret(amount) then
		return amount
	end
	return amount or 0
end

-- A percentage of maximum health as an amount, and how far below it a gate starts to fill.
local function Limit(max, percent)
	return max * percent / 100, math.max(1, max * GATE_WIDTH)
end

local function SetStaggerGate(gate, max, percent, amount)
	if not max then
		gate:SetMinMaxValues(0, 1)
		gate:SetValue(0) -- no maximum health read yet: closed
		return
	end
	local at, width = Limit(max, percent)
	gate:SetMinMaxValues(math.max(0, at - width), at)
	gate:SetValue(amount)
end

-- An invisible status bar over `area`, and a frame clipped to its fill: empty below the bar's range, all of `area` above.
local function MakeGate(parent)
	local gate = CreateFrame("StatusBar", nil, parent)
	gate:SetStatusBarTexture(WHITE)
	gate:SetStatusBarColor(0, 0, 0, 0)
	gate:SetMinMaxValues(0, 1)
	gate:SetValue(0)
	local clip = CreateFrame("Frame", nil, parent)
	clip:SetClipsChildren(true)
	clip:SetPoint("TOPLEFT", gate, "TOPLEFT")
	clip:SetPoint("BOTTOMRIGHT", gate:GetStatusBarTexture(), "BOTTOMRIGHT")
	return gate, clip
end

local stgFrame, stgBar, stgText, stgGlow, stgGlowAnim
local stgGlowBars = {}
local stgLevels = {} -- the moderate and the heavy copy of the bar: { bar, gate, line, at, color }
local percentCurve, percentCurveMax, percentRefused
local stgNote

-- Hidden Stagger as a percentage, through a curve; nil where the client refuses that (before 12.2), which is remembered.
local function HiddenPercent(amount, max)
	if percentRefused or not (C_CurveUtil and C_CurveUtil.CreateCurve and Enum.LuaCurveType) then
		return false
	end
	local ok, err = pcall(function()
		if percentCurveMax ~= max then
			local c = C_CurveUtil.CreateCurve()
			c:SetType(Enum.LuaCurveType.Linear)
			c:AddPoint(0, 0)
			c:AddPoint(max * 20, 2000)
			percentCurve, percentCurveMax = c, max
		end
		stgText:SetFormattedText("%.0f%%", percentCurve:Evaluate(amount))
	end)
	if not ok then
		percentRefused = tostring(err)
	end
	return ok
end

local function UpdateStaggerText(amount, max)
	if not ns.db.stgShowText then
		return
	end
	if not IsSecret(amount) then
		stgText:SetText(max and ("%d%%"):format(math.floor(amount / max * 100 + 0.5)) or "")
		stgNote = "percent"
	elseif max and HiddenPercent(amount, max) then
		stgNote = "percent, through a curve"
	elseif AbbreviateNumbers and pcall(function()
		stgText:SetText(AbbreviateNumbers(amount))
	end) then
		stgNote = "the amount (hidden, so no percent on this client)"
	else
		stgText:SetText("")
		stgNote = "nothing: the client hides the amount from the text too"
	end
end

local function UpdateStagger()
	if not stgFrame:IsShown() then
		return
	end
	local db = ns.db
	local max, amount = MaxHealth(), ReadStagger()
	if ns.IsPreview() then
		max = max or PREVIEW_HEALTH
		amount = max * PREVIEW_STAGGER[PreviewPhase() + 1] / 100
	end
	local full
	if max then
		full = max * db.stgMax / 100
	else
		full = UnitHealthMax("player") -- hidden, and never read: the bar still fills, over all of your health
	end
	stgBar:SetMinMaxValues(0, full)
	stgBar:SetValue(amount)
	for _, level in ipairs(stgLevels) do
		level.bar:SetMinMaxValues(0, full)
		level.bar:SetValue(amount)
		SetStaggerGate(level.gate, max, db[level.at], amount)
	end
	if max then
		local at, width = Limit(max, db.stgGlowAt)
		kit.SetGate(stgGlow, stgGlowAnim, stgGlowBars, db.stgGlow, at, amount, width)
	else
		stgGlow:Hide()
	end
	UpdateStaggerText(amount, max)
end

local function ApplyStagger()
	local db = ns.db
	stgFrame:SetSize(db.stgWidth, db.stgHeight)
	ns.PlaceFrame(stgFrame, "stgX", "stgY")
	stgBar:SetStatusBarColor(db.stgLightColor.r, db.stgLightColor.g, db.stgLightColor.b, 1)
	for _, level in ipairs(stgLevels) do
		local c = db[level.color]
		level.bar:SetStatusBarColor(c.r, c.g, c.b, 1)
		local part = db[level.at] / db.stgMax
		local x = (db.stgWidth - 2) * part
		level.line:ClearAllPoints()
		level.line:SetPoint("TOP", stgBar, "TOPLEFT", x, 0)
		level.line:SetPoint("BOTTOM", stgBar, "BOTTOMLEFT", x, 0)
		level.line:SetShown(db.stgLines and part < 1)
	end
	stgText:SetFont(ns.DEFAULT_FONT, math.max(8, math.floor(db.stgHeight * 0.7)), "OUTLINE")
	stgText:SetShown(db.stgShowText)
	stgFrame:EnableMouse(ns.unlocked)
	stgFrame.unlockBg:SetShown(ns.unlocked)
	stgFrame:SetShown(ShowFor(db.stgEnabled, db.stgCombatOnly))
	UpdateStagger()
end

-- A framed bar: the frame (dragged and sized), its dark back, and the status bar inside its 1 px edge.
local function MakeBar(name, xKey, yKey)
	local f = CreateFrame("Frame", name, UIParent)
	f:SetFrameStrata("MEDIUM")
	ns.MakeDraggable(f, xKey, yKey)
	local back = f:CreateTexture(nil, "BACKGROUND")
	back:SetAllPoints()
	back:SetColorTexture(0, 0, 0, 0.6)
	f.unlockBg = kit.UnlockBg(f)
	local bar = CreateFrame("StatusBar", nil, f)
	bar:SetPoint("TOPLEFT", 1, -1)
	bar:SetPoint("BOTTOMRIGHT", -1, 1)
	bar:SetStatusBarTexture(BAR_TEXTURE)
	bar:SetMinMaxValues(0, 1)
	bar:SetValue(0)
	return f, bar
end

-- Lines and text over a bar, clear of whatever else is drawn on it.
local function MakeOverlay(f, bar)
	local over = CreateFrame("Frame", nil, f)
	over:SetAllPoints()
	over:SetFrameLevel(bar:GetFrameLevel() + 8)
	local text = over:CreateFontString(nil, "OVERLAY")
	text:SetPoint("CENTER")
	text:SetFont(ns.DEFAULT_FONT, 14, "OUTLINE")
	return over, text
end

local function MakeLine(over)
	local line = over:CreateTexture(nil, "ARTWORK")
	line:SetColorTexture(1, 1, 1, 0.9)
	line:SetWidth(2)
	return line
end

local function InitStagger()
	stgFrame, stgBar = MakeBar("MonroTrackerStagger", "stgX", "stgY")
	local over
	over, stgText = MakeOverlay(stgFrame, stgBar)
	for i, keys in ipairs({ { at = "stgModerateAt", color = "stgModerateColor" }, { at = "stgHeavyAt", color = "stgHeavyColor" } }) do
		local gate, clip = MakeGate(stgFrame)
		gate:SetAllPoints(stgBar)
		clip:SetFrameLevel(stgBar:GetFrameLevel() + i * 2)
		-- The same bar again in this level's colour, exactly over the light one, seen only through the clip.
		local bar = CreateFrame("StatusBar", nil, clip)
		bar:SetAllPoints(stgBar)
		bar:SetStatusBarTexture(BAR_TEXTURE)
		bar:SetMinMaxValues(0, 1)
		bar:SetValue(0)
		keys.gate, keys.bar, keys.line = gate, bar, MakeLine(over)
		stgLevels[i] = keys
	end
	stgGlow, stgGlowAnim = kit.MakeGateGlow(stgFrame, stgGlowBars, 1, 0.15, 0.1)
end

-- Charges and cooldowns ------------------------------------------------------------------------------------------------

-- How many charges of `id` are in hand: count (nil = unknown), max, how it was told, and the timer that runs until the
-- next one ("charge", "cooldown" or nil). A spell without charges counts as one that has 1.
local function ReadCharges(id)
	local info = C_Spell.GetSpellCharges and C_Spell.GetSpellCharges(id)
	local running = kit.CooldownReading(id) -- true, false, "gcd", or something hidden
	if not info then
		if running == true then
			return 0, 1, "on cooldown", "cooldown"
		elseif running == false or running == "gcd" then
			return 1, 1, "ready"
		end
		return nil, 1, "cooldown hidden"
	end
	local memory = ns.db.cooldownMemory
	local max = info.maxCharges
	if IsSecret(max) or max == nil then
		max = memory and memory["charges:" .. id] or (id == PURIFYING_BREW and 2 or 1)
	elseif memory then
		memory["charges:" .. id] = max
	end
	local count = info.currentCharges
	if not IsSecret(count) and count ~= nil then
		return count, max, "read", count < max and "charge" or nil
	end
	local recharging = info.isActive
	if IsSecret(recharging) or recharging == nil then
		return nil, max, "hidden (recharge state too)"
	end
	if not recharging then
		if max == 1 and running == true then
			return 0, max, "on cooldown, no recharge", "cooldown"
		end
		return max, max, "no recharge running"
	end
	if max == 1 then
		return 0, max, "recharging", "charge"
	elseif running == true then
		return 0, max, "spell on cooldown", "charge"
	elseif running == false or running == "gcd" then
		return max - 1, max, max > 2 and "recharging (at least 1)" or "recharging", "charge"
	end
	return nil, max, "recharging, spell cooldown hidden", "charge"
end

-- The running timer: start and length as plain numbers, or nil and the client's own timer object.
local function ReadTimer(id, which)
	local start, length, rate
	if which == "charge" then
		local info = C_Spell.GetSpellCharges(id)
		if info then
			start, length, rate = info.cooldownStartTime, info.cooldownDuration, info.chargeModRate
		end
	else
		local info = C_Spell.GetSpellCooldown(id)
		if info then
			start, length, rate = info.startTime, info.duration, info.modRate
		end
	end
	if not IsSecret(start) and not IsSecret(length) and start ~= nil and length ~= nil and length > 0 then
		if not IsSecret(rate) and rate ~= nil and rate > 0 then
			length = length / rate
		end
		return start, length
	end
	local get = which == "charge" and C_Spell.GetSpellChargeDuration or which == "cooldown" and C_Spell.GetSpellCooldownDuration
	return nil, nil, get and get(id) or nil
end

-- remaining seconds -> remaining + CEIL_BIAS, so "%.0f" shows whole seconds rounded up.
local timeCurve, timeCurveNote
local function TimeCurve()
	if timeCurve or timeCurveNote then
		return timeCurve
	end
	if not (C_CurveUtil and C_CurveUtil.CreateCurve and Enum.LuaCurveType) then
		timeCurveNote = "no curve API"
		return nil
	end
	local ok, c = pcall(function()
		local made = C_CurveUtil.CreateCurve()
		made:SetType(Enum.LuaCurveType.Linear)
		made:AddPoint(0, CEIL_BIAS)
		made:AddPoint(CURVE_SPAN, CURVE_SPAN + CEIL_BIAS)
		return made
	end)
	if ok then
		timeCurve = c
	else
		timeCurveNote = tostring(c)
	end
	return timeCurve
end

-- Engine displays ------------------------------------------------------------------------------------------------------

-- A buff of yours drawn by the engine over `frame`, so it works while addon code cannot see it. `opts`:
--   key       a name for the slot
--   ids       the buff's spell IDs
--   look      returns the look now: { icon, swipe, timer, timerSize, low, glow, glowStyle, glowColor, glowLook }, or for
--             the "REFRESH" message above the icon: { message = font size, low = seconds }
--   level     how far above `frame` it is drawn (default 3)
-- Everything in the look is baked in while the engine makes its button, so another look needs another container; those
-- are only made out of combat (but for the first one) and kept for reuse.
local function NewEngine(frame, opts)
	local engine = { frame = frame, opts = opts, built = {} }
	engine.parent = CreateFrame("Frame", nil, frame)
	engine.parent:SetAllPoints()
	engine.level = frame:GetFrameLevel() + (opts.level or 3)
	engine.parent:SetFrameLevel(engine.level)
	return engine
end

local function LookSignature(look)
	local c, l = look.glowColor or {}, look.glowLook or {}
	local parts = {}
	for i, v in ipairs({ look.icon and 1 or 0, look.swipe and 1 or 0, look.timer and 1 or 0, look.timerSize or 0, look.low or 0,
		look.glow and 1 or 0, look.glow and look.glowStyle or "-", look.glow and c.r or 0, look.glow and c.g or 0,
		look.glow and c.b or 0, look.glow and l.scale or 0, look.glow and l.bright or 0,
		look.glow and ns.db.glowSoulThick or 0, look.message or 0 }) do
		parts[i] = tostring(v)
	end
	return table.concat(parts, "|")
end

-- The "REFRESH" message, as on the Bone Shield tracker: the button's time text goes through a formatter that prints the
-- message under `look.low` seconds left and nothing from there on, so the client compares the hidden time.
local function InitMessage(entry, button, look)
	local formatter = ns.RefreshFormatter and ns.RefreshFormatter(look.low)
	if not formatter then
		entry.note = "the client has no number rule formatter, or refused the message rule"
		return
	end
	local text = button:CreateFontString(nil, "OVERLAY")
	text:SetFont(ns.DEFAULT_FONT, look.message, "THICKOUTLINE") -- before the engine writes into it
	text:SetTextColor(1, 0.15, 0.15)
	text:SetPoint("BOTTOM", button, "TOP", 0, 4)
	local cooldown = CreateFrame("Cooldown", nil, button, "CooldownFrameTemplate") -- only the time source: it draws nothing
	cooldown:SetAllPoints(button)
	cooldown:SetHideCountdownNumbers(true)
	cooldown:SetAlpha(0)
	button:SetDurationCooldown(cooldown)
	local opts = { textFormatter = formatter }
	if C_DurationUtil and C_DurationUtil.CreateDurationTextBinding then
		local binding = C_DurationUtil.CreateDurationTextBinding()
		binding:SetFormatter(formatter)
		binding:SetUpdateInterval(0.1)
		opts = { binding = binding }
	end
	button:SetDurationText(text, opts)
end

-- Runs once per engine button, in the only window where the client lets addon code touch it.
local function InitEngineButton(frame, entry, button, look)
	entry.button = button
	button:SetAllPoints(frame)
	pcall(button.SetMouseClickEnabled, button, false) -- a display only: it must not swallow clicks meant for the world
	pcall(button.SetMouseMotionEnabled, button, false)
	if look.message then
		InitMessage(entry, button, look)
		return
	end
	local tex = button:CreateTexture(nil, "ARTWORK")
	if look.icon then
		tex:SetAllPoints(button)
		tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	else -- our own icon is drawn under the button, so the engine's stays invisible
		tex:SetPoint("CENTER")
		tex:SetSize(1, 1)
		tex:SetAlpha(0)
	end
	button:SetIcon(tex)

	-- The cooldown is the button's duration source, so the time text needs it even with the swipe off.
	local cooldown = CreateFrame("Cooldown", nil, button, "CooldownFrameTemplate")
	cooldown:SetAllPoints(button)
	cooldown:SetReverse(true)
	cooldown:SetDrawEdge(false)
	cooldown:SetHideCountdownNumbers(true)
	if cooldown.SetDrawSwipe then
		cooldown:SetDrawSwipe(look.swipe and true or false)
	end
	button:SetDurationCooldown(cooldown)

	if look.glow then
		local visual = kit.GlowVisual(button, frame)
		visual:SetFrameLevel(cooldown:GetFrameLevel() + 2)
		kit.StyleVisual(visual, frame, look.glowStyle, look.glowColor, look.glowLook)
		kit.HandOverGroups(entry, button, kit.VisualGroups(visual, look.glowStyle, look.glowLook))
	end
	if look.timer then
		local carrier = CreateFrame("Frame", nil, button)
		carrier:SetAllPoints(button)
		carrier:SetFrameLevel(cooldown:GetFrameLevel() + 5)
		carrier:EnableMouse(false)
		local timer = carrier:CreateFontString(nil, "OVERLAY")
		timer:SetFont(ns.DEFAULT_FONT, look.timerSize, "THICKOUTLINE") -- before the engine writes into it
		timer:SetPoint("CENTER", button, "CENTER", 0, 0)
		if not (ns.RegisterTimerText and ns.RegisterTimerText(button, timer, TIME_DECIMALS, look.low)) then
			entry.note = "time text refused"
		end
	end
end

local function BuildEngine(engine, look, signature)
	if not C_AddOns.IsAddOnLoaded("Blizzard_AuraContainer") then
		C_AddOns.LoadAddOn("Blizzard_AuraContainer")
	end
	local entry = { signature = signature }
	local ids = {}
	for _, id in ipairs(engine.opts.ids) do
		ids[id] = true
	end
	local ok, err = pcall(function()
		local container = CreateFrame("AuraContainer", nil, engine.parent, "CustomAuraContainerTemplate")
		container:SetPoint("CENTER", engine.frame, "CENTER", 0, 0)
		container:SetSize(1, 1)
		container:AddAuraSlot(engine.opts.key, "HELPFUL", {
			candidateFilters = { includeSpellIDs = ids },
			initializeFrame = function(button)
				entry.inits = (entry.inits or 0) + 1
				local okInit, errInit = pcall(InitEngineButton, engine.frame, entry, button, look)
				if not okInit then
					entry.note = tostring(errInit)
				end
			end,
		})
		container:SetUnit("player")
		container:UpdateAllAuras()
		container:SetFrameLevel(engine.level)
		entry.container = container
	end)
	if not ok then
		engine.problem = tostring(err)
		return nil
	end
	engine.problem = nil
	return entry
end

-- Shows or hides a container only when that changes (the client may refuse it in combat; it is tried again on the next
-- apply).
local function ShowContainer(entry, on)
	if entry.shownState ~= on and pcall(entry.container.SetShown, entry.container, on) then
		entry.shownState = on
	end
end

local function ActivateEngine(engine, look, signature)
	local entry = engine.built[signature]
	if not entry then
		entry = BuildEngine(engine, look, signature)
		if not entry then
			return
		end
		engine.built[signature] = entry
	end
	if engine.active and engine.active ~= entry then
		ShowContainer(engine.active, false)
	end
	engine.active = entry
	ShowContainer(entry, not ns.IsPreview())
end

-- A copy of the look: the client may make its button later, after another change.
local function CopyLook(look)
	local copy = {}
	for k, v in pairs(look) do
		copy[k] = v
	end
	local c = look.glowColor
	copy.glowColor = c and { r = c.r, g = c.g, b = c.b }
	return copy
end

local function ApplyEngine(engine)
	local look = engine.opts.look()
	local signature = LookSignature(look)
	if not engine.active then
		ActivateEngine(engine, CopyLook(look), signature)
	elseif engine.active.signature ~= signature and engine.pending ~= signature and not InCombatLockdown() then
		-- Out of combat only: a look changed in combat is built when combat ends (every setting is applied again then).
		engine.pending = signature
		C_Timer.After(REBUILD_DELAY, function()
			engine.pending = nil
			local now = engine.opts.look()
			if engine.frame:IsShown() and LookSignature(now) == signature and not InCombatLockdown() then
				ActivateEngine(engine, CopyLook(now), signature)
			end
		end)
	end
	if engine.active then
		ShowContainer(engine.active, not ns.IsPreview())
	end
end

-- Icons ----------------------------------------------------------------------------------------------------------------

-- The frame of an icon display. `prefix` names its settings: prefix .. "X", "Y", "Size", "Enabled", "CombatOnly".
local function MakeIconFrame(name, prefix)
	local f = CreateFrame("Frame", name, UIParent)
	f:SetFrameStrata("MEDIUM")
	ns.MakeDraggable(f, prefix .. "X", prefix .. "Y")
	f.prefix = prefix
	f.unlockBg = kit.UnlockBg(f)
	return f
end

-- Sizes, places, shows and hides an icon frame only when that changes, and catches a refusal (it can hold an engine
-- container, which the client guards in combat); "only in combat" is its alpha. Returns whether it is shown at all.
local function ApplyIconFrame(f, available)
	local db, p = ns.db, f.prefix
	local size, x, y = db[p .. "Size"], db[p .. "X"], db[p .. "Y"]
	if f.lastSize ~= size and pcall(f.SetSize, f, size, size) then
		f.lastSize = size
	end
	if (f.lastX ~= x or f.lastY ~= y) and pcall(ns.PlaceFrame, f, p .. "X", p .. "Y") then
		f.lastX, f.lastY = x, y
	end
	f:EnableMouse(ns.unlocked)
	f.unlockBg:SetShown(ns.unlocked)
	local on = ShowFor(db[p .. "Enabled"], false) and (ns.IsPreview() or available) and true or false
	if f:IsShown() ~= on then
		pcall(f.SetShown, f, on)
	end
	f:SetAlpha(ShowFor(db[p .. "Enabled"], db[p .. "CombatOnly"]) and 1 or 0)
	return on
end

-- A brew's icon: its texture, the recharge swipe, the charges (bottom right) and the seconds until the next one, whose
-- place is `timePoint` ("CENTER" or "TOPLEFT").
local function MakeBrewIcon(name, prefix, timePoint)
	local f = MakeIconFrame(name, prefix)
	f.icon = f:CreateTexture(nil, "ARTWORK")
	f.icon:SetAllPoints()
	f.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	f.recharge = CreateFrame("Cooldown", nil, f, "CooldownFrameTemplate")
	f.recharge:SetAllPoints()
	f.recharge:SetDrawEdge(true)
	f.recharge:SetHideCountdownNumbers(true)
	f.recharge:SetFrameLevel(f:GetFrameLevel() + 1)
	-- Over every glow and everything the engine draws.
	local carrier = CreateFrame("Frame", nil, f)
	carrier:SetAllPoints()
	carrier:SetFrameLevel(f:GetFrameLevel() + 20)
	f.count = carrier:CreateFontString(nil, "OVERLAY")
	f.count:SetFont(ns.DEFAULT_FONT, 20, "THICKOUTLINE")
	f.count:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -2, 2)
	f.time = carrier:CreateFontString(nil, "OVERLAY")
	f.time:SetFont(ns.DEFAULT_FONT, 16, "OUTLINE")
	if timePoint == "CENTER" then
		f.time:SetPoint("CENTER")
	else
		f.time:SetPoint("TOPLEFT", f, "TOPLEFT", 3, -3)
	end
	f.last = {} -- the last reading, for /mtr brewdebug
	f.swipeDirty = true
	return f
end

local function StyleBrewIcon(f, id)
	local db, p = ns.db, f.prefix
	f.icon:SetTexture(C_Spell.GetSpellTexture(id) or FALLBACK_ICON)
	f.time:SetFont(ns.DEFAULT_FONT, db[p .. "RechargeFontSize"], "OUTLINE")
	f.recharge:SetDrawSwipe(db[p .. "Swipe"] and true or false)
	f.swipeDirty = true
end

local function ClearTimer(f)
	f.recharge:Clear()
	f.time:SetText("")
end

local function ShowTimer(f, id, which)
	local db, p = ns.db, f.prefix
	local start, length, object = ReadTimer(id, which)
	local source = start and "from plain numbers" or object and "from the client's timer" or "not shown: no timer object"
	if source ~= f.last.timer then
		f.swipeDirty = true -- the swipe is set again from the other source
		f.last.timer = source
	end
	if not start and not object then
		ClearTimer(f)
		return
	end
	if not db[p .. "Swipe"] then
		f.recharge:Clear()
	elseif f.swipeDirty then
		if start then
			f.recharge:SetCooldown(start, length)
		else
			f.recharge:SetCooldownFromDurationObject(object)
		end
		f.swipeDirty = false
	end
	if not db[p .. "ShowRecharge"] then
		f.time:SetText("")
	elseif start then
		local left = start + length - GetTime()
		f.time:SetText(left > 0 and ("%d"):format(math.ceil(left)) or "")
	else
		local c = TimeCurve()
		if c then
			f.time:SetFormattedText("%.0f", object:EvaluateRemainingDuration(c))
		else
			f.time:SetText("")
		end
	end
end

-- The icon with nothing in hand: red, grey or as it is (prefix .. "EmptyLook"), and a swipe that lets that show.
local function SetEmpty(f, empty)
	local tint = empty and ns.EMPTY_TINTS and ns.EMPTY_TINTS[ns.db[f.prefix .. "EmptyLook"]]
	f.icon:SetDesaturated(tint and true or false)
	if tint then
		f.icon:SetVertexColor(tint[1], tint[2], tint[3])
	else
		f.icon:SetVertexColor(1, 1, 1)
	end
	f.recharge:SetSwipeColor(0, 0, 0, empty and (tint and 0.45 or 0.75) or 0.35)
end

local function SetCount(f, count, max)
	if count == nil or max <= 1 then
		f.count:Hide()
		return
	end
	local c = count <= 0 and COLOR_NONE or count >= max and COLOR_SPARE or COLOR_LAST
	f.count:SetText(count)
	f.count:SetTextColor(c[1], c[2], c[3])
	f.count:Show()
end

-- Shows a reading of ReadCharges on the icon.
local function FeedBrewIcon(f, id, count, max, how, which)
	local last = f.last
	if count ~= last.count or which ~= last.which or id ~= last.id then
		f.swipeDirty = true
	end
	if count == 0 and last.count ~= 0 then
		last.zeroBy = last.zeroBy or {}
		last.zeroBy[how] = (last.zeroBy[how] or 0) + 1
	end
	last.id, last.count, last.max, last.how, last.which = id, count, max, how, which
	SetCount(f, count, max)
	SetEmpty(f, count == 0)
	if which then
		ShowTimer(f, id, which)
	else
		ClearTimer(f)
		last.timer = "none running"
	end
end

-- Purifying Brew ------------------------------------------------------------------------------------------------------

local pbFrame

-- While you place or style the icon: both charges with the glow, one with the next coming, none.
local function PreviewPurify()
	local count = 2 - PreviewPhase()
	SetCount(pbFrame, count, 2)
	SetEmpty(pbFrame, count == 0)
	pbFrame.recharge:Clear()
	pbFrame.time:SetText(count < 2 and ns.db.pbShowRecharge and "9" or "")
end

local function FeedPurify()
	if not pbFrame:IsShown() then
		return
	end
	if ns.IsPreview() then
		PreviewPurify()
	else
		FeedBrewIcon(pbFrame, PURIFYING_BREW, ReadCharges(PURIFYING_BREW))
	end
end

local function ApplyPurify()
	if ApplyIconFrame(pbFrame, Known(PURIFYING_BREW)) then
		StyleBrewIcon(pbFrame, PURIFYING_BREW)
		pbFrame.count:SetFont(ns.DEFAULT_FONT, ns.db.pbCountFontSize, "THICKOUTLINE")
		FeedPurify()
	end
end

local function InitPurify()
	pbFrame = MakeBrewIcon("MonroTrackerPurifyingBrew", "pb", "CENTER")
end

-- Celestial Brew / Celestial Infusion ----------------------------------------------------------------------------------

local cbFrame, cbEngine, cbPreview, cbPreviewTime, cbPreviewGlow

-- The one you have talented, or nil.
local function CelestialSpell()
	if Known(CELESTIAL_INFUSION) then
		return CELESTIAL_INFUSION
	end
	return Known(CELESTIAL_BREW) and CELESTIAL_BREW or nil
end

local function CelestialGlowLook()
	return { scale = ns.db.cbGlowScale, bright = ns.db.cbGlowBright }
end

local function CelestialLook()
	local db = ns.db
	return { icon = false, swipe = false, timer = db.cbShowTimer, timerSize = db.cbTimerFontSize, low = TIME_LOW, glow = db.cbGlow,
		glowStyle = db.cbGlowStyle, glowColor = db.cbGlowColor, glowLook = CelestialGlowLook() }
end

-- The gold glow while every charge is in hand, as the bar button's (in combat only: there it is a reminder).
local function SetReadyGlow(on)
	cbFrame.last.glowOn = on
	if ns.SetOwnerGlow then
		ns.SetOwnerGlow(cbFrame, on)
	end
end

-- Ready (the gold glow), the buff up while the cooldown runs, and only the cooldown.
local function PreviewCelestial()
	local db = ns.db
	local phase = PreviewPhase()
	SetCount(cbFrame, nil, 1)
	SetEmpty(cbFrame, phase > 0)
	cbFrame.recharge:Clear()
	cbFrame.time:SetText(phase > 0 and db.cbShowRecharge and "34" or "")
	cbPreviewTime:SetShown(phase == 1 and db.cbShowTimer)
	cbPreviewGlow:SetShown(phase == 1 and db.cbGlow)
	SetReadyGlow(phase == 0 and db.cbReadyGlow)
end

local function FeedCelestial()
	if not cbFrame:IsShown() then
		return
	end
	if ns.IsPreview() then
		PreviewCelestial()
		return
	end
	local id = CelestialSpell()
	if not id then
		return
	end
	local count, max, how, which = ReadCharges(id)
	FeedBrewIcon(cbFrame, id, count, max, how, which)
	SetReadyGlow(ns.db.cbReadyGlow and count ~= nil and count >= max and ns.InCombat())
end

local function ApplyCelestial()
	local db = ns.db
	local id = CelestialSpell()
	local on = ApplyIconFrame(cbFrame, id ~= nil)
	if not on then
		SetReadyGlow(false)
		return
	end
	StyleBrewIcon(cbFrame, id or CELESTIAL_BREW)
	cbPreview:SetShown(ns.IsPreview())
	cbPreviewTime:SetFont(ns.DEFAULT_FONT, db.cbTimerFontSize, "THICKOUTLINE")
	if ns.IsPreview() and db.cbGlow then
		kit.StyleVisual(cbPreviewGlow, cbFrame, db.cbGlowStyle, db.cbGlowColor, CelestialGlowLook())
	end
	ApplyEngine(cbEngine)
	FeedCelestial()
end

local function InitCelestial()
	cbFrame = MakeBrewIcon("MonroTrackerCelestialBrew", "cb", "TOPLEFT")
	cbEngine = NewEngine(cbFrame, { key = "celestialbrew", ids = { CELESTIAL_BREW, CELESTIAL_INFUSION }, look = CelestialLook })
	-- What the engine would draw, while you place or style the icon.
	cbPreview = CreateFrame("Frame", nil, cbFrame)
	cbPreview:SetAllPoints()
	cbPreview:SetFrameLevel(cbFrame:GetFrameLevel() + 6)
	cbPreview:Hide()
	cbPreviewGlow = kit.GlowVisual(cbPreview, cbFrame)
	cbPreviewGlow:SetFrameLevel(cbPreview:GetFrameLevel() + 1)
	local carrier = CreateFrame("Frame", nil, cbPreview)
	carrier:SetAllPoints()
	carrier:SetFrameLevel(cbPreview:GetFrameLevel() + 3)
	cbPreviewTime = carrier:CreateFontString(nil, "OVERLAY")
	cbPreviewTime:SetFont(ns.DEFAULT_FONT, 22, "THICKOUTLINE")
	cbPreviewTime:SetPoint("CENTER")
	cbPreviewTime:SetText("6")
end

-- Glows on the action bars (and around the Purifying Brew icon) --------------------------------------------------------
--
-- Only for special situations, never for the next button of the rotation (see the notes on top):
--  * Purifying Brew: Stagger is very high and a charge is in hand. Stagger can be hidden, so that half is a gate (see the
--    notes on top); the other half, like the three below, is plain Lua.
--  * Celestial Brew / Celestial Infusion: every charge is in hand, so the next one goes to waste.
--  * Black Ox Brew, Invoke Niuzao and Leg Sweep: ready. The plain "it is ready" glows here, at the user's request.
--  * Touch of Death: ready, and the client says it can be used on your target.
--  * Keg Smash: while Empty Barrel is on you. Addons cannot see that buff in combat, so the engine draws this one: the glow
--    lies inside an aura container's button on the bar button (as Untethered Rage's in Vengeance.lua).

local glows = {} -- the icon or a bar button -> { holder, gate, clip, visual, rule, kind }

-- The rules' `state` returns true (glow), a number (glow from that Stagger percentage on), or nil, and why.
local function PurifyState()
	local db = ns.db
	local count, max = ReadCharges(PURIFYING_BREW)
	if count == nil then
		return nil, "charges unknown"
	elseif count <= 0 then
		return nil, "no charge"
	elseif count >= max and max > 1 then
		return math.min(db.pbGlowAt, db.pbGlowFullAt), "every charge in hand"
	end
	return db.pbGlowAt, "a charge in hand"
end

local function Ready(id)
	local count, _, how = ReadCharges(id)
	if count == nil then
		return nil, how
	end
	return count > 0, how
end

local function CelestialState()
	local id = CelestialSpell()
	if not id then
		return nil, "not talented"
	end
	local count, max, how = ReadCharges(id)
	if count == nil then
		return nil, how
	elseif count < max then
		return nil, ("%d of %d charges"):format(count, max)
	end
	return true, "every charge in hand"
end

-- Touch of Death works on a creature with less health than you or under 15%, and both healths are hidden in combat. The
-- client's own usable check knows. Whether that check really looks at the target is itself checked first: it must have
-- said no at least once, and never yes without a target. Otherwise this glow would be lit whenever the spell is ready.
local touchSaidNo, touchBlind = false, false

local function TouchState()
	if not Known(TOUCH_OF_DEATH) then
		return nil, "not known"
	end
	local up, how = Ready(TOUCH_OF_DEATH)
	if not up then
		return nil, how
	end
	local ok, usable = pcall(C_Spell.IsSpellUsable, TOUCH_OF_DEATH)
	if not ok or IsSecret(usable) then
		return nil, "the client hides whether it can be used"
	end
	usable = usable and true or false
	local target = UnitExists("target")
	if IsSecret(target) then
		target = true
	end
	if not usable then
		touchSaidNo = true
	elseif not target then
		touchBlind = true
	end
	if touchBlind then
		return nil, "the client's usable check ignores the target"
	elseif not touchSaidNo then
		return nil, "the client's usable check has not said no yet"
	end
	return usable and target or nil, usable and "your target can be killed with it" or "not on this target"
end

-- A plain "it is ready": for the cooldowns the user wants to see the moment they are back.
local function WhenReady(id)
	return function()
		if not Known(id) then
			return nil, "not known"
		end
		local up, how = Ready(id)
		return up or nil, how
	end
end

-- `key` names the settings: key (on/off, but for Purifying Brew's), key .. "Style", key .. "Color". A rule has a `state`,
-- or an `aura`: then the engine shows the glow while that buff is on you.
local GLOW_RULES = {
	{ key = "pbGlow", name = "Purifying Brew", spells = { PURIFYING_BREW }, state = PurifyState },
	{ key = "hlBarrel", name = "Keg Smash (Empty Barrel)", spells = { KEG_SMASH }, aura = EMPTY_BARREL },
	{ key = "hlCelestial", name = "Celestial Brew", spells = { CELESTIAL_BREW, CELESTIAL_INFUSION }, state = CelestialState },
	{ key = "hlOx", name = "Black Ox Brew", spells = { BLACK_OX_BREW }, state = WhenReady(BLACK_OX_BREW) },
	{ key = "hlTouch", name = "Touch of Death", spells = { TOUCH_OF_DEATH }, state = TouchState },
	{ key = "hlNiuzao", name = "Invoke Niuzao", spells = { INVOKE_NIUZAO }, state = WhenReady(INVOKE_NIUZAO) },
	{ key = "hlSweep", name = "Leg Sweep", spells = { LEG_SWEEP }, state = WhenReady(LEG_SWEEP) },
}
local PURIFY_RULE = GLOW_RULES[1]

local function RuleOnBars(rule)
	local db = ns.db
	if rule == PURIFY_RULE then
		return db.pbGlow and db.pbGlowBars
	end
	return db.hlEnabled and db[rule.key]
end

local function RuleLook(rule)
	local p = rule == PURIFY_RULE and "pbGlow" or "hlGlow"
	return { scale = ns.db[p .. "Scale"], bright = ns.db[p .. "Bright"] }
end

-- The glow around `owner`. `holder` is the switch for the part Lua knows; the clip is the Stagger gate, open for the rest.
local function GlowEntry(owner)
	local entry = glows[owner]
	if not entry then
		entry = {}
		entry.holder = CreateFrame("Frame", nil, owner)
		entry.holder:SetAllPoints(owner)
		entry.holder:SetFrameLevel(owner:GetFrameLevel() + 12)
		entry.holder:Hide()
		entry.gate, entry.clip = MakeGate(entry.holder)
		entry.visual = kit.GlowVisual(entry.clip, owner)
		glows[owner] = entry
	end
	return entry
end

local function StyleGlow(entry, owner)
	local db, rule = ns.db, entry.rule
	local look = RuleLook(rule)
	local m = kit.GlowMargin(owner, look)
	if entry.margin ~= m then
		entry.gate:ClearAllPoints()
		entry.gate:SetPoint("TOPLEFT", owner, "TOPLEFT", -m, m)
		entry.gate:SetPoint("BOTTOMRIGHT", owner, "BOTTOMRIGHT", m, -m)
		entry.margin = m
	end
	kit.StyleVisual(entry.visual, owner, db[rule.key .. "Style"], db[rule.key .. "Color"], look)
end

-- The engine's glow on a bar button, for a rule with an `aura`. Built out of combat only. Its frame is never hidden, only
-- made transparent: in combat the client may refuse to show or hide what engine content hangs from.
local function SyncAuraGlow(entry, owner)
	local rule = entry.rule
	if not entry.engine then
		if InCombatLockdown() then
			return
		end
		entry.auraFrame = CreateFrame("Frame", nil, owner)
		entry.auraFrame:SetAllPoints(owner)
		entry.auraFrame:SetFrameLevel(owner:GetFrameLevel() + 12)
		entry.auraFrame:SetAlpha(0)
		entry.engine = NewEngine(entry.auraFrame, { key = rule.key, ids = { rule.aura }, look = function()
			local db = ns.db
			return { icon = false, swipe = false, timer = false, glow = true, glowStyle = db[rule.key .. "Style"],
				glowColor = db[rule.key .. "Color"], glowLook = RuleLook(rule) }
		end })
	end
	if entry.engine.active or not InCombatLockdown() then
		ApplyEngine(entry.engine)
	end
end

-- Gives the glows to the icon and to the bar buttons that hold the spells, and takes them from the rest.
local function SyncGlows()
	local wanted = {}
	if IsBrewmaster() or ns.IsPreview() then
		if ns.ButtonsHoldingSpell then
			for _, rule in ipairs(GLOW_RULES) do
				if RuleOnBars(rule) then
					for _, button in ipairs(ns.ButtonsHoldingSpell(kit.BarSpells(rule.spells))) do
						wanted[button] = rule
					end
				end
			end
		end
		if ns.db.pbGlow and ns.db.pbGlowIcon and pbFrame and pbFrame:IsShown() then
			wanted[pbFrame] = PURIFY_RULE
		end
	end
	for owner, entry in pairs(glows) do
		if not wanted[owner] and entry.rule then
			entry.rule = nil
			entry.holder:Hide()
			if entry.auraFrame then
				entry.auraFrame:SetAlpha(0)
			end
		end
	end
	for owner, rule in pairs(wanted) do
		local entry = GlowEntry(owner)
		entry.rule = rule
		StyleGlow(entry, owner)
		if rule.aura then
			SyncAuraGlow(entry, owner)
		end
	end
end

local function FeedGlows()
	local previewing = ns.IsPreview()
	local amount, max = ReadStagger(), MaxHealth()
	local idle = ns.db.hlCombatOnly and not ns.InCombat()
	for _, rule in ipairs(GLOW_RULES) do
		if previewing then
			rule.now, rule.why = true, "preview"
		elseif idle and rule ~= PURIFY_RULE then
			rule.now, rule.why = nil, "out of combat"
		elseif rule.aura then
			rule.now, rule.why = nil, "drawn by the engine while the buff is on you"
		else
			rule.now, rule.why = rule.state()
		end
	end
	for owner, entry in pairs(glows) do
		local now = entry.rule and entry.rule.now
		if type(now) == "number" then
			SetStaggerGate(entry.gate, max, now, amount)
		elseif now then
			entry.gate:SetMinMaxValues(0, 1)
			entry.gate:SetValue(1)
			now = not previewing or owner ~= pbFrame or PreviewPhase() == 0
		end
		entry.holder:SetShown(now and true or false)
		if entry.auraFrame then
			entry.auraFrame:SetAlpha(entry.rule and entry.rule.aura and not previewing and not idle and 1 or 0)
		end
	end
end

local function ApplyGlows()
	SyncGlows()
	FeedGlows()
end

-- Shuffle --------------------------------------------------------------------------------------------------------------

local shFrame, shEngine, shMessage, shWarning, shWarningIcon, shWarningMark
local shPreview, shPreviewIcon, shPreviewTime, shPreviewMessage

local function ShuffleLook()
	local db = ns.db
	return { icon = true, swipe = db.shSwipe, timer = db.shShowTimer, timerSize = db.shTimerFontSize, low = db.shLowSeconds }
end

local function MessageLook()
	return { message = ns.db.shLowFontSize, low = ns.db.shLowSeconds }
end

local function ApplyShuffle()
	local db = ns.db
	if not ApplyIconFrame(shFrame, true) then
		return
	end
	local previewing = ns.IsPreview()
	local texture = C_Spell.GetSpellTexture(SHUFFLE) or FALLBACK_ICON
	shPreviewIcon:SetTexture(texture)
	shPreviewTime:SetFont(ns.DEFAULT_FONT, db.shTimerFontSize, "THICKOUTLINE")
	shPreviewTime:SetShown(db.shShowTimer)
	shPreview:SetShown(previewing)
	ApplyEngine(shEngine)
	local message = db.shLowWarn and db.shLowSeconds > 0
	shPreviewMessage:SetFont(ns.DEFAULT_FONT, db.shLowFontSize, "THICKOUTLINE")
	shPreviewMessage:SetShown(message)
	if message then
		ApplyEngine(shMessage)
	end
	-- In combat only: that part is ours (the alpha), what the text says is the engine's.
	shMessage.parent:SetAlpha(message and ns.InCombat() and not previewing and 1 or 0)
	-- As on the Bone Shield tracker: our own icon under the engine's one, which covers it exactly while the buff is up.
	-- Only with a live engine display on top of it: without one nothing would ever cover the warning.
	shWarningIcon:SetTexture(texture)
	shWarningMark:SetSize(db.shSize * 0.6, db.shSize * 0.6)
	shWarning:SetShown(db.shWarnMissing and ns.InCombat() and not previewing and shEngine.active ~= nil)
end

local function InitShuffle()
	shFrame = MakeIconFrame("MonroTrackerShuffle", "sh")
	shWarning = CreateFrame("Frame", nil, shFrame)
	shWarning:SetAllPoints()
	shWarning:SetFrameLevel(shFrame:GetFrameLevel() + 1)
	shWarning:Hide()
	shWarningIcon = shWarning:CreateTexture(nil, "ARTWORK")
	shWarningIcon:SetAllPoints()
	shWarningIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	shWarningIcon:SetDesaturated(true)
	shWarningIcon:SetVertexColor(1, 0.25, 0.25)
	shWarningMark = shWarning:CreateTexture(nil, "OVERLAY")
	shWarningMark:SetTexture(WARNING_MARK)
	shWarningMark:SetPoint("CENTER")
	local pulse = shWarning:CreateAnimationGroup()
	pulse:SetLooping("BOUNCE")
	local fade = pulse:CreateAnimation("Alpha")
	fade:SetFromAlpha(1)
	fade:SetToAlpha(0.4)
	fade:SetDuration(0.45)
	fade:SetSmoothing("IN_OUT")
	shWarning:SetScript("OnShow", function()
		pulse:Play()
	end)
	shWarning:SetScript("OnHide", function()
		pulse:Stop()
	end)

	shEngine = NewEngine(shFrame, { key = "shuffle", ids = { SHUFFLE }, look = ShuffleLook })
	shMessage = NewEngine(shFrame, { key = "shufflelow", ids = { SHUFFLE }, look = MessageLook, level = 8 })
	shMessage.parent:SetAlpha(0)

	shPreview = CreateFrame("Frame", nil, shFrame)
	shPreview:SetAllPoints()
	shPreview:SetFrameLevel(shFrame:GetFrameLevel() + 6)
	shPreview:Hide()
	shPreviewIcon = shPreview:CreateTexture(nil, "ARTWORK")
	shPreviewIcon:SetAllPoints()
	shPreviewIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	shPreviewTime = shPreview:CreateFontString(nil, "OVERLAY")
	shPreviewTime:SetFont(ns.DEFAULT_FONT, 18, "THICKOUTLINE")
	shPreviewTime:SetPoint("CENTER")
	shPreviewTime:SetText("7")
	shPreviewMessage = shPreview:CreateFontString(nil, "OVERLAY")
	shPreviewMessage:SetFont(ns.DEFAULT_FONT, 18, "THICKOUTLINE")
	shPreviewMessage:SetTextColor(1, 0.15, 0.15)
	shPreviewMessage:SetPoint("BOTTOM", shPreview, "TOP", 0, 4)
	shPreviewMessage:SetText(ns.REFRESH_TEXT or "REFRESH")
end

-- Energy bar -----------------------------------------------------------------------------------------------------------

local enFrame, enBar, enText, enSplit, enGlow, enGlowAnim
local enGlowBars = {}
local lastEnergyMax = DEFAULT_ENERGY_MAX -- the client may hide the maximum in combat: then the last one read

local function UpdateEnergy()
	if not enFrame:IsShown() then
		return
	end
	local db = ns.db
	local max, cur = UnitPowerMax("player", ENERGY), UnitPower("player", ENERGY)
	if ns.IsPreview() and not IsBrewmaster() then
		max, cur = DEFAULT_ENERGY_MAX, PREVIEW_ENERGY
	end
	if not IsSecret(max) and max ~= nil and max > 0 then
		lastEnergyMax = max
	end
	local split = db.bmEnergySplit
	enSplit:SetShown(split > 0)
	if split > 0 then
		local x = (db.bmEnergyWidth - 2) * math.min(split / lastEnergyMax, 1)
		enSplit:ClearAllPoints()
		enSplit:SetPoint("TOP", enBar, "TOPLEFT", x, 0)
		enSplit:SetPoint("BOTTOM", enBar, "BOTTOMLEFT", x, 0)
	end
	kit.SetGate(enGlow, enGlowAnim, enGlowBars, db.bmEnergyGlow and split > 0, split, ns.IsPreview() and split or cur)
	enBar:SetMinMaxValues(0, max)
	enBar:SetValue(cur)
	if db.bmEnergyShowText and not pcall(enText.SetFormattedText, enText, "%d", cur) then
		enText:SetText("")
	end
end

local function ApplyEnergyBar()
	local db = ns.db
	enFrame:SetSize(db.bmEnergyWidth, db.bmEnergyHeight)
	ns.PlaceFrame(enFrame, "bmEnergyX", "bmEnergyY")
	enBar:SetStatusBarColor(db.bmEnergyColor.r, db.bmEnergyColor.g, db.bmEnergyColor.b, 1)
	enText:SetFont(ns.DEFAULT_FONT, math.max(8, math.floor(db.bmEnergyHeight * 0.7)), "OUTLINE")
	enText:SetShown(db.bmEnergyShowText)
	enFrame:EnableMouse(ns.unlocked)
	enFrame.unlockBg:SetShown(ns.unlocked)
	enFrame:SetShown(ShowFor(db.bmEnergyEnabled, db.bmEnergyCombatOnly))
	UpdateEnergy()
end

local function InitEnergyBar()
	enFrame, enBar = MakeBar("MonroTrackerBrewEnergy", "bmEnergyX", "bmEnergyY")
	local over
	over, enText = MakeOverlay(enFrame, enBar)
	enSplit = MakeLine(over)
	enGlow, enGlowAnim = kit.MakeGateGlow(enFrame, enGlowBars, 1, 0.9, 0.3)
	local events = CreateFrame("Frame")
	events:RegisterUnitEvent("UNIT_POWER_UPDATE", "player")
	events:RegisterUnitEvent("UNIT_POWER_FREQUENT", "player")
	events:RegisterUnitEvent("UNIT_MAXPOWER", "player")
	events:SetScript("OnEvent", kit.Guard("energy bar", UpdateEnergy, errors))
end

-- Entry points ---------------------------------------------------------------------------------------------------------

local PARTS = {
	{ name = "Stagger bar", init = InitStagger, apply = ApplyStagger, feed = UpdateStagger },
	{ name = "Purifying Brew", init = InitPurify, apply = ApplyPurify, feed = FeedPurify },
	{ name = "Celestial Brew", init = InitCelestial, apply = ApplyCelestial, feed = FeedCelestial },
	{ name = "Shuffle", init = InitShuffle, apply = ApplyShuffle },
	{ name = "energy bar", init = InitEnergyBar, apply = ApplyEnergyBar },
	{ name = "glows", apply = ApplyGlows, feed = FeedGlows, sync = SyncGlows }, -- after the icon it glows around
}

-- Each part on its own, so one that fails leaves the others working.
local function RunParts(what)
	for _, part in ipairs(PARTS) do
		if part.ready and part[what] then
			part[what]()
		end
	end
end

local wasBrewmaster = false -- at the last apply: at logout the client seems not to tell the spec any more

function ns.ApplyBrewmaster()
	if ready then
		wasBrewmaster = IsBrewmaster()
		RunParts("apply")
	end
end

local function EngineLine(engine, out)
	local a = engine.active
	out(("    engine display: %s (%s); button made %s (%d times); glow animations handed over %s%s; problem: %s"):format(
		a and "live" or "NOT built", a and a.signature or "-", tostring(a and a.button ~= nil or false), a and a.inits or 0,
		tostring(a and a.groups or 0), a and a.unbound and " (the client refused them: played by us)" or "",
		tostring(a and a.note or engine.problem)))
end

local function AuraLine(id, out)
	local ok, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, id)
	out(("    buff %d: %s"):format(id, not ok and "error" or not IsSecret(aura) and aura == nil and "not on you (or hidden)" or "ON YOU"))
end

local function ChargeLines(f, id, out)
	local last = f.last
	local info = C_Spell.GetSpellCharges and C_Spell.GetSpellCharges(id)
	local cd = C_Spell.GetSpellCooldown(id)
	out(("    spell %d: charges %s of %s (%s); client: current %s, max %s, recharging %s, on cooldown %s, on GCD %s"):format(id,
		tostring(last.count), tostring(last.max), tostring(last.how), Show(info and info.currentCharges),
		Show(info and info.maxCharges), Show(info and info.isActive), Show(cd and cd.isActive), Show(cd and cd.isOnGCD)))
	local zero = {}
	for how, n in pairs(last.zeroBy or {}) do
		zero[#zero + 1] = ("%s %d"):format(how, n)
	end
	out(("    went to 0 by: %s; next one: %s"):format(#zero > 0 and table.concat(zero, ", ") or "not yet", tostring(last.timer)))
end

local function DebugLines(out)
	local db = ns.db
	out(("  Brewmaster spec: %s; in combat: %s"):format(tostring(IsBrewmaster()), tostring(ns.InCombat())))
	if stgFrame then
		out(("  Stagger bar: %s, shown %s; Stagger %s, maximum health %s (last read %s); limits %d%% and %d%%"):format(
			db.stgEnabled and "on" or "off", tostring(stgFrame:IsShown()), Show(ReadStagger()), Show(UnitHealthMax("player")),
			tostring(lastMaxHealth), db.stgModerateAt, db.stgHeavyAt))
		out(("    text shows %s; percent curve: %s"):format(tostring(stgNote), percentRefused and "refused: " .. percentRefused
			or percentCurve and "works" or "not needed yet"))
	end
	if pbFrame then
		out(("  Purifying Brew: icon %s, shown %s; known %s"):format(db.pbEnabled and "on" or "off", tostring(pbFrame:IsShown()),
			tostring(Known(PURIFYING_BREW))))
		ChargeLines(pbFrame, PURIFYING_BREW, out)
	end
	for _, rule in ipairs(GLOW_RULES) do
		out(("  %s glow: bars %s; now %s: %s"):format(rule.name, RuleOnBars(rule) and "on" or "off",
			type(rule.now) == "number" and ("on from %d%% Stagger"):format(rule.now) or rule.now and "on" or "off", tostring(rule.why)))
		for owner, entry in pairs(glows) do
			if entry.rule == rule then
				local fill = entry.gate:GetStatusBarTexture()
				out(("      on %s: switched %s; open %s of %s"):format(tostring(owner:GetName() or "?"),
					entry.holder:IsShown() and "on" or "off", Show(fill and fill:GetWidth()), Show(entry.gate:GetWidth())))
				if rule.aura then
					AuraLine(rule.aura, out)
					if entry.engine then
						EngineLine(entry.engine, out)
					else
						out("    engine display: not built yet (built out of combat only)")
					end
				end
			end
		end
	end
	if cbFrame then
		local id = CelestialSpell()
		out(("  Celestial Brew: %s, shown %s; talented: %s; ready glow %s"):format(db.cbEnabled and "on" or "off",
			tostring(cbFrame:IsShown()), id == CELESTIAL_INFUSION and "Celestial Infusion" or id and "Celestial Brew" or "neither",
			tostring(cbFrame.last.glowOn)))
		ChargeLines(cbFrame, id or CELESTIAL_BREW, out)
		AuraLine(CELESTIAL_BREW, out)
		AuraLine(CELESTIAL_INFUSION, out)
		EngineLine(cbEngine, out)
	end
	if shFrame then
		out(("  Shuffle: %s, shown %s; missing warning %s, drawn under the engine's icon now %s"):format(db.shEnabled and "on" or "off",
			tostring(shFrame:IsShown()), db.shWarnMissing and "on" or "off", tostring(shWarning:IsShown())))
		AuraLine(SHUFFLE, out)
		EngineLine(shEngine, out)
		out(("    \"%s\" message: %s, under %d s"):format(tostring(ns.REFRESH_TEXT), db.shLowWarn and "on" or "off", db.shLowSeconds))
		EngineLine(shMessage, out)
		if ns.ShuffleVoiceStatus then
			out("    " .. ns.ShuffleVoiceStatus())
		end
	end
	if enFrame then
		out(("  energy bar: %s, shown %s; energy %s of %s; split at %d"):format(db.bmEnergyEnabled and "on" or "off",
			tostring(enFrame:IsShown()), Show(UnitPower("player", ENERGY)), Show(UnitPowerMax("player", ENERGY)), db.bmEnergySplit))
	end
	local any = false
	for _, st in ipairs(errors.guards) do
		if st.total > 0 then
			any = true
			out(("  ERRORS in %s: %d, rested %d times; last: %s"):format(st.name, st.total, st.pauses, st.err))
		end
	end
	if not any then
		out("  no errors caught since /reload")
	end
end

-- /mtr brewdebug
function ns.BrewmasterDebug()
	ns.Print("Brewmaster debug")
	if not ready then
		print("  only created on a Monk")
		return
	end
	DebugLines(print)
end

-- The debug lines, kept in MonroTrackerDB.brewDiag[why] (as the Vengeance ones): in combat, a second after it, and at
-- logout or reload, so a display that misbehaved can be looked at from the saved file.
local function SaveSnapshot(why)
	if not (MonroTrackerDB and ns.db and (wasBrewmaster or IsBrewmaster())) then
		return
	end
	local lines = {}
	local ok, err = pcall(DebugLines, function(line)
		lines[#lines + 1] = line
	end)
	if not ok then
		lines[#lines + 1] = "snapshot failed: " .. tostring(err)
	end
	MonroTrackerDB.brewDiag = MonroTrackerDB.brewDiag or {}
	MonroTrackerDB.brewDiag[why] = { when = date and date("%Y-%m-%d %H:%M:%S"), lines = lines }
end

local COMBAT_SNAPSHOT = 15 -- seconds into a fight

function ns.InitBrewmaster()
	if ready then
		return
	end
	kit = ns.VengeanceKit
	if not kit then
		ns.Print("Brewmaster displays: Vengeance.lua did not load")
		return
	end
	for _, part in ipairs(PARTS) do
		local ok, err = true, nil
		if part.init then
			ok, err = pcall(part.init)
		end
		if ok then
			part.ready = true
			for _, what in ipairs({ "apply", "feed", "sync" }) do
				part[what] = part[what] and kit.Guard(part.name .. " (" .. what .. ")", part[what], errors)
			end
		else
			ns.Print(("Brewmaster %s failed to start: %s"):format(part.name, tostring(err)))
		end
	end
	ready = true

	local driver = CreateFrame("Frame")
	local sinceFeed, sinceSync = 0, 0
	driver:SetScript("OnUpdate", function(_, dt)
		sinceFeed, sinceSync = sinceFeed + dt, sinceSync + dt
		if sinceSync >= SYNC then
			sinceSync = 0
			RunParts("sync")
		end
		if sinceFeed >= POLL then
			sinceFeed = 0
			RunParts("feed")
		end
	end)

	local save = kit.Guard("snapshot", SaveSnapshot, errors)
	local events = CreateFrame("Frame")
	for _, event in ipairs({ "PLAYER_ENTERING_WORLD", "PLAYER_SPECIALIZATION_CHANGED", "SPELLS_CHANGED", "SPELL_UPDATE_CHARGES",
		"SPELL_UPDATE_COOLDOWN", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "PLAYER_LOGOUT" }) do
		events:RegisterEvent(event)
	end
	events:SetScript("OnEvent", function(_, event)
		if event == "SPELL_UPDATE_CHARGES" or event == "SPELL_UPDATE_COOLDOWN" then
			for _, f in ipairs({ pbFrame, cbFrame }) do
				f.swipeDirty = true -- drawn again by the next read, at most POLL later
			end
		elseif event == "PLAYER_REGEN_DISABLED" then
			C_Timer.After(COMBAT_SNAPSHOT, function()
				if ns.InCombat() then
					save("in combat")
				end
			end)
		elseif event == "PLAYER_REGEN_ENABLED" then
			C_Timer.After(1, function()
				save("after combat")
			end)
		elseif event == "PLAYER_LOGOUT" then
			save("logout or reload")
		else
			ns.ApplyBrewmaster()
		end
	end)
end
