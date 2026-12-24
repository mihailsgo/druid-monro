local ADDON_NAME, ns = ...

-- Glows the selected trinket, and the abilities on the Glow page (AbilityGlow.lua), on action bars (placed directly or
-- through a macro) while they can be used. Supports the default bars, ButtonForge, and LibActionButton bars (Bartender4, ElvUI).

local GCD_THRESHOLD = 1.5
local RESCAN_INTERVAL = 2 -- ButtonForge changes fire no event
local PROC_ATLAS = "UI-HUD-ActionBar-Proc-Loop-Flipbook"
local BAR_PREFIXES = {
	"ActionButton",
	"MultiBarBottomLeftButton",
	"MultiBarBottomRightButton",
	"MultiBarRightButton",
	"MultiBarLeftButton",
	"MultiBar5Button",
	"MultiBar6Button",
	"MultiBar7Button",
}
local LAB_VERSIONS = { "LibActionButton-1.0", "LibActionButton-1.0-ElvUI" }

local buttonItem = {} -- button -> itemID its action uses (rebuilt by Rescan)
local buttonSpell = {} -- button -> spellID its action casts
local buttonSpellName = {} -- button -> that spell's name
local buttonSource = {} -- button -> bar addon name, for /mtr glowdebug
local glows = {} -- button -> glow frame

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v)
end

local function HasProcAtlas()
	return C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(PROC_ATLAS) ~= nil
end

-- itemID, spellID for a GetActionInfo-style ("item", id) / ("spell", id) / ("macro", index) pair; nil for what is not there.
local function ResolveAction(actionType, id)
	if IsSecret(actionType) or IsSecret(id) then
		return nil
	end
	if actionType == "item" then
		return tonumber(id) or (type(id) == "string" and tonumber(id:match("item:(%d+)"))) or nil
	elseif actionType == "spell" then
		return nil, tonumber(id)
	elseif actionType == "macro" then
		local item, spell
		if GetMacroItem then
			local ok, _, link = pcall(GetMacroItem, id) -- also resolves "/use 13"
			if ok and link then
				item = (C_Item.GetItemInfoInstant(link))
			end
		end
		if GetMacroSpell then
			local ok, spellID = pcall(GetMacroSpell, id) -- the spell a "/cast" macro currently casts
			if ok and spellID and not IsSecret(spellID) then
				spell = spellID
			end
		end
		return item, spell
	end
end

-- The same for an action slot. For a macro the client gives the spell it casts right now ("macro", spellID, "spell") rather
-- than the macro's number, and for an item macro an ID that means nothing, so the macro itself is looked up by the name on
-- the button.
local function SlotAction(slot)
	if not slot or IsSecret(slot) then
		return nil
	end
	local actionType, id, subType = GetActionInfo(slot)
	if IsSecret(actionType) or IsSecret(id) or IsSecret(subType) then
		return nil
	end
	if actionType ~= "macro" or (subType ~= "spell" and subType ~= "item") then
		return ResolveAction(actionType, id)
	end
	local item, spell
	local name = GetActionText and GetActionText(slot)
	if name and not IsSecret(name) and name ~= "" then
		item, spell = ResolveAction("macro", name)
	end
	return item, subType == "spell" and tonumber(id) or spell
end

local function CollectBlizzard(add)
	for _, prefix in ipairs(BAR_PREFIXES) do
		for i = 1, 12 do
			local button = _G[prefix .. i]
			if button then
				local slot = button.action
				if not slot and button.CalculateAction then
					slot = button:CalculateAction()
				end
				add(button, "Blizzard", SlotAction(slot))
			end
		end
	end
end

local function CollectLibActionButton(add)
	if not LibStub then
		return
	end
	for _, major in ipairs(LAB_VERSIONS) do
		local lab = LibStub(major, true)
		if lab and lab.buttonRegistry then
			for button in pairs(lab.buttonRegistry) do
				local kind, action = button._state_type, button._state_action
				if kind == "action" then
					add(button, major, SlotAction(action))
				elseif kind == "item" or kind == "spell" or kind == "macro" then
					add(button, major, ResolveAction(kind, action))
				end
			end
		end
	end
end

local function CollectButtonForge(add)
	local bf = ButtonForge_API1
	if not (bf and bf.GetButtonFrameNames and bf.GetButtonActionInfo) then
		return
	end
	for _, name in ipairs(bf.GetButtonFrameNames()) do
		local button = _G[name]
		if button then
			add(button, "ButtonForge", ResolveAction(bf.GetButtonActionInfo(name)))
		end
	end
end

local function Rescan()
	wipe(buttonItem)
	wipe(buttonSpell)
	wipe(buttonSpellName)
	wipe(buttonSource)
	local function add(button, source, itemID, spellID)
		buttonSource[button] = source
		buttonItem[button] = itemID
		buttonSpell[button] = spellID
		if spellID then
			local name = C_Spell.GetSpellName(spellID)
			buttonSpellName[button] = name and not IsSecret(name) and name or nil
		end
	end
	-- Each source on its own, so one bar addon misbehaving does not hide the others.
	for _, collect in ipairs({ CollectBlizzard, CollectLibActionButton, CollectButtonForge }) do
		local ok, err = pcall(collect, add)
		if not ok and ns.glowDebugErrors then
			ns.Print("glow scan error: " .. tostring(err))
		end
	end
end

-- Bars update their own actions in the same event, so rescan once they are done.
local rescanPending = false
local function QueueRescan()
	if not rescanPending then
		rescanPending = true
		C_Timer.After(0, function()
			rescanPending = false
			Rescan()
			ns.UpdateGlows()
		end)
	end
end

-- The trinket's itemID while it should glow, else nil (plus a reason, for /mtr glowdebug).
local function GlowingItem()
	local db = ns.db
	local id = db.trinketItemID
	if not db.trinketGlow then
		return nil, "glow is turned off"
	elseif not id then
		return nil, "no trinket selected"
	elseif not C_Item.IsEquippedItem(id) then
		return nil, "trinket not equipped"
	end
	if ns.IsPreview() then
		return id, "preview (settings open / unlocked)"
	end
	local start, duration, enabled = C_Item.GetItemCooldown(id)
	if IsSecret(start) or IsSecret(duration) or IsSecret(enabled) then
		-- Hidden cooldown: trust the voice reminder's estimate.
		if ns.TrinketCooling() == false then
			return id, "cooldown hidden, estimated ready"
		end
		return nil, "cooldown hidden, estimated on cooldown"
	end
	if enabled == false or enabled == 0 then
		return nil, "cooldown waiting to start"
	end
	if not start or start == 0 or not duration or duration <= GCD_THRESHOLD then
		return id, "ready"
	end
	return nil, ("on cooldown, %.0fs left"):format(start + duration - GetTime())
end

-- The glow's look, drawn over all of `f`: its texture, its looping animation, and how much larger than the button it is.
local function GlowArt(f)
	local tex = f:CreateTexture(nil, "OVERLAY")
	tex:SetAllPoints()
	local anim = tex:CreateAnimationGroup()
	local scale
	if HasProcAtlas() then
		-- Blizzard-style spell-alert flipbook, as on procced spells.
		tex:SetAtlas(PROC_ATLAS)
		scale = 1.4
		anim:SetLooping("REPEAT")
		local flip = anim:CreateAnimation("FlipBook")
		flip:SetFlipBookRows(6)
		flip:SetFlipBookColumns(5)
		flip:SetFlipBookFrames(30)
		flip:SetDuration(1)
	else
		tex:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
		tex:SetBlendMode("ADD")
		scale = 1.8
		anim:SetLooping("BOUNCE")
		local fade = anim:CreateAnimation("Alpha")
		fade:SetFromAlpha(1)
		fade:SetToAlpha(0.25)
		fade:SetDuration(0.5)
		fade:SetSmoothing("IN_OUT")
	end
	return tex, anim, scale
end

local function GetGlow(button)
	local g = glows[button]
	if g then
		return g
	end
	g = CreateFrame("Frame", nil, button)
	g:SetPoint("CENTER")
	g:SetFrameLevel(button:GetFrameLevel() + 10)
	g.tex, g.anim, g.scale = GlowArt(g)
	g:Hide()
	glows[button] = g
	return g
end

local function SetGlow(button, on)
	local g = glows[button]
	if on then
		g = GetGlow(button)
		if not g:IsShown() then
			local w, h = button:GetSize()
			g:SetSize(w * g.scale, h * g.scale)
			g:Show()
			g.anim:Play()
		elseif g:IsVisible() and not g.anim:IsPlaying() then
			g.anim:Play() -- the client stops it whenever the bar is hidden
		end
	elseif g and g:IsShown() then
		g.anim:Stop()
		g:Hide()
	end
end

-- Does the button's action cast one of the abilities in `ids` / `names` (see ns.ReadyGlowSpells)?
local function HoldsSpell(button, ids, names)
	local spellID = buttonSpell[button]
	if not spellID then
		return false
	end
	if ids[spellID] then
		return true
	end
	local name = buttonSpellName[button]
	return name ~= nil and names[name] == true
end

-- The bar buttons (any supported bar addon) whose action casts one of the spells in `ids` / `names`. Used by the Spirit
-- Bomb glow (Vengeance.lua), which draws its own glow; the list is the one the regular scan keeps current.
function ns.ButtonsHoldingSpell(ids, names)
	local list = {}
	for button in pairs(buttonSource) do
		if HoldsSpell(button, ids, names) then
			list[#list + 1] = button
		end
	end
	return list
end

-- Glows the client closes while a buff of ours is up --------------------------------------------------------------------
--
-- Fiery Brand's buttons glow only while the Fiery Brand buff (the defensive) is off us; AbilityGlow.lua says why. The buff
-- is hidden from addon code in combat, so the client decides what is seen, with the pieces of Vengeance.lua's
-- Metamorphosis glow (whose notes list the engine's rules this follows):
--  * An engine aura slot on the player holds the buff. Its button's duration text, invisible, goes through a number rule
--    formatter: one narrow character in the buff's last GATE_LAST second, a long run of letters before that. The text
--    starts GATE_PAD left of the glow area, along its bottom, so the narrow one ends before the area and the long one
--    runs far past it.
--  * The glow lies inside `clip`, a frame that clips its children and reaches from the text's end to GATE_REACH: it
--    covers the glow area while the text is narrow, and lies far right of it while the text is long. Before the slot has
--    ever held the buff, the clip covers the area.
--  * When the buff ends the engine hides its button, and the text keeps its last width. A buff that runs out goes
--    through its last second on the way (narrow), so the glow can come back; a spread to another enemy restarts it at
--    12 s (long again). A buff taken away early (death, leaving the instance) leaves the text long, so out of combat,
--    with the buff readable and gone, the text is set narrow again, or the slot built anew if the client refuses that.
--  * A frame anchored to the engine's content, and all under it, refuse addon calls in dungeon combat. So `clip` is made
--    with the layout aspect, its glow is sized and its animation (re)started out of combat only, and on/off goes through
--    `switch`, a plain frame above it. The glow area, which the engine's text hangs from, is sized out of combat only.
-- Where the slot cannot be built (no aspect template, no formatter, refused), the plain glow is used, held off by the
-- cast clock alone.

local GATE_FONT = 32
local GATE_PAD = 48
local GATE_NARROW = "."
local GATE_WIDE = string.rep("W", 80) -- some 2400 wide at GATE_FONT: far past the glow, short of GATE_REACH
local GATE_REACH = 4000
local GATE_LAST = 1 -- seconds before the buff ends that the glow may come back
local GATE_SETTLE = 1.5 -- seconds after combat before the clip's frames take calls again
local HEAL_EVERY = 2
local MAX_REBUILDS = 30
local ASPECT_TEMPLATE = "DisableUntrustedLayoutScriptsTemplate"

local gates = {} -- bar button (or a frame of another file, see ns.SetOwnerGlow) -> gate entry, see GateEntry
local owned = {} -- frames of other files that glow through ns.SetOwnerGlow: not bar buttons, so the bar pass leaves them
local lastRestricted = -math.huge
local lastHeal = -math.huge
local rebuilds = 0

local function Restricted()
	if InCombatLockdown() or (UnitAffectingCombat and UnitAffectingCombat("player")) then
		lastRestricted = GetTime()
		return true
	end
	return GetTime() - lastRestricted < GATE_SETTLE
end

-- A frame that may anchor to the engine's text (it carries the engine's layout aspect from birth), and whether it got it.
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

-- GATE_NARROW under GATE_LAST seconds left, GATE_WIDE from there on.
local function GateFormatter()
	if not (C_StringUtil and C_StringUtil.CreateNumericRuleFormatter) then
		return nil
	end
	local R = Enum.NumericRuleFormatRounding
	local rounding = R and R.Down
	local f = C_StringUtil.CreateNumericRuleFormatter()
	local ok = pcall(f.SetBreakpoints, f, {
		{ threshold = 0, format = GATE_NARROW, rounding = rounding },
		{ threshold = GATE_LAST, format = GATE_WIDE, rounding = rounding },
	})
	return ok and f or nil
end

-- The clip over the whole glow area (open): before the slot's text exists.
local function OpenClip(entry)
	entry.clip:ClearAllPoints()
	entry.clip:SetPoint("TOPLEFT", entry.area, "TOPLEFT")
	entry.clip:SetPoint("BOTTOMRIGHT", entry.area, "BOTTOMRIGHT")
end

-- The clip from the text's end to GATE_REACH: over the area only while the text is narrow. The anchor to the text comes
-- last: from then on the clip may refuse calls (in dungeon combat), and this can run in combat.
local function AnchorClip(entry, text)
	entry.clip:ClearAllPoints()
	entry.clip:SetPoint("TOPRIGHT", entry.area, "TOPLEFT", GATE_REACH, 0)
	entry.clip:SetPoint("BOTTOMLEFT", text, "BOTTOMRIGHT")
end

-- Runs in the engine's creation window, the one moment addon code may dress its button (possibly in combat).
local function InitGateButton(entry, slot, button, formatter)
	slot.inits = (slot.inits or 0) + 1
	slot.button = button
	button:SetAllPoints(entry.holder)
	pcall(button.SetMouseClickEnabled, button, false)
	pcall(button.SetMouseMotionEnabled, button, false)
	local carrier = CreateFrame("Frame", nil, button)
	carrier:SetAllPoints(button)
	carrier:EnableMouse(false)
	-- The button takes its duration from a registered cooldown (as BoneShield.lua's REFRESH text); this one draws nothing.
	local cooldown = CreateFrame("Cooldown", nil, button, "CooldownFrameTemplate")
	cooldown:SetAllPoints(button)
	cooldown:SetDrawEdge(false)
	cooldown:SetHideCountdownNumbers(true)
	if cooldown.SetDrawSwipe then
		cooldown:SetDrawSwipe(false)
	end
	if cooldown.SetDrawBling then
		cooldown:SetDrawBling(false)
	end
	cooldown:SetAlpha(0)
	button:SetDurationCooldown(cooldown)
	local text = carrier:CreateFontString(nil, "OVERLAY")
	text:SetFont(ns.DEFAULT_FONT, GATE_FONT, "") -- before the engine writes into it
	text:SetWordWrap(false)
	text:SetJustifyH("LEFT")
	text:SetAlpha(0)
	text:SetPoint("BOTTOMLEFT", entry.area, "BOTTOMLEFT", -GATE_PAD, 0)
	local opts
	if C_DurationUtil and C_DurationUtil.CreateDurationTextBinding then
		local binding = C_DurationUtil.CreateDurationTextBinding()
		binding:SetFormatter(formatter)
		binding:SetUpdateInterval(0.1)
		opts = { binding = binding }
	else
		opts = { textFormatter = formatter }
	end
	button:SetDurationText(text, opts)
	slot.text = text
	AnchorClip(entry, text)
	slot.anchored = true
end

-- The engine slot that holds the buff for one button. Out of combat only (the callers check). A rebuild leaves the old
-- container hidden: frames cannot be destroyed.
local function BuildGateSlot(entry)
	local old = entry.slot
	if old and old.container then
		pcall(old.container.Hide, old.container)
	end
	local slot = { builtAt = date and date("%H:%M:%S") }
	entry.slot = slot
	local okOpen, errOpen = pcall(OpenClip, entry)
	if not okOpen then
		slot.note = "clip reset refused: " .. tostring(errOpen)
		return
	end
	local formatter = GateFormatter()
	if not formatter then
		slot.note = "the client has no number rule formatter, or refused the rule"
		return
	end
	local ok, err = pcall(function()
		if not C_AddOns.IsAddOnLoaded("Blizzard_AuraContainer") then
			C_AddOns.LoadAddOn("Blizzard_AuraContainer")
		end
		local container = CreateFrame("AuraContainer", nil, entry.holder, "CustomAuraContainerTemplate")
		container:SetPoint("CENTER", entry.holder, "CENTER")
		container:SetSize(1, 1)
		container:AddAuraSlot("buffgate", "HELPFUL", {
			candidateFilters = { includeSpellIDs = { [entry.buffID] = true } },
			initializeFrame = function(button)
				local okInit, errInit = pcall(InitGateButton, entry, slot, button, formatter)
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

-- The glow area follows the button's size; the engine's text hangs from it, so only out of combat once it exists.
local function SizeGateArea(entry, button)
	local w, h = button:GetSize()
	local key = ("%.1fx%.1f"):format(w or 0, h or 0)
	if entry.sizeKey == key or (entry.sizeKey and Restricted()) then
		return
	end
	if pcall(entry.area.SetSize, entry.area, (w or 0) * entry.scale, (h or 0) * entry.scale) then
		entry.sizeKey = key
	end
end

local function GateEntry(button, buffID)
	local entry = gates[button]
	if entry then
		return entry
	end
	entry = { buffID = buffID }
	entry.root = CreateFrame("Frame", nil, button)
	entry.root:SetAllPoints(button)
	entry.root:SetFrameLevel(button:GetFrameLevel() + 10)
	entry.area = CreateFrame("Frame", nil, entry.root) -- the glow area; the slot lays its text along it
	entry.area:SetPoint("CENTER", button, "CENTER")
	entry.holder = CreateFrame("Frame", nil, entry.root) -- holds the engine container
	entry.holder:SetAllPoints(button)
	entry.switch = CreateFrame("Frame", nil, entry.root) -- on/off for everything under `clip`
	entry.switch:SetAllPoints(entry.root)
	entry.switch:SetAlpha(0)
	entry.clip, entry.aspect = AspectFrame(entry.switch)
	entry.clip:SetClipsChildren(true)
	entry.glow = CreateFrame("Frame", nil, entry.clip)
	entry.glow:SetAllPoints(entry.area)
	entry.tex, entry.anim, entry.scale = GlowArt(entry.glow)
	entry.anim:Play() -- loops for good: nothing under `clip` may be touched in dungeon combat
	OpenClip(entry)
	entry.sizeKey = nil
	SizeGateArea(entry, button)
	gates[button] = entry
	return entry
end

-- The gate entry for a button, ready to use, or nil (plain glow) plus why.
local function UsableGate(button, buffID)
	local entry = GateEntry(button, buffID)
	if not entry.aspect then
		return nil, "no layout aspect template on this client"
	end
	if not entry.slot and not Restricted() then
		BuildGateSlot(entry)
	end
	local slot = entry.slot
	if not (slot and slot.container) or slot.note then
		return nil
	end
	return entry
end

local function SetGateGlow(entry, on)
	if entry.on ~= on then
		local ok = pcall(entry.switch.SetAlpha, entry.switch, on and 1 or 0)
		if ok then
			entry.on = on
		end
	end
end

-- Spell IDs and names of the abilities gated on a buff now: { ids, names, buffID }, or nil.
local function GatedSpells()
	local gate = ns.GlowBuffGate and ns.GlowBuffGate()
	if not gate then
		return nil
	end
	local ids, names = { [gate.spellID] = true }, {}
	local override = C_Spell.GetOverrideSpell and C_Spell.GetOverrideSpell(gate.spellID)
	if override and not IsSecret(override) then
		ids[override] = true
	end
	local name = C_Spell.GetSpellName(gate.spellID)
	if name and not IsSecret(name) then
		names[name] = true
	end
	return { ids = ids, names = names, buffID = gate.buffID }
end

-- "absent" / "present" while the buff can be read, else nil (in combat, or auras hidden right now).
local function ReadBuff(buffID)
	if Restricted() then
		return nil
	end
	if C_Secrets and C_Secrets.ShouldAurasBeSecret then
		local ok, hidden = pcall(C_Secrets.ShouldAurasBeSecret)
		if not ok or IsSecret(hidden) or hidden then
			return nil
		end
	end
	if not (C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID) then
		return nil
	end
	local ok, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, buffID)
	if not ok then
		return nil
	end
	return aura and "present" or "absent"
end

-- The text's width, or nil when the client will not tell.
local function TextWidth(text)
	local ok, w = pcall(text.GetStringWidth, text)
	if ok and type(w) == "number" and not IsSecret(w) then
		return w
	end
end

-- Out of combat: keeps each gate's glow sized and animated, and with the buff readable and gone, makes sure a buff taken
-- away early did not leave the text long (the clip shut).
local function TendGates()
	if GetTime() - lastHeal < HEAL_EVERY or Restricted() then
		return
	end
	lastHeal = GetTime()
	for button, entry in pairs(gates) do
		SizeGateArea(entry, button)
		local okPlaying, playing = pcall(entry.anim.IsPlaying, entry.anim)
		if okPlaying and not playing then
			pcall(entry.anim.Play, entry.anim)
		end
		local slot = entry.slot
		if slot and slot.text and ReadBuff(entry.buffID) == "absent" then
			local ok, err = pcall(slot.text.SetText, slot.text, GATE_NARROW)
			if ok then
				slot.heal = nil
			else
				slot.heal = "text refused: " .. tostring(err)
				local w = TextWidth(slot.text)
				if (w == nil or w > GATE_PAD) and rebuilds < MAX_REBUILDS then
					rebuilds = rebuilds + 1
					BuildGateSlot(entry)
					entry.slot.heal = ("rebuilt (%d this session): the old text could not be reset"):format(rebuilds)
				end
			end
		end
	end
end

function ns.UpdateGlows()
	Restricted() -- keeps the time combat last held current, for GATE_SETTLE
	local id = GlowingItem()
	local ids, names = ns.ReadyGlowSpells()
	local gated = GatedSpells()
	for button in pairs(glows) do
		if not buttonSource[button] and not owned[button] then
			SetGlow(button, false) -- no longer on any bar
		end
	end
	for button, entry in pairs(gates) do
		if not buttonSource[button] and not owned[button] then
			SetGateGlow(entry, false)
		end
	end
	for button in pairs(buttonSource) do
		local isItem = id ~= nil and buttonItem[button] == id
		local on = isItem or (ids ~= nil and HoldsSpell(button, ids, names))
		local entry = not isItem and gated and HoldsSpell(button, gated.ids, gated.names) and UsableGate(button, gated.buffID)
		if entry then
			SetGlow(button, false)
			SetGateGlow(entry, on)
		else
			if gates[button] then
				SetGateGlow(gates[button], false)
			end
			SetGlow(button, on)
		end
	end
	TendGates()
end

-- The same glow on a frame of another file (the Fiery Brand icon, FieryBrand.lua), which decides `on` itself. With a
-- `buffID`, the client closes it while that buff is on you, as on the bars; where that gate cannot be built yet (in
-- combat before it was, or never on this client), or without a `buffID`, it is the plain glow. Returns "gate" or
-- "plain", for the caller's debug line.
function ns.SetOwnerGlow(owner, on, buffID)
	owned[owner] = true
	local entry = buffID and UsableGate(owner, buffID)
	if entry then
		SetGlow(owner, false)
		SetGateGlow(entry, on)
		return "gate"
	end
	if gates[owner] then
		SetGateGlow(gates[owner], false)
	end
	SetGlow(owner, on)
	return "plain"
end

-- Lines for /mtr glowdebug and the saved snapshot: how each buff gate stands.
local function GateLines()
	local lines = {}
	local gate = ns.GlowBuffGate and ns.GlowBuffGate()
	local n = 0
	for _ in pairs(gates) do
		n = n + 1
	end
	lines[#lines + 1] = ("  buff gate: %s; %d button(s) built; buff now: %s; slot rebuilds this session: %d"):format(
		gate and ("on, spell %d closed while buff %d is on you"):format(gate.spellID, gate.buffID) or "off",
		n, gate and (ReadBuff(gate.buffID) or "hidden") or "-", rebuilds)
	for button, entry in pairs(gates) do
		local slot = entry.slot or {}
		local width = slot.text and TextWidth(slot.text)
		local okPlaying, playing = pcall(entry.anim.IsPlaying, entry.anim)
		lines[#lines + 1] = ("    %s%s: aspect %s; slot %s (built %s), buff seen %d time(s), clip on its text %s; text width %s (narrow < %d = open); glow switch %s, animating %s%s%s"):format(
			button:GetName() or "?", button:IsVisible() and "" or " (hidden)",
			entry.aspect and "yes" or "NO", slot.container and "yes" or "none", tostring(slot.builtAt or "-"),
			slot.inits or 0, tostring(slot.anchored == true),
			slot.text and (width and ("%.0f"):format(width) or "hidden") or "no text yet", GATE_PAD,
			entry.on and "on" or "off", okPlaying and tostring(playing) or "refused",
			slot.note and ("; problem: " .. slot.note) or "", slot.heal and ("; " .. slot.heal) or "")
	end
	return lines
end
ns.GlowGateLines = GateLines

-- The same lines, kept in MonroTrackerDB.glowGateDiag[why] (two seconds after combat ends, and at logout / reload): the
-- user reloads often but seldom runs debug commands.
local function SaveGateLines(why)
	if not (MonroTrackerDB and next(gates)) then
		return
	end
	local ok, lines = pcall(GateLines)
	MonroTrackerDB.glowGateDiag = MonroTrackerDB.glowGateDiag or {}
	MonroTrackerDB.glowGateDiag[why] = { when = date and date("%Y-%m-%d %H:%M:%S"), lines = ok and lines or { tostring(lines) } }
end

do
	local f = CreateFrame("Frame")
	f:RegisterEvent("PLAYER_REGEN_ENABLED")
	f:RegisterEvent("PLAYER_LOGOUT")
	f:SetScript("OnEvent", function(_, event)
		if event == "PLAYER_LOGOUT" then
			SaveGateLines("logout or reload")
		else
			lastRestricted = GetTime()
			C_Timer.After(2, function()
				SaveGateLines("after combat")
			end)
		end
	end)
end

-- /mtr glowdebug: why the trinket and the Glow page's abilities are or are not glowing, and which buttons hold them.
function ns.GlowDebug()
	Rescan()
	local id = ns.db.trinketItemID
	ns.Print("glow debug")
	print(("  trinket: %s (%s)"):format(id and (C_Item.GetItemNameByID(id) or "?") or "none", tostring(id)))
	local glowing, reason = GlowingItem()
	print(("  should glow: %s - %s"):format(glowing and "yes" or "no", reason))
	local counts, matches = {}, {}
	for button, source in pairs(buttonSource) do
		counts[source] = (counts[source] or 0) + 1
		if id and buttonItem[button] == id then
			matches[#matches + 1] = ("%s [%s]%s"):format(button:GetName() or "?", source, button:IsVisible() and "" or " (hidden)")
		end
	end
	local parts = {}
	for source, n in pairs(counts) do
		parts[#parts + 1] = ("%s %d"):format(source, n)
	end
	print("  buttons scanned: " .. (#parts > 0 and table.concat(parts, ", ") or "none"))
	print("  buttons with the trinket: " .. (#matches > 0 and table.concat(matches, ", ") or "none found"))

	if ns.IsDeathKnight() then
		local inDecay, source = ns.InDeathAndDecay()
		print(("  Heart Strike in Death and Decay: %s; in Death and Decay: %s (%s)"):format(ns.db.dkHeartStrikeDecay and "on" or "off",
			inDecay and "yes" or "no", source))
	elseif ns.IsDemonHunter() then
		local up, source = ns.FieryBrandUp()
		print(("  Fiery Brand held off while a brand is up: %s, %s s after each cast; brand up: %s (%s)"):format(
			ns.db.dhFieryBrandHold and "on" or "off", tostring(ns.db.dhFieryBrandHoldSeconds), up and "yes" or "no", source))
		local metaUp, metaSource = ns.MetamorphosisUp()
		print(("  Metamorphosis held off while it is up: %s; Metamorphosis up: %s (%s)"):format(ns.db.dhMetaHold and "on" or "off",
			metaUp and "yes" or "no", metaSource))
		local hidden, seen = ns.HiddenCasts()
		print(("  your casts since login: %d, %d of them with the spell ID hidden (those cannot start the cast clocks)"):format(
			seen, hidden))
		for _, line in ipairs(GateLines()) do
			print(line)
		end
	end

	local list = ns.GlowList()
	print(("  ability glow: %s, %d abilities"):format(ns.db.glowEnabled and "on" or "off", #list))
	for i, entry in ipairs(list) do
		local sid = entry.spellID
		local held = {}
		local ids, names = { [sid] = true }, { [C_Spell.GetSpellName(sid) or "?"] = true }
		for button in pairs(buttonSource) do
			if HoldsSpell(button, ids, names) then
				held[#held + 1] = ("%s [%s]%s"):format(button:GetName() or "?", buttonSource[button], button:IsVisible() and "" or " (hidden)")
			end
		end
		print(("  %d. %s (%d): %s, state %s; buttons: %s"):format(i, C_Spell.GetSpellName(sid) or "?", sid,
			entry.enabled and "on" or "off", ns.SpellState(sid), #held > 0 and table.concat(held, ", ") or "none found"))
		local charges = ns.ChargeNote and ns.ChargeNote(sid)
		if charges then
			print("     " .. charges)
		end
		if ns.GlowCostNote then
			print("     " .. ns.GlowCostNote(sid))
		end
	end
	ns.UpdateGlows()
end

function ns.InitTrinketGlow()
	local events = CreateFrame("Frame")
	events:RegisterEvent("PLAYER_ENTERING_WORLD")
	events:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
	events:RegisterEvent("ACTIONBAR_SLOT_CHANGED")
	events:RegisterEvent("ACTIONBAR_PAGE_CHANGED")
	events:RegisterEvent("UPDATE_BONUS_ACTIONBAR")
	events:RegisterEvent("UPDATE_SHAPESHIFT_FORM")
	events:RegisterEvent("UPDATE_MACROS")
	events:SetScript("OnEvent", QueueRescan)
	-- Gaining or spending the power an ability costs: update at once rather than on the next tick.
	local usable = CreateFrame("Frame")
	usable:RegisterEvent("SPELL_UPDATE_USABLE")
	usable:SetScript("OnEvent", function()
		ns.UpdateGlows()
	end)
	C_Timer.NewTicker(0.25, ns.UpdateGlows)
	C_Timer.NewTicker(RESCAN_INTERVAL, QueueRescan)
	QueueRescan()
end
