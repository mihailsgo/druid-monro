local ADDON_NAME, ns = ...

-- Demon Hunter: a big Consume Magic icon in the middle of the screen while an enemy in the pull carries a buff you can
-- remove and Consume Magic is ready (asked for 2026-12-24), plus a small one beside that enemy's nameplate, so you know
-- which one to use it on. No target is needed.
--
-- In dungeon combat an addon may not read an enemy's buffs at all, so it never learns that a buff is there. The game can
-- still draw something while one is: an engine aura container pointed at a unit, with a slot that takes only buffs passing
-- a filter, shows its button exactly while the unit has such a buff (Plater's dispel glow is the same slot). So:
--  * Every enemy nameplate in the fight has two containers. The button of the first lies over one common place in the
--    middle of the screen, whichever nameplate it belongs to: with one or five such enemies the icon looks the same. The
--    second one's button lies beside the nameplate. Both carry the Consume Magic icon, not the buff's.
--  * The filter is the game's own "you can remove it" (RAID_PLAYER_DISPELLABLE). Asking for Magic buffs or for certain
--    spells does not work here: both are compared with buff data that is hidden on enemies in a dungeon. So the icon shows
--    for every buff the game says you can remove, not only for the ones listed at DUNGEONS.
--  * "Ready" is the alpha of the frame that holds all the containers: the engine's buttons refuse addon calls in combat,
--    a plain parent of theirs does not. Whether Consume Magic is on cooldown is told even in combat. Out of combat that
--    alpha is always 0.
--  * A container only sees the nameplate's token ("nameplate7"), and tokens are handed on to other mobs, so it is pointed
--    at nobody and back each time a nameplate appears.
--  * A container without a mob is switched off and hidden (Park). Left on, the icon lit up at the entrance of Kings' Rest
--    with nobody to fight (2026-12-25): pointed at "none" it probably hears of everyone's buffs. Switching off alone is
--    not enough, a slot then keeps its last state (Plater notes the same), and only showing a container makes the game
--    read its unit's buffs at once: after an addon's SetUnit it may wait for the next change (MiniAuras).
-- Enemies need their nameplate shown. Mobs that are not in the fight are left out, so packs further on do not count.

local CONSUME_MAGIC = 278326
local COOLDOWN = 10 -- seconds
local NO_UNIT = "none"
local MAX_PLATES = 40
local TICK = 0.1
local BUILD_RETRY = 5 -- seconds before a refused build is tried again
local SLOT = "consumemagic"
local BIG_EDGE, MARK_EDGE = 4, 3 -- px, the pulsing border
local EDGE_COLOR = { 0.85, 0.35, 1 }
local FALLBACK_ICON = "Interface\\Icons\\Spell_Shadow_ManaBurn"
local MAX_CASTS = 20 -- kept in the saved record

-- Where the top Vengeance players use it (60 runs at +20 to +24, 2026-12-24), by instance ID.
local DUNGEONS = {
	[1762] = "Kings' Rest", -- Bound by Shadow (Minion of Zul), Captain's Bulwark (King Rahu'ai's pack)
	[1877] = "Temple of Sethraliss", -- Accumulate Charge (Agitated Nimbus)
	[2521] = "Ruby Life Pools", -- Blaze of Glory (Ashseer Flamelasher), Stormcloud Barrier (Primal Thundercloud)
}
ns.CONSUME_PLACES = {
	{ key = "best", name = "Kings' Rest, Sethraliss, Ruby" },
	{ key = "all", name = "Every dungeon" },
}
ns.CONSUME_FILTERS = {
	{ key = "mine", name = "Buffs I can remove" },
	{ key = "any", name = "Any removable buff" },
}
local FILTERS = {
	mine = "HELPFUL|RAID_PLAYER_DISPELLABLE|INCLUDE_NAME_PLATE_ONLY",
	any = "HELPFUL|DISPELLABLE|INCLUDE_NAME_PLATE_ONLY",
}

local kit -- ns.VengeanceKit: helpers shared with Vengeance.lua (loaded first)
local frame, unlockBg, preview, gate
local tokens, tokenIndex = {}, {}
for i = 1, MAX_PLATES do
	tokens[i] = "nameplate" .. i
	tokenIndex[tokens[i]] = i
end
local entries = {} -- token index -> { big, mark = containers, holder = the marker's place, bound }
local builtFilter -- the filter the entries were made with
local known, place, active = false, nil, false
local lookKey
local buildError, buildFailedAt
local offSince -- when Consume Magic was first seen on cooldown
local diag = { built = 0, buttons = 0, binds = 0, refused = 0, readings = {}, casts = {} }

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v)
end

local function Refused(err)
	diag.refused = diag.refused + 1
	diag.lastRefusal = IsSecret(err) and "(hidden)" or tostring(err)
end

local function Try(fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok then
		Refused(err)
	end
	return ok
end

local function IconTexture()
	return C_Spell.GetSpellTexture(CONSUME_MAGIC) or FALLBACK_ICON
end

-- Consume Magic is a talent. Only a yes from the client counts: without it the icon would ask for a missing button.
local function ReadKnown()
	if IsPlayerSpell and IsPlayerSpell(CONSUME_MAGIC) then
		return true
	end
	if C_SpellBook and C_SpellBook.IsSpellKnown then
		local ok, yes = pcall(C_SpellBook.IsSpellKnown, CONSUME_MAGIC)
		return ok and yes == true
	end
	return false
end

-- The name of the dungeon you are in when the icon is wanted there, else nil.
local function ReadPlace()
	local name, kind, _, _, _, _, _, id = GetInstanceInfo()
	if kind ~= "party" then
		return nil
	end
	return DUNGEONS[id] or (ns.db.cmWhere == "all" and name) or nil
end

-- The icon and its pulsing border, on `parent`. Returns the pulse.
local function Draw(parent, edge)
	local tex = parent:CreateTexture(nil, "ARTWORK")
	tex:SetAllPoints(parent)
	tex:SetTexCoord(0.07, 0.93, 0.07, 0.93)
	tex:SetTexture(IconTexture())
	local ring = CreateFrame("Frame", nil, parent)
	ring:SetAllPoints(parent)
	ring:EnableMouse(false)
	local function Edge(p1, p2, w, h)
		local t = ring:CreateTexture(nil, "OVERLAY")
		t:SetColorTexture(EDGE_COLOR[1], EDGE_COLOR[2], EDGE_COLOR[3], 1)
		t:SetPoint(p1)
		t:SetPoint(p2)
		if w then
			t:SetWidth(w)
		else
			t:SetHeight(h)
		end
	end
	Edge("TOPLEFT", "TOPRIGHT", nil, edge)
	Edge("BOTTOMLEFT", "BOTTOMRIGHT", nil, edge)
	Edge("TOPLEFT", "BOTTOMLEFT", edge, nil)
	Edge("TOPRIGHT", "BOTTOMRIGHT", edge, nil)
	local pulse = ring:CreateAnimationGroup()
	pulse:SetLooping("BOUNCE")
	local fade = pulse:CreateAnimation("Alpha")
	fade:SetFromAlpha(1)
	fade:SetToAlpha(0.25)
	fade:SetDuration(0.4)
	fade:SetSmoothing("IN_OUT")
	return pulse
end

-- Runs when the engine makes a slot's button, the only moment addon code may touch it. `area` is the frame of ours it
-- covers.
local function InitButton(button, area, edge)
	diag.buttons = diag.buttons + 1
	button:SetAllPoints(area)
	-- The game's buttons take mouse clicks: in the middle of the screen that would swallow targeting and camera turns.
	pcall(button.SetMouseClickEnabled, button, false)
	pcall(button.SetMouseMotionEnabled, button, false)
	-- The button is made for the buff's icon; ours is drawn instead, so its own stays invisible.
	local own = button:CreateTexture(nil, "BACKGROUND")
	own:SetPoint("CENTER")
	own:SetSize(1, 1)
	own:SetAlpha(0)
	button:SetIcon(own)
	kit.HandOverGroups({}, button, { Draw(button, edge) })
end

-- Every call on its own: one the client refuses must not cost the others.
local function Park(container)
	Try(container.SetEnabled, container, false)
	Try(container.Hide, container)
	Try(container.SetUnit, container, NO_UNIT)
end

-- Shown last: that is what makes the game read the buffs the mob already has.
local function Watch(container, unit)
	Try(container.SetUnit, container, unit)
	Try(container.SetEnabled, container, true)
	Try(container.Show, container)
end

local function BuildContainer(area, filter, edge)
	local c = CreateFrame("AuraContainer", nil, gate, "CustomAuraContainerTemplate")
	Park(c)
	c:SetPoint("CENTER", area, "CENTER")
	c:SetSize(1, 1)
	c:AddAuraSlot(SLOT, filter, {
		initializeFrame = function(button)
			local ok, err = pcall(InitButton, button, area, edge)
			if not ok then
				buildError = tostring(err)
			end
		end,
	})
	return c
end

local function Build(i)
	local now = GetTime()
	if buildFailedAt and now - buildFailedAt < BUILD_RETRY then
		return nil
	end
	local entry = {}
	local ok, err = pcall(function()
		if not C_AddOns.IsAddOnLoaded("Blizzard_AuraContainer") then
			C_AddOns.LoadAddOn("Blizzard_AuraContainer")
		end
		entry.big = BuildContainer(frame, FILTERS[builtFilter], BIG_EDGE)
		entry.holder = CreateFrame("Frame", nil, gate)
		entry.holder:SetSize(ns.db.cmMarkerSize, ns.db.cmMarkerSize)
		entry.holder:SetPoint("CENTER", UIParent, "BOTTOMLEFT", -200, -200)
		entry.mark = BuildContainer(entry.holder, FILTERS[builtFilter], MARK_EDGE)
	end)
	if not ok then
		buildError, buildFailedAt = tostring(err), now
		if entry.big then
			pcall(entry.big.Hide, entry.big)
		end
		return nil
	end
	diag.built = diag.built + 1
	entries[i] = entry
	return entry
end

local function Bind(entry, unit)
	if entry.bound then
		return
	end
	entry.bound = true
	diag.binds = diag.binds + 1
	Watch(entry.big, unit)
	if not ns.db.cmMarker then
		return
	end
	local okPlate, plate = pcall(C_NamePlate.GetNamePlateForUnit, unit)
	if not okPlate or not plate then
		return
	end
	local a = ns.MARKER_ANCHORS[ns.db.cmMarkerSide] or ns.MARKER_ANCHORS.left
	if Try(function()
		entry.holder:ClearAllPoints()
		entry.holder:SetPoint(a[1], plate, a[2], a[3], a[4])
	end) then
		Watch(entry.mark, unit)
	end
end

local function Unbind(entry)
	if not entry or not entry.bound then
		return
	end
	entry.bound = nil
	Park(entry.big)
	Park(entry.mark)
end

local function UnbindAll()
	for _, entry in pairs(entries) do
		Unbind(entry)
	end
end

-- An enemy that is part of the fight. An answer the client hides counts as yes: better an icon too many than none.
local function InPull(unit)
	if not UnitExists(unit) then
		return false
	end
	local attackable, dead, fighting = UnitCanAttack("player", unit), UnitIsDead(unit), UnitAffectingCombat(unit)
	return (IsSecret(attackable) or attackable) and (IsSecret(dead) or not dead) and (IsSecret(fighting) or fighting)
			and true or false
end

local function UpdateToken(i, fighting)
	local entry = entries[i]
	if not (fighting and InPull(tokens[i])) then
		Unbind(entry)
		return false
	end
	entry = entry or Build(i)
	if entry then
		Bind(entry, tokens[i])
	end
	return true
end

-- The alpha for "Consume Magic is ready" (secret when the client gives only the time left), and how it was told.
local function ReadyAlpha(now)
	local r = kit.CooldownReading(CONSUME_MAGIC)
	if r == true then
		if not offSince or now - offSince > COOLDOWN + 0.5 then
			offSince = now
		end
		return 0, "on cooldown"
	end
	if r == "gcd" and offSince and now - offSince < COOLDOWN then
		return 0, "global cooldown, its own not over"
	end
	if r ~= nil and type(r) ~= "boolean" and type(r) ~= "string" then
		return r:EvaluateRemainingDuration(kit.CooldownTimeCurve(false, kit.GCD_LONGEST)), "time left (hidden)"
	end
	offSince = nil
	return 1, r == nil and "unknown, taken as ready" or "ready"
end

local function FeedGate()
	if not active or ns.IsPreview() then
		gate:SetAlpha(0)
		return
	end
	local alpha, how = ReadyAlpha(GetTime())
	diag.ready = how
	if ns.InCombat() then
		gate:SetAlpha(alpha) -- may be secret: only handed on, never tested
		diag.readings[how] = (diag.readings[how] or 0) + 1
	else
		gate:SetAlpha(0)
	end
end

local function Update()
	FeedGate()
	if not active then
		return
	end
	local fighting = ns.InCombat()
	for i = 1, MAX_PLATES do
		UpdateToken(i, fighting)
	end
	if fighting then
		return
	end
	-- Between fights, one more nameplate's icons at a time, so a pull finds them ready.
	for i = 1, MAX_PLATES do
		if not entries[i] then
			Build(i)
			return
		end
	end
end

local function RefreshState()
	known = ReadKnown()
	place = ReadPlace()
	active = ns.db.cmEnabled and known and place ~= nil
	if not active then
		UnbindAll()
	end
end

function ns.ApplyConsumeMagic()
	if not frame then
		return
	end
	local db = ns.db
	local filter = FILTERS[db.cmFilter] and db.cmFilter or "mine"
	local key = table.concat({ db.cmSize, db.cmX, db.cmY, tostring(db.cmMarker), db.cmMarkerSize, db.cmMarkerSide, filter }, " ")
	if lookKey ~= key then
		-- Nothing is drawn while things move; the next tick points the containers at their enemies again.
		UnbindAll()
		if builtFilter ~= filter then
			-- A slot's filter is fixed: the old containers stay behind, pointed at nobody (frames cannot be destroyed).
			wipe(entries)
			builtFilter, buildFailedAt = filter, nil
		end
		local ok = Try(frame.SetSize, frame, db.cmSize, db.cmSize) and Try(ns.PlaceFrame, frame, "cmX", "cmY")
		for _, entry in pairs(entries) do
			ok = Try(entry.holder.SetSize, entry.holder, db.cmMarkerSize, db.cmMarkerSize) and ok
		end
		lookKey = ok and key or nil -- refused (in combat): tried again on the next apply
	end
	frame:EnableMouse(ns.unlocked and db.cmEnabled and true or false)
	unlockBg:SetShown(ns.unlocked and db.cmEnabled and true or false)
	preview:SetShown(ns.IsPreview() and db.cmEnabled and true or false)
	RefreshState()
	FeedGate()
end

local function SaveRecord()
	if diag.binds == 0 and not buildError then
		return
	end
	MonroTrackerDB.consumeDiag = {
		when = date("%Y-%m-%d %H:%M:%S"), known = known, place = place, filter = builtFilter, built = diag.built,
		buttons = diag.buttons, binds = diag.binds, refused = diag.refused, lastRefusal = diag.lastRefusal,
		buildError = buildError, readings = diag.readings, casts = diag.casts,
	}
end

function ns.InitConsumeMagic()
	if frame then
		return
	end
	kit = ns.VengeanceKit
	-- The spot in the middle: the big icon's button covers it. It holds only the preview and the unlock background, kept
	-- behind the settings window (HIGH) like every other element's; the live icon is on the gate below.
	frame = CreateFrame("Frame", "MonroTrackerConsumeMagic", UIParent)
	frame:SetFrameStrata("MEDIUM")
	ns.MakeDraggable(frame, "cmX", "cmY")
	unlockBg = kit.UnlockBg(frame)
	preview = CreateFrame("Frame", nil, frame)
	preview:SetAllPoints()
	Draw(preview, BIG_EDGE):Play()
	preview:Hide()
	-- Holds everything the engine draws; its alpha is "in combat and Consume Magic is ready".
	gate = CreateFrame("Frame", nil, UIParent)
	gate:SetAllPoints(UIParent)
	gate:SetFrameStrata("HIGH")
	gate:EnableMouse(false)
	gate:SetAlpha(0)

	local events = CreateFrame("Frame")
	for _, event in ipairs({ "PLAYER_ENTERING_WORLD", "ZONE_CHANGED_NEW_AREA", "SPELLS_CHANGED", "TRAIT_CONFIG_UPDATED",
		"NAME_PLATE_UNIT_ADDED", "NAME_PLATE_UNIT_REMOVED", "SPELL_UPDATE_COOLDOWN", "PLAYER_REGEN_ENABLED", "PLAYER_LOGOUT" }) do
		events:RegisterEvent(event)
	end
	events:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
	events:SetScript("OnEvent", kit.Guard("Consume Magic icon", function(_, event, unit, _, spellID)
		if event == "NAME_PLATE_UNIT_ADDED" or event == "NAME_PLATE_UNIT_REMOVED" then
			local i = tokenIndex[unit]
			if i then
				Unbind(entries[i]) -- the token now belongs to another mob, or to none
				if active and event == "NAME_PLATE_UNIT_ADDED" then
					UpdateToken(i, ns.InCombat())
				end
			end
		elseif event == "SPELL_UPDATE_COOLDOWN" then
			FeedGate()
		elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
			if not IsSecret(spellID) and spellID == CONSUME_MAGIC then
				diag.casts[#diag.casts + 1] = date("%H:%M:%S")
				if #diag.casts > MAX_CASTS then
					table.remove(diag.casts, 1)
				end
			end
		elseif event == "PLAYER_REGEN_ENABLED" or event == "PLAYER_LOGOUT" then
			SaveRecord()
		else
			RefreshState()
		end
	end))
	C_Timer.NewTicker(TICK, kit.Guard("Consume Magic icon (timer)", Update))
end

-- For the settings page: whether you have the talent.
function ns.KnowsConsumeMagic()
	return ReadKnown()
end

-- /mtr vengeancedebug. `Show` turns a possibly hidden value into text; `out` takes each line.
function ns.ConsumeMagicDebug(Show, out)
	if not frame then
		out("  Consume Magic icon: not created")
		return
	end
	out(("  Consume Magic icon: %s, talent known %s, dungeon %s; now %s (%s), alpha %s"):format(ns.db.cmEnabled and "on" or "off",
		tostring(known), tostring(place or "not one it is on for"), active and "watching" or "asleep", tostring(diag.ready),
		Show(gate:GetAlpha())))
	local bound = {}
	for i, entry in pairs(entries) do
		if entry.bound then
			bound[#bound + 1] = i
		end
	end
	out(("    filter %s; nameplates prepared %d, buttons made %d; watched now: %s; calls refused %d%s; problem: %s"):format(
		tostring(builtFilter), diag.built, diag.buttons, #bound > 0 and table.concat(bound, ", ") or "none", diag.refused,
		diag.lastRefusal and (" (last: " .. diag.lastRefusal .. ")") or "", tostring(buildError)))
end
