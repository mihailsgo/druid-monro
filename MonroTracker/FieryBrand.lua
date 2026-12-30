local ADDON_NAME, ns = ...

-- Vengeance Demon Hunter: a big Fiery Brand icon (asked for 2026-12-18): can I press it, is there a spare charge, and
-- how long is the brand I already pressed still protecting me.
--
--  * Charges: the number in the corner. Green with a spare charge, yellow on the last one, red with none (the icon then
--    turns grey with a red border). In combat the count itself is hidden from addons, but whether a recharge runs and
--    whether the spell is on cooldown are not (EllesmereUI's Fire Blast bar reads it this way on 12.2, where status bars
--    refuse the hidden count): no recharge running = every charge is in hand; the spell on cooldown past the global
--    cooldown = none; otherwise at least one, which is exactly one at two charges. So the count here is a plain number,
--    and the colours and the grey icon are plain Lua. Whether the client puts a charge spell on cooldown once every
--    charge is spent is not proven for us (Metamorphosis, a one-charge spell, never showed a cooldown while it
--    recharged: AbilityGlow.lua), so the addon's own count of casts and recharges (Tracker.lua) can also say "none".
--  * The next charge: a swipe and a countdown, from the game's own recharge timer object (C_Spell.GetSpellChargeDuration).
--    Its remaining time is hidden in combat, so the countdown goes through a curve into SetFormattedText, as EllesmereUI
--    does: the engine evaluates it and the addon never sees the number.
--  * The brand you pressed: the Fiery Brand buff on you (207771, the defensive) is drawn by an engine aura container, as
--    the Untethered Rage icon is: its time left in the middle of the icon and a glow around it, shown by the client
--    exactly while the buff is on you. The client keeps that time, so it follows every change: each Burning Alive spread
--    restarts the buff at 12 s, and whatever else lengthens it is shown as it happens.
--  * Two glows, clearly apart (asked for the same day): the gold ready glow (the bar's Blizzard proc) while you can press
--    it, and once you have, the brand glow above (a thick border by default, its look on the page).
--  * Ready glow: the icon glows while you can press Fiery Brand, as its bar button does: with a
--    charge in hand (or both, by choice) and, by choice, not while a brand of yours is up. "Up" is what the bar glow uses
--    (ns.FieryBrandUp, AbilityGlow.lua: the buff while it can be read, else the hold after each cast), and the glow is
--    drawn through TrinketGlow.lua's buff gate (ns.SetOwnerGlow), which the client closes while the buff is on you.

local FIERY_BRAND = 204021
local FIERY_BRAND_BUFF = 207771
local POLL = 0.1 -- seconds between charge reads
local CEIL_BIAS = 0.499 -- "%.0f" of the remaining time + this reads as whole seconds rounded up
local CURVE_SPAN = 600 -- seconds the recharge countdown curve covers
local TIME_DECIMALS = 3 -- the buff's time shows tenths below this many seconds
local TIME_LOW = 3 -- and turns red below this many
local REBUILD_DELAY = 0.5
local EMPTY_EDGE = 2 -- px, the thin red border while no charge is left
local FALLBACK_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"
local PREVIEW_BUFF, PREVIEW_RECHARGE = "8", "23"
local PREVIEW_PERIOD = 2 -- seconds each preview state shows: ready to press, a brand up, none left

local COLOR_SPARE = { 0.35, 1, 0.35 } -- every charge in hand (a spare one, at two charges)
local COLOR_LAST = { 1, 0.82, 0 } -- the last one
local COLOR_NONE = { 1, 0.2, 0.2 } -- none

local kit -- ns.VengeanceKit: helpers shared with Vengeance.lua (loaded first)
local frame, unlockBg, icon, recharge, emptyBorder, gate, textCarrier, countText, rechargeText
local preview, previewTime, previewGlow
local active, pending, buildError
local built = {}
local curve, curveNote
local last = {} -- the last reading, for /mtr vengeancedebug
local swipeDirty = true
local lastSize, lastX, lastY

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v)
end

local function Known()
	if IsPlayerSpell then
		local ok, known = pcall(IsPlayerSpell, FIERY_BRAND)
		if ok and known == false then
			return false
		end
	end
	return true
end

local function ShowIcon(enabled, combatOnly)
	if not enabled then
		return false
	end
	if ns.IsPreview() then
		return true
	end
	if not (ns.IsVengeance and ns.IsVengeance() and Known()) then
		return false
	end
	return not combatOnly or ns.InCombat()
end

-- How many charges are in hand: count, max, how it was told. The count is a plain number or nil (unknown).
local function ReadCharges()
	local info = C_Spell.GetSpellCharges and C_Spell.GetSpellCharges(FIERY_BRAND)
	if not info then
		return nil, nil, "no charge info (spell not known?)"
	end
	local max = info.maxCharges
	if IsSecret(max) or max == nil then
		max = ns.db.cooldownMemory and ns.db.cooldownMemory["charges:" .. FIERY_BRAND] or 2
	end
	local cur = info.currentCharges
	if not IsSecret(cur) and cur ~= nil then
		return cur, max, "read"
	end
	local recharging = info.isActive
	if IsSecret(recharging) or recharging == nil then
		return nil, max, "hidden (recharge state too)"
	end
	if not recharging then
		return max, max, "no recharge running"
	end
	local cd = C_Spell.GetSpellCooldown(FIERY_BRAND)
	local onCooldown, gcd = cd and cd.isActive, cd and cd.isOnGCD
	local cdKnown = not IsSecret(onCooldown) and not IsSecret(gcd) and onCooldown ~= nil
	if cdKnown and onCooldown and not gcd then
		return 0, max, "spell on cooldown"
	end
	if ns.SpellState and ns.SpellState(FIERY_BRAND) == "cooldown" then
		return 0, max, "none by the addon's count"
	end
	local how = max > 2 and "recharging (at least 1)" or "recharging"
	return math.max(0, max - 1), max, cdKnown and how or (how .. ", spell cooldown hidden")
end

-- Tracker.lua follows the charges of these too (casts and recharges), for ReadCharges' second opinion.
function ns.ExtraWatchedSpells()
	if ns.db.fbEnabled and ns.IsVengeance and ns.IsVengeance() then
		return { FIERY_BRAND }
	end
end

local function CountColor(count, max)
	if count <= 0 then
		return COLOR_NONE
	end
	return count >= max and COLOR_SPARE or COLOR_LAST
end

-- remaining seconds -> remaining + CEIL_BIAS, so "%.0f" shows whole seconds rounded up.
local function RechargeCurve()
	if curve or curveNote then
		return curve
	end
	if not (C_CurveUtil and C_CurveUtil.CreateCurve and Enum.LuaCurveType) then
		curveNote = "no curve API"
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
		curve = c
	else
		curveNote = tostring(c)
	end
	return curve
end

-- The engine display (the buff) ----------------------------------------------------------------------------------------

local function BrandTexture()
	return C_Spell.GetSpellTexture(FIERY_BRAND) or FALLBACK_ICON
end

local function GlowLook()
	return { scale = ns.db.fbGlowScale, bright = ns.db.fbGlowBright }
end

-- Everything baked into the engine's button, so a change can be told apart.
local function Signature()
	local db = ns.db
	local parts = { db.fbShowTimer and 1 or 0, db.fbTimerFontSize, db.fbBuffSwipe and 1 or 0, db.fbGlow and 1 or 0, db.fbSize }
	if db.fbGlow then
		local c = db.fbGlowColor
		for _, v in ipairs({ tostring(db.fbGlowStyle), c.r, c.g, c.b, db.fbGlowScale, db.fbGlowBright, db.glowSoulThick }) do
			parts[#parts + 1] = tostring(v)
		end
	end
	return table.concat(parts, "|")
end

-- Runs once per engine button, in the only window where the client lets addon code touch it.
local function InitBuffButton(entry, button, style)
	entry.button = button
	button:SetAllPoints(frame)
	pcall(button.SetMouseClickEnabled, button, false)
	pcall(button.SetMouseMotionEnabled, button, false)
	-- The button is made for an icon; ours is drawn under it, so its own stays invisible.
	local tex = button:CreateTexture(nil, "BACKGROUND")
	tex:SetPoint("CENTER")
	tex:SetSize(1, 1)
	tex:SetAlpha(0)
	button:SetIcon(tex)

	-- The cooldown is the button's duration source, so the time text needs it even with the swipe off.
	local cooldown = CreateFrame("Cooldown", nil, button, "CooldownFrameTemplate")
	cooldown:SetAllPoints(button)
	cooldown:SetReverse(true)
	cooldown:SetDrawEdge(false)
	cooldown:SetHideCountdownNumbers(true)
	if cooldown.SetDrawSwipe then
		cooldown:SetDrawSwipe(style.swipe)
	end
	button:SetDurationCooldown(cooldown)

	if style.glow then
		local visual = kit.GlowVisual(button, frame)
		visual:SetFrameLevel(cooldown:GetFrameLevel() + 2)
		kit.StyleVisual(visual, frame, style.glowStyle, style.glowColor, style.glowLook)
		kit.HandOverGroups(entry, button, kit.VisualGroups(visual, style.glowStyle, style.glowLook))
		entry.glow = true
	end

	if style.showTimer then
		local carrier = CreateFrame("Frame", nil, button)
		carrier:SetAllPoints(button)
		carrier:SetFrameLevel(cooldown:GetFrameLevel() + 5)
		carrier:EnableMouse(false)
		local timer = carrier:CreateFontString(nil, "OVERLAY")
		timer:SetFont(ns.DEFAULT_FONT, style.timerFontSize, "THICKOUTLINE") -- before the engine writes into it
		timer:SetPoint("CENTER", button, "CENTER", 0, 0)
		if not (ns.RegisterTimerText and ns.RegisterTimerText(button, timer, TIME_DECIMALS, TIME_LOW)) then
			entry.note = "time text refused"
		end
	end
end

local function Build(signature)
	if not C_AddOns.IsAddOnLoaded("Blizzard_AuraContainer") then
		C_AddOns.LoadAddOn("Blizzard_AuraContainer")
	end
	local db = ns.db
	local c = db.fbGlowColor
	-- Copies: the client may make its button later, after another change.
	local style = { swipe = db.fbBuffSwipe, showTimer = db.fbShowTimer, timerFontSize = db.fbTimerFontSize, glow = db.fbGlow,
		glowStyle = db.fbGlowStyle, glowColor = { r = c.r, g = c.g, b = c.b }, glowLook = GlowLook() }
	local entry = { signature = signature }
	local ok, err = pcall(function()
		local container = CreateFrame("AuraContainer", nil, gate, "CustomAuraContainerTemplate")
		container:SetPoint("CENTER", frame, "CENTER", 0, 0)
		container:SetSize(1, 1)
		container:AddAuraSlot("fierybrand", "HELPFUL", {
			candidateFilters = { includeSpellIDs = { [FIERY_BRAND_BUFF] = true } },
			initializeFrame = function(button)
				entry.inits = (entry.inits or 0) + 1
				local okInit, errInit = pcall(InitBuffButton, entry, button, style)
				if not okInit then
					entry.note = tostring(errInit)
				end
			end,
		})
		container:SetUnit("player")
		container:UpdateAllAuras()
		container:SetFrameLevel(frame:GetFrameLevel() + 3)
		entry.container = container
	end)
	if not ok then
		buildError = tostring(err)
		return nil
	end
	buildError = nil
	return entry
end

-- Shows or hides a container only when that changes (it holds engine content, which the client may refuse to show or
-- hide in combat; a refusal is caught and tried again on the next apply).
local function ShowContainer(entry, on)
	if entry.shownState ~= on and pcall(entry.container.SetShown, entry.container, on) then
		entry.shownState = on
	end
end

local function Activate(signature)
	local entry = built[signature]
	if not entry then
		entry = Build(signature)
		if not entry then
			return
		end
		built[signature] = entry
	end
	if active and active ~= entry then
		ShowContainer(active, false)
	end
	active = entry
	ShowContainer(entry, not ns.IsPreview())
end

-- Charges and the next one -------------------------------------------------------------------------------------------

local function ShowRecharge(dur)
	local db = ns.db
	if db.fbSwipe then
		if swipeDirty then
			recharge:SetCooldownFromDurationObject(dur)
			swipeDirty = false
		end
	else
		recharge:Clear()
	end
	local c = db.fbShowRecharge and RechargeCurve()
	if c then
		rechargeText:SetFormattedText("%.0f", dur:EvaluateRemainingDuration(c))
	else
		rechargeText:SetText("")
	end
end

-- The recharge from plain numbers (out of combat, or a client without the timer object).
local function ShowRechargeReadable(info)
	local start, dur = info and info.cooldownStartTime, info and info.cooldownDuration
	if IsSecret(start) or IsSecret(dur) or start == nil or dur == nil or dur <= 0 then
		recharge:Clear()
		rechargeText:SetText("")
		return false
	end
	local rate = info.chargeModRate
	if not IsSecret(rate) and rate ~= nil and rate > 0 then
		dur = dur / rate
	end
	local db = ns.db
	if db.fbSwipe then
		if swipeDirty then
			recharge:SetCooldown(start, dur)
			swipeDirty = false
		end
	else
		recharge:Clear()
	end
	local left = start + dur - GetTime()
	rechargeText:SetText(db.fbShowRecharge and left > 0 and ("%d"):format(math.ceil(left)) or "")
	return true
end

local function ClearRecharge()
	recharge:Clear()
	rechargeText:SetText("")
end

-- The icon while no charge is left (fbEmptyLook): red or grey (the icon's own colours taken out, then tinted), or as it is.
-- Asked for 2026-12-18: "something clearly visible like no stacks is available", red or grey.
local EMPTY_TINTS = {
	red = { 1, 0.15, 0.15 },
	grey = { 0.6, 0.6, 0.6 },
}
ns.EMPTY_TINTS = EMPTY_TINTS -- also used by the brew icons (Brewmaster.lua)
ns.FIERY_BRAND_EMPTY_LOOKS = {
	{ key = "red", name = "Red icon" },
	{ key = "grey", name = "Grey icon" },
	{ key = "none", name = "Icon as it is" },
}

local function SetEmpty(empty)
	local tint = empty and EMPTY_TINTS[ns.db.fbEmptyLook]
	icon:SetDesaturated(tint and true or false)
	if tint then
		icon:SetVertexColor(tint[1], tint[2], tint[3])
	else
		icon:SetVertexColor(1, 1, 1)
	end
	emptyBorder:SetShown(empty and ns.db.fbEmptyBorder and true or false)
	-- The swipe darkens the icon while nothing is in hand (less over a red or grey icon, so that colour still shows: right
	-- after the last charge the swipe covers nearly all of it), and only edges it while a charge is.
	recharge:SetSwipeColor(0, 0, 0, empty and (tint and 0.45 or 0.75) or 0.35)
end

-- Ready glow -----------------------------------------------------------------------------------------------------------

-- Whether the icon should glow as ready: wanted, and why (for /mtr vengeancedebug).
local function ReadyGlowWanted(count, max)
	local db = ns.db
	if not db.fbReadyGlow then
		return false, "off"
	end
	if count == nil then
		return false, "charges unknown"
	end
	local need = db.fbReadyGlowBoth and max or 1
	if count < need then
		return false, ("%d charge(s), %d needed"):format(count, need)
	end
	if db.fbReadyGlowHold and ns.FieryBrandUp then
		local up, why = ns.FieryBrandUp()
		if up then
			return false, "a brand is up: " .. tostring(why)
		end
	end
	return true, db.fbReadyGlowHold and "can press it (the client closes it while the buff is on you)" or "can press it"
end

local function SetReadyGlow(on)
	last.glowOn = on
	if not ns.SetOwnerGlow then
		last.glowKind = "nothing to draw it (TrinketGlow.lua not loaded)"
		return
	end
	local ok, kind = pcall(ns.SetOwnerGlow, frame, on, ns.db.fbReadyGlowHold and FIERY_BRAND_BUFF or nil)
	last.glowKind = ok and kind or ("error: " .. tostring(kind))
end

-- While you place or style the icon: three states in turn, PREVIEW_PERIOD seconds each. Ready to press (both charges,
-- the ready glow), a brand up (its time and glow, one charge left and the next one coming), and none left (red 0, grey
-- icon, red border, the next one coming).
local function ShowPreview()
	local db = ns.db
	local phase = math.floor(GetTime() / PREVIEW_PERIOD) % 3
	local branded = phase == 1
	local count = phase == 0 and 2 or phase == 1 and 1 or 0
	countText:SetText(count)
	countText:SetTextColor(unpack(CountColor(count, 2)))
	countText:Show()
	SetEmpty(count == 0)
	recharge:Clear()
	rechargeText:SetText(count < 2 and db.fbShowRecharge and PREVIEW_RECHARGE or "")
	previewTime:SetShown(branded and db.fbShowTimer)
	previewGlow:SetShown(branded and db.fbGlow)
	SetReadyGlow(count > 0 and not branded and db.fbReadyGlow)
	last.glowWhy = "preview"
end

local function Feed()
	if not (frame and frame:IsShown()) then
		return
	end
	if ns.IsPreview() then
		ShowPreview()
		return
	end
	local count, max, how = ReadCharges()
	if count ~= last.count then
		swipeDirty = true
		if count == 0 then
			last.zeroBy = last.zeroBy or {}
			last.zeroBy[how] = (last.zeroBy[how] or 0) + 1
		end
	end
	last.count, last.max, last.how = count, max, how
	local want, why = ReadyGlowWanted(count, max)
	last.glowWhy = why
	SetReadyGlow(want)
	if count == nil then
		countText:Hide()
		SetEmpty(false)
		ClearRecharge()
		return
	end
	countText:SetText(count)
	countText:SetTextColor(unpack(CountColor(count, max)))
	countText:Show()
	SetEmpty(count <= 0)
	if count >= max then
		ClearRecharge()
		last.recharge = "none running"
		return
	end
	local info = C_Spell.GetSpellCharges(FIERY_BRAND)
	local readable = info ~= nil and not IsSecret(info.cooldownStartTime) and not IsSecret(info.cooldownDuration)
		and info.cooldownStartTime ~= nil
	if readable ~= last.readable then
		swipeDirty = true -- the swipe is set again from the other source
		last.readable = readable
	end
	if readable and ShowRechargeReadable(info) then
		last.recharge = "from plain numbers"
		return
	end
	local dur = C_Spell.GetSpellChargeDuration and C_Spell.GetSpellChargeDuration(FIERY_BRAND)
	if dur then
		ShowRecharge(dur)
		last.recharge = "from the client's timer"
	else
		ClearRecharge()
		last.recharge = "not shown: no timer object"
	end
end

-- Settings -------------------------------------------------------------------------------------------------------------

local function PlaceEmptyBorder(t)
	local top, bottom, left, right = unpack(emptyBorder.edges)
	for _, e in ipairs(emptyBorder.edges) do
		e:ClearAllPoints()
	end
	top:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
	top:SetPoint("BOTTOMRIGHT", frame, "TOPRIGHT", 0, -t)
	bottom:SetPoint("TOPLEFT", frame, "BOTTOMLEFT", 0, t)
	bottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
	left:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -t)
	left:SetPoint("BOTTOMRIGHT", frame, "BOTTOMLEFT", t, t)
	right:SetPoint("TOPLEFT", frame, "TOPRIGHT", -t, -t)
	right:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, t)
end

-- The frame holds an engine container, so it is sized, moved, shown and hidden only when that changes, and a refusal
-- (in combat) is caught; "only in combat" is its alpha.
function ns.ApplyFieryBrandIcon()
	if not frame then
		return
	end
	local db = ns.db
	if lastSize ~= db.fbSize and pcall(frame.SetSize, frame, db.fbSize, db.fbSize) then
		lastSize = db.fbSize
	end
	if (lastX ~= db.fbX or lastY ~= db.fbY) and pcall(ns.PlaceFrame, frame, "fbX", "fbY") then
		lastX, lastY = db.fbX, db.fbY
	end
	frame:EnableMouse(ns.unlocked)
	unlockBg:SetShown(ns.unlocked)
	local enabled = ShowIcon(db.fbEnabled, false)
	if frame:IsShown() ~= enabled then
		pcall(frame.SetShown, frame, enabled)
	end
	frame:SetAlpha(ShowIcon(db.fbEnabled, db.fbCombatOnly) and 1 or 0)
	if not enabled then
		return
	end
	local previewing = ns.IsPreview()
	icon:SetTexture(BrandTexture())
	countText:SetFont(ns.DEFAULT_FONT, db.fbCountFontSize, "THICKOUTLINE")
	rechargeText:SetFont(ns.DEFAULT_FONT, db.fbRechargeFontSize, "OUTLINE")
	recharge:SetDrawSwipe(db.fbSwipe and true or false)
	swipeDirty = true
	previewTime:SetFont(ns.DEFAULT_FONT, db.fbTimerFontSize, "THICKOUTLINE")
	preview:SetShown(previewing) -- what shows on it, ShowPreview decides
	if previewing and db.fbGlow and kit then
		kit.StyleVisual(previewGlow, frame, db.fbGlowStyle, db.fbGlowColor, GlowLook())
	end

	local signature = Signature()
	if not active then
		Activate(signature)
	elseif active.signature ~= signature and pending ~= signature and not InCombatLockdown() then
		-- Out of combat only: a look changed in combat is built when combat ends (every setting is applied again then).
		pending = signature
		C_Timer.After(REBUILD_DELAY, function()
			pending = nil
			if frame:IsShown() and Signature() == signature and not InCombatLockdown() then
				Activate(signature)
			end
		end)
	end
	if active then
		ShowContainer(active, not previewing)
	end
	Feed()
end

function ns.InitFieryBrandIcon()
	if frame then
		return
	end
	kit = ns.VengeanceKit
	if not kit then
		ns.Print("Fiery Brand icon: Vengeance displays did not load")
		return
	end
	frame = CreateFrame("Frame", "MonroTrackerFieryBrand", UIParent)
	frame:SetFrameStrata("MEDIUM")
	ns.MakeDraggable(frame, "fbX", "fbY")
	unlockBg = kit.UnlockBg(frame)

	icon = frame:CreateTexture(nil, "ARTWORK")
	icon:SetAllPoints()
	icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

	recharge = CreateFrame("Cooldown", nil, frame, "CooldownFrameTemplate")
	recharge:SetAllPoints()
	recharge:SetDrawEdge(true)
	recharge:SetHideCountdownNumbers(true)
	recharge:SetFrameLevel(frame:GetFrameLevel() + 1)

	local borderFrame = CreateFrame("Frame", nil, frame)
	borderFrame:SetAllPoints()
	-- Over every glow (the engine's brand glow, the ready glow at +10), under the numbers: right after the last charge is
	-- spent the brand glow is up, and the border must still show.
	borderFrame:SetFrameLevel(frame:GetFrameLevel() + 15)
	emptyBorder = borderFrame
	emptyBorder.edges = {}
	for i = 1, 4 do
		local e = borderFrame:CreateTexture(nil, "OVERLAY")
		e:SetColorTexture(COLOR_NONE[1], COLOR_NONE[2], COLOR_NONE[3], 1)
		emptyBorder.edges[i] = e
	end
	PlaceEmptyBorder(EMPTY_EDGE)
	emptyBorder:Hide()

	-- Holds the engine container (the buff's glow and time), over the icon and the recharge swipe.
	gate = CreateFrame("Frame", nil, frame)
	gate:SetAllPoints()
	gate:SetFrameLevel(frame:GetFrameLevel() + 3)

	-- Charges and the recharge countdown, over everything the engine draws.
	textCarrier = CreateFrame("Frame", nil, frame)
	textCarrier:SetAllPoints()
	textCarrier:SetFrameLevel(frame:GetFrameLevel() + 20)
	countText = textCarrier:CreateFontString(nil, "OVERLAY")
	countText:SetFont(ns.DEFAULT_FONT, 22, "THICKOUTLINE")
	countText:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -2, 2)
	rechargeText = textCarrier:CreateFontString(nil, "OVERLAY")
	rechargeText:SetFont(ns.DEFAULT_FONT, 14, "OUTLINE")
	rechargeText:SetPoint("TOPLEFT", frame, "TOPLEFT", 3, -3)
	rechargeText:SetTextColor(0.85, 0.85, 0.85)

	-- What the engine would draw, while you place or style the icon.
	preview = CreateFrame("Frame", nil, frame)
	preview:SetAllPoints()
	preview:SetFrameLevel(frame:GetFrameLevel() + 6)
	preview:Hide()
	previewGlow = kit.GlowVisual(preview, frame)
	previewGlow:SetFrameLevel(preview:GetFrameLevel() + 1)
	local timeCarrier = CreateFrame("Frame", nil, preview)
	timeCarrier:SetAllPoints()
	timeCarrier:SetFrameLevel(preview:GetFrameLevel() + 3)
	previewTime = timeCarrier:CreateFontString(nil, "OVERLAY")
	previewTime:SetFont(ns.DEFAULT_FONT, 24, "THICKOUTLINE")
	previewTime:SetPoint("CENTER")
	previewTime:SetText(PREVIEW_BUFF)

	local feed = kit.Guard("Fiery Brand icon", Feed)
	local elapsed = 0
	frame:SetScript("OnUpdate", function(_, dt)
		elapsed = elapsed + dt
		if elapsed >= POLL then
			elapsed = 0
			feed()
		end
	end)
	local events = CreateFrame("Frame")
	events:RegisterEvent("SPELL_UPDATE_CHARGES")
	events:RegisterEvent("SPELL_UPDATE_COOLDOWN")
	events:SetScript("OnEvent", function()
		swipeDirty = true
		feed()
	end)
end

-- /mtr vengeancedebug and the saved snapshot. `Show` turns a possibly hidden value into text; `out` takes each line.
function ns.FieryBrandIconDebug(Show, out)
	local db = ns.db
	if not frame then
		out("  Fiery Brand icon: not created")
		return
	end
	out(("  Fiery Brand icon: %s, shown %s, alpha %s; known %s"):format(db.fbEnabled and "on" or "off",
		tostring(frame:IsShown()), Show(frame:GetAlpha()), tostring(Known())))
	local info = C_Spell.GetSpellCharges and C_Spell.GetSpellCharges(FIERY_BRAND)
	local cd = C_Spell.GetSpellCooldown(FIERY_BRAND)
	out(("    charges now %s (%s), max %s; client: current %s, max %s, recharging %s, spell cooldown %s, on GCD %s"):format(
		tostring(last.count), tostring(last.how), tostring(last.max), Show(info and info.currentCharges),
		Show(info and info.maxCharges), Show(info and info.isActive), Show(cd and cd.isActive), Show(cd and cd.isOnGCD)))
	local zero = {}
	for how, n in pairs(last.zeroBy or {}) do
		zero[#zero + 1] = ("%s %d"):format(how, n)
	end
	out(("    went to 0 charges by: %s; the addon's count: %s"):format(#zero > 0 and table.concat(zero, ", ") or "not yet",
		tostring(ns.ChargeNote and ns.ChargeNote(FIERY_BRAND) or "none")))
	out(("    next charge: %s; timer object %s, countdown curve %s"):format(tostring(last.recharge),
		tostring(C_Spell.GetSpellChargeDuration ~= nil), curve and "made" or tostring(curveNote or "not needed yet")))
	out(("    ready glow: %s (both charges only %s, not while a brand is up %s); now %s: %s; drawn as %s"):format(
		db.fbReadyGlow and "on" or "off", tostring(db.fbReadyGlowBoth), tostring(db.fbReadyGlowHold),
		last.glowOn and "ON" or "off", tostring(last.glowWhy), tostring(last.glowKind)))
	local ok, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, FIERY_BRAND_BUFF)
	out(("    buff %d: %s; engine display %s (%s); button made %s (%d times); glow %s, animations handed over %s%s; problem: %s"):format(
		FIERY_BRAND_BUFF, not ok and "error" or aura == nil and "not on you (or hidden)" or "ON YOU",
		active and "live" or "NOT built", active and active.signature or "-", tostring(active and active.button ~= nil or false),
		active and active.inits or 0, tostring(active and active.glow or false), tostring(active and active.groups or 0),
		active and active.unbound and " (the client refused them: played by us)" or "",
		tostring((active and active.note) or buildError)))
end
