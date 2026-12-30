local ADDON_NAME, ns = ...

-- The abilities (per class) whose action-bar buttons glow while the ability can be used. Drawing the glow and finding the
-- buttons is TrinketGlow.lua; the cooldown / charge belief is Tracker.lua's.

local function ClassToken()
	return select(2, UnitClass("player"))
end

-- This class's list: { { spellID = n, enabled = bool }, ... }. Kept per class: a character's settings start as
-- a copy of the set all characters once shared (CharacterSettings in Core.lua), other classes' lists included.
function ns.GlowList()
	local all = ns.db.glowSpells
	local class = ClassToken()
	if not all[class] then
		all[class] = {}
	end
	return all[class]
end

-- Adds an ability by name or ID. Returns spellID, or nil plus a reason.
function ns.AddGlowSpell(input)
	local id = ns.ResolveSpell(input)
	if not id then
		return nil, "notfound"
	end
	local list = ns.GlowList()
	for _, entry in ipairs(list) do
		if entry.spellID == id then
			return id, "duplicate"
		end
	end
	list[#list + 1] = { spellID = id, enabled = true }
	return id
end

function ns.GlowSpellIDs()
	local ids = {}
	for _, entry in ipairs(ns.GlowList()) do
		ids[#ids + 1] = entry.spellID
	end
	return ids
end

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v)
end

-- Blood Death Knight: Heart Strike hits up to 5 targets while the Death and Decay buff (188290) is on you, so it glows then.
local HEART_STRIKE = 206930
local DND_BUFF = 188290
local DND_CAST = 43265
local DND_DURATION = 10
local dndUntil = 0 -- end of the last Death and Decay we cast, for when the client will not show the buff
local dndAuraSeen = false -- the buff has been readable at least once, so its absence can be believed out of combat
local dndAuraSeenRestricted = false -- the same in combat, where the client normally hides it

-- Vengeance Demon Hunter: Fiery Brand does not glow while the Fiery Brand buff (207771, the defensive) is on us. A second
-- brand on the same enemy restarts it and the time left is lost (combat logs 2026-12-15: recasts at 13:37:17 and 14:57:03,
-- each about 11.5 s into a brand, then lasted 12.5 and 16.9 s, as long as a fresh one), and the buff on us restarts at
-- 12 s with every brand: a cast, or a Burning Alive spread to the next enemy, one a second while there is one in reach.
-- What counts is the buff (user, 2026-12-17: "my goal is to track the buff on me because it's my defensive"), not the
-- brands on enemies, which Charred Flesh keeps up longer (17.5 s at the median in that day's keys, up to 25 s).
-- The buff is hidden in combat. Two things stand in for it there:
--  * TrinketGlow.lua's buff gate: an engine aura slot that the client itself fills while the buff is on us closes the
--    glow of the Fiery Brand buttons. That follows the spreads too (the buff outlived a single cast by 12-30 s in the
--    2026-12-17 keys, over a minute with recasts), which no timer can.
--  * The cast clock below: each cast holds the glow off for dhFieryBrandHoldSeconds (12, the buff's own length). It is
--    what counts where the gate could not be built, and a cast's own 12 s are covered twice over.
-- Whenever the buff can be read (out of combat), it is believed directly.
local FIERY_BRAND = 204021
local FIERY_BRAND_BUFF = 207771
local DEFAULT_BRAND_HOLD = 12
local brandUntil = 0 -- end of the hold after the last Fiery Brand we cast
local brandSource = "cast" -- what started the clock: "cast" or "charge spent"
local brandCastAt = 0 -- when a cast with a readable spell ID last started it
local brandStartAt = 0 -- when the clock last started, by either

-- Seconds the glow stays off after each brand (the Glow page's setting).
local function BrandHold()
	local s = tonumber(ns.db and ns.db.dhFieryBrandHoldSeconds) or DEFAULT_BRAND_HOLD
	return math.max(1, s)
end

local function StartBrandClock(source)
	local now = GetTime()
	brandUntil, brandSource, brandStartAt = now + BrandHold(), source, now
	if source == "cast" then
		brandCastAt = now
	end
end

-- In a raid boss fight the clock never started (screenshot 2026-12-16 13:16:09, The Lost Explorers, heroic: Fiery Brand
-- lit 5 s after a cast). Boss fights hide more than other combat, most likely the spell ID of our own casts. Whether
-- Fiery Brand is recharging is still told (isActive, not secret), so a recharge starting also starts the clock: that is
-- a brand cast from full charges. A cast from the last charge leaves the recharge running and is not seen this way, but
-- then no charge is left to glow until the recharge ends.
-- As combat starts the client can report a running recharge as stopped. That "stopped" is not believed (as in Tracker.lua),
-- so the recharge showing up again, as when combat ends, is not taken for a brand.
local brandRecharging -- the last isActive reading (nil = unknown)
local brandRestricted -- ns.Restricted() at that reading
local brandSuspect = false -- the recharge was last seen stopping just as combat started or ended

local function WatchBrandCharges()
	local ok, info = pcall(C_Spell.GetSpellCharges, FIERY_BRAND)
	local active = ok and info and info.isActive
	if active == nil or IsSecret(active) then
		brandRecharging, brandSuspect = nil, false
		return
	end
	local restricted = ns.Restricted()
	if brandRecharging and not active then
		brandSuspect = brandRestricted ~= restricted
	elseif active and brandRecharging == false then
		if not brandSuspect and GetTime() - brandCastAt > 1 then
			StartBrandClock("charge spent")
		end
		brandSuspect = false
	end
	brandRecharging, brandRestricted = active, restricted
end

-- Casts of ours seen, and how many came with the spell ID hidden (for /mtr glowdebug).
local castsSeen, castsHidden = 0, 0

-- Vengeance Demon Hunter: Metamorphosis does not glow while it is already up. A paid one cast on top restarts it at 20 s
-- and the time left is lost; a free one (Untethered Rage, 10 s) adds its 10 s on top (combat logs 2026-12-15). The buff
-- (187827, the spell's own ID) is hidden in combat, so each cast also counts as 10 s more, added on top of what is
-- left, like a free one. A paid one lasts 20 s but starts the cooldown, which keeps it off the ready glow anyway; a free
-- one leaves the cooldown alone, so without this the ready glow lit Metamorphosis all through a free one (screenshot
-- 2026-12-16). Vengeance.lua's low-Voidfall Metamorphosis glow uses the same clock.
local METAMORPHOSIS = 187827
local METAMORPHOSIS_SHARED = 191427 -- the Havoc ID some bars store
local META_FREE_LENGTH = 10
local metaUntil = 0 -- end of the Metamorphosis our own casts account for

local function OnCast(spellID)
	castsSeen = castsSeen + 1
	if IsSecret(spellID) then
		castsHidden = castsHidden + 1
		return
	end
	if spellID == DND_CAST then
		dndUntil = GetTime() + DND_DURATION
	elseif spellID == FIERY_BRAND then
		StartBrandClock("cast")
	elseif spellID == METAMORPHOSIS or spellID == METAMORPHOSIS_SHARED then
		metaUntil = math.max(metaUntil, GetTime()) + META_FREE_LENGTH
	end
end

local function WatchCharges()
	if ns.IsDemonHunter and ns.IsDemonHunter() and C_Spell.GetSpellCharges then
		WatchBrandCharges()
	end
end

local castEvents = CreateFrame("Frame")
castEvents:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
castEvents:RegisterEvent("SPELL_UPDATE_CHARGES")
castEvents:RegisterEvent("SPELL_UPDATE_COOLDOWN")
castEvents:SetScript("OnEvent", function(_, event, _, _, spellID)
	if event == "UNIT_SPELLCAST_SUCCEEDED" then
		OnCast(spellID)
	end
	WatchCharges()
end)
C_Timer.NewTicker(0.25, WatchCharges) -- a recharge starting is not always announced by an event

-- "N of M" casts of ours seen with the spell ID hidden (for /mtr glowdebug).
function ns.HiddenCasts()
	return castsHidden, castsSeen
end

-- Seconds of Metamorphosis our casts still account for (0 when none).
function ns.MetaClockLeft()
	return math.max(0, metaUntil - GetTime())
end

-- true/false, plus where the answer came from (for the debug commands).
function ns.MetamorphosisUp()
	if C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID then
		local ok, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, METAMORPHOSIS)
		if ok and aura then
			return true, "buff"
		end
	end
	local left = ns.MetaClockLeft()
	if left > 0 then
		return true, ("our casts, %.1f s left"):format(left)
	end
	return false, "no Metamorphosis of ours"
end

-- true/false, plus where the answer came from (for /mtr glowdebug).
function ns.FieryBrandUp()
	if C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID then
		local ok, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, FIERY_BRAND_BUFF)
		if ok and aura then
			return true, "buff"
		end
	end
	local now = GetTime()
	local left = brandUntil - now
	if left > 0 then
		return true, ("%s %.1f s ago, held for %.1f s more"):format(brandSource, now - brandStartAt, left)
	end
	return false, "no brand of ours"
end

-- The ability whose bar glow TrinketGlow.lua closes while a buff of ours is up (the client decides, so it works in
-- combat, where the buff is hidden): { spellID, buffID }, or nil when none should be.
local BRAND_GATE = { spellID = FIERY_BRAND, buffID = FIERY_BRAND_BUFF }
function ns.GlowBuffGate()
	local db = ns.db
	if db and db.glowEnabled and db.dhFieryBrandHold and ns.IsDemonHunter and ns.IsDemonHunter() then
		return BRAND_GATE
	end
end

-- Abilities held off the glow while their effect is still up (pressing again would only restart it).
local function HeldOff(spellID)
	if not ns.IsDemonHunter() then
		return false
	end
	if spellID == FIERY_BRAND then
		return ns.db.dhFieryBrandHold and (ns.FieryBrandUp())
	end
	if spellID == METAMORPHOSIS or spellID == METAMORPHOSIS_SHARED then
		return ns.db.dhMetaHold and (ns.MetamorphosisUp())
	end
	return false
end

-- true/false, plus where the answer came from (for /mtr glowdebug).
function ns.InDeathAndDecay()
	if C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID then
		local ok, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, DND_BUFF)
		if ok and aura then
			dndAuraSeen = true
			dndAuraSeenRestricted = dndAuraSeenRestricted or ns.Restricted()
			return true, "buff"
		end
	end
	if dndAuraSeenRestricted or (dndAuraSeen and not ns.Restricted()) then
		return false, "no buff"
	end
	if GetTime() < dndUntil then
		return true, "cast timer (the buff is not readable)"
	end
	return false, "no buff"
end

local function HeartStrikeInDecay()
	if IsPlayerSpell and not IsPlayerSpell(HEART_STRIKE) then
		return false
	end
	if C_Spell.IsSpellUsable then
		local ok, usable = pcall(C_Spell.IsSpellUsable, HEART_STRIKE)
		if ok and not IsSecret(usable) and usable == false then
			return false -- no rune or runic power for it
		end
	end
	return (ns.InDeathAndDecay())
end

-- Abilities with a cost glow only while you can pay it (Chaos Nova: 25 Fury, combat log 2026-12-17; the user saw it lit
-- without the Fury for it). The client still answers C_Spell.IsSpellUsable in combat: ButtonForge, LibActionButton and
-- EllesmereUI bars test it directly to colour their buttons. If it ever comes back hidden, the cost is compared with your
-- power when both can be read; when neither can, the cost is not checked and the ability glows as before.

local function CurrentSpell(spellID)
	local override = C_Spell.GetOverrideSpell and C_Spell.GetOverrideSpell(spellID)
	if override and not IsSecret(override) then
		return override
	end
	return spellID
end

-- The spell's costs as { { need, powerType, label } }, or nil when they cannot be read.
local function Costs(id)
	if not C_Spell.GetSpellPowerCost then
		return nil
	end
	local ok, costs = pcall(C_Spell.GetSpellPowerCost, id)
	if not ok or type(costs) ~= "table" then
		return nil
	end
	local list = {}
	local readable = pcall(function()
		for _, c in ipairs(costs) do
			local need = c.minCost or c.cost or 0
			local needsAura = c.requiredAuraID and c.requiredAuraID ~= 0 and not c.hasRequiredAura
			if need > 0 and not needsAura then
				list[#list + 1] = { need = need, powerType = c.type, label = _G[c.name or ""] or c.name or "power" }
			end
		end
	end)
	return readable and list or nil
end

-- "25 Fury", "no cost", or nil when the cost cannot be read.
local function CostText(id)
	local costs = Costs(id)
	if not costs then
		return nil
	end
	local parts = {}
	if not pcall(function()
		for _, c in ipairs(costs) do
			parts[#parts + 1] = ("%d %s"):format(c.need, c.label)
		end
	end) then
		return nil
	end
	return #parts > 0 and table.concat(parts, " + ") or "no cost"
end

-- true (can pay) / false (cannot), plus how that was decided.
local function CanPay(spellID)
	local id = CurrentSpell(spellID)
	if C_Spell.IsSpellUsable then
		local ok, usable, noPower = pcall(C_Spell.IsSpellUsable, id)
		if ok and not IsSecret(usable) and not IsSecret(noPower) then
			if noPower then
				return false, "not enough (the client's usable check)"
			end
			return true, "enough (the client's usable check)"
		end
	end
	local costs = Costs(id)
	if costs then
		local compared, short = pcall(function()
			for _, c in ipairs(costs) do
				if UnitPower("player", c.powerType) < c.need then
					return true
				end
			end
			return false
		end)
		if compared and short == true then
			return false, "not enough (cost compared with your power)"
		elseif compared and short == false then
			return true, "enough (cost compared with your power)"
		end
	end
	return true, "your power is hidden, so the cost is not checked"
end

-- Ready on its cooldown but held back by the cost check (for the Glow page's status column).
function ns.GlowShortOfCost(spellID)
	return ns.db.glowNeedsPower and not (CanPay(spellID))
end

-- One line for /mtr glowdebug: the cost and whether you can pay it now.
function ns.GlowCostNote(spellID)
	local id = CurrentSpell(spellID)
	local text = CostText(id) or "cost hidden"
	if text == "no cost" then
		return "cost: none"
	end
	local can, how = CanPay(spellID)
	return ("cost: %s, %s%s"):format(text, how,
		ns.db.glowNeedsPower and (can and "" or " - held off") or " (cost check is off)")
end

local function AddSpell(ids, names, id)
	ids[id] = true
	local override = C_Spell.GetOverrideSpell and C_Spell.GetOverrideSpell(id)
	if override and not IsSecret(override) then
		ids[override] = true
	end
	local name = C_Spell.GetSpellName(id)
	if name and not IsSecret(name) then
		names[name] = true
	end
end

-- What a bar button must hold to count as one of the abilities that should glow now: `ids` (the spell and its current
-- override) and `names` (another ID of the same spell, e.g. a form-specific version). Nil when nothing should glow.
function ns.ReadyGlowSpells()
	local db = ns.db
	if not db.glowEnabled then
		return nil
	end
	local preview = ns.IsPreview()
	local ids, names, any = {}, {}, false
	for _, entry in ipairs(ns.GlowList()) do
		if entry.enabled and (preview or (ns.SpellState(entry.spellID) == "ready" and not HeldOff(entry.spellID)
			and not (db.glowNeedsPower and not CanPay(entry.spellID)))) then
			any = true
			AddSpell(ids, names, entry.spellID)
		end
	end
	if db.dkHeartStrikeDecay and ns.IsDeathKnight() and (preview or HeartStrikeInDecay()) then
		any = true
		AddSpell(ids, names, HEART_STRIKE)
	end
	if any then
		return ids, names
	end
end
