local ADDON_NAME, ns = ...

-- The abilities (per class) whose action-bar buttons glow while the ability can be used. Drawing the glow and finding the
-- buttons is TrinketGlow.lua; the cooldown / charge belief is Tracker.lua's.

local function ClassToken()
	return select(2, UnitClass("player"))
end

-- This class's list: { { spellID = n, enabled = bool }, ... }. Kept per class so alts of other classes start empty.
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
local dndAuraSeen = false -- the buff has been readable at least once, so its absence can be believed

-- Vengeance Demon Hunter: Fiery Brand does not glow while a brand of ours is up. A second brand on the same enemy restarts
-- it and the time left is lost (combat logs 2026-12-15: recasts at 13:37:17 and 14:57:03, each about 11.5 s into a brand,
-- then lasted 12.5 and 16.9 s, as long as a fresh one), and the Fiery Brand buff on us restarts at 12 s with every brand.
-- That buff is hidden in combat, so each cast holds the glow off for a brand's base 12 s (Charred Flesh can stretch the
-- brand a few seconds more); whenever the buff can be read, it counts too.
local FIERY_BRAND = 204021
local FIERY_BRAND_BUFF = 207771
local BRAND_DURATION = 12
local brandUntil = 0 -- end of the base duration of the last Fiery Brand we cast

local castEvents = CreateFrame("Frame")
castEvents:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
castEvents:SetScript("OnEvent", function(_, _, _, _, spellID)
	if IsSecret(spellID) then
		return
	end
	if spellID == DND_CAST then
		dndUntil = GetTime() + DND_DURATION
	elseif spellID == FIERY_BRAND then
		brandUntil = GetTime() + BRAND_DURATION
	end
end)

-- true/false, plus where the answer came from (for /mtr glowdebug).
function ns.FieryBrandUp()
	if C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID then
		local ok, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, FIERY_BRAND_BUFF)
		if ok and aura then
			return true, "buff"
		end
	end
	local left = brandUntil - GetTime()
	if left > 0 then
		return true, ("cast %.1f s ago"):format(BRAND_DURATION - left)
	end
	return false, "no brand of ours"
end

-- Abilities held off the glow while their effect is still up (pressing again would only restart it).
local function HeldOff(spellID)
	return spellID == FIERY_BRAND and ns.db.dhFieryBrandHold and ns.IsDemonHunter() and (ns.FieryBrandUp())
end

-- true/false, plus where the answer came from (for /mtr glowdebug).
function ns.InDeathAndDecay()
	if C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID then
		local ok, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, DND_BUFF)
		if ok and aura then
			dndAuraSeen = true
			return true, "buff"
		end
	end
	if dndAuraSeen then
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
		if entry.enabled and (preview or (ns.SpellState(entry.spellID) == "ready" and not HeldOff(entry.spellID))) then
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
