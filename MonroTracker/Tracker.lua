local ADDON_NAME, ns = ...

ns.MAX_TRACKERS = 10

local GCD_THRESHOLD = 1.5 -- cooldowns up to this long are treated as the global cooldown

local frames = {}

-- Trackers are kept per class (ns.db.classTrackers: class token -> list) in each character's settings: those start as a
-- copy of the set all characters once shared (CharacterSettings in Core.lua), and a Demon Hunter should not see the Druid's
-- Wild Charge. Until 2026-12-11 they were one list for every class, ns.db.trackers; it stays, never edited
-- again, as the source each class adopts its own from (AdoptShared below).
local function ClassToken()
	return select(2, UnitClass("player"))
end

function ns.TrackerList()
	local all = ns.db.classTrackers
	local class = ClassToken()
	if not all[class] then
		all[class] = {}
	end
	return all[class]
end

function ns.NewTracker()
	local trackers = ns.TrackerList()
	if #trackers >= ns.MAX_TRACKERS then
		return nil
	end
	local n = #trackers
	trackers[n + 1] = {
		enabled = true,
		spellID = nil,
		text = "NO CHARGE",
		fontPath = ns.DEFAULT_FONT,
		fontSize = 28,
		outline = true,
		color = { r = 1, g = 0.8, b = 0 },
		x = 0,
		y = 100 - n * 40, -- staggered so new trackers do not overlap
	}
	return n + 1
end

-- Accepts a spell name or ID; returns spellID, name, icon (or nil when not found).
function ns.ResolveSpell(input)
	input = strtrim(tostring(input or ""))
	if input == "" then
		return nil
	end
	local info = C_Spell.GetSpellInfo(tonumber(input) or input)
	if info then
		return info.spellID, info.name, info.iconID
	end
end

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v)
end

-- What typed names are compared by: no capitals or punctuation ("tigers" finds Tiger's Lust), single spaces.
local function PlainName(text)
	return strtrim((text:lower():gsub("[',.:!]", ""):gsub("[%s%-]+", " ")))
end

-- How well a name fits what was typed (0 best), or nil when it does not contain it. Both plain.
local function MatchRank(name, typed)
	local at = name:find(typed, 1, true)
	if not at then
		return nil
	elseif at == 1 then
		return name == typed and 0 or 1
	end
	return name:find(" " .. typed, 1, true) and 2 or 3 -- the start of a later word before the middle of one
end

-- Calls visit(name, spellID, icon, offSpec) for every ability in the spellbook, passives left out.
local function EachKnownSpell(visit)
	local book, bank, types = C_SpellBook, Enum.SpellBookSpellBank, Enum.SpellBookItemType
	if not (book and book.GetSpellBookItemInfo and book.GetSpellBookSkillLineInfo and bank and types) then
		return
	end
	for tab = 1, book.GetNumSpellBookSkillLines() or 0 do
		local line = book.GetSpellBookSkillLineInfo(tab)
		if line and not line.shouldHide then
			for slot = line.itemIndexOffset + 1, line.itemIndexOffset + line.numSpellBookItems do
				local item = book.GetSpellBookItemInfo(slot, bank.Player)
				if item and item.itemType == types.Spell and not item.isPassive then
					visit(item.name, item.spellID or item.actionID, item.iconID, item.isOffSpec)
				elseif item and item.itemType == types.Flyout and GetFlyoutInfo and GetFlyoutSlotInfo then
					local _, _, slots = GetFlyoutInfo(item.actionID)
					for i = 1, slots or 0 do
						local id, _, known, name = GetFlyoutSlotInfo(item.actionID, i)
						if known then
							visit(name, id, C_Spell.GetSpellTexture(id), item.isOffSpec)
						end
					end
				end
			end
		end
	end
end

-- The abilities you know with `input` anywhere in their name, best fit first: { { id, name, icon }, ... }. A full name
-- or a spell ID gives that spell first, in the spellbook or not. Of equal fits, your current spec's come first.
function ns.FindSpells(input)
	local typed = PlainName(tostring(input or ""))
	local matches, byName = {}, {}
	if typed == "" then
		return matches
	end
	local function Add(name, id, icon, offSpec, rank)
		local key = PlainName(name)
		local m = byName[key]
		if m and not (m.offSpec and not offSpec) then
			return
		elseif not m then
			m = {}
			byName[key] = m
			matches[#matches + 1] = m
		end
		m.id, m.name, m.icon, m.offSpec, m.rank = id, name, icon, offSpec, rank
	end

	local id, name, icon = ns.ResolveSpell(input)
	if id and not IsSecret(name) then
		Add(name, id, icon, false, 0)
	end
	EachKnownSpell(function(bookName, bookID, bookIcon, offSpec)
		if not bookName or IsSecret(bookName) or not bookID then
			return
		end
		local rank = MatchRank(PlainName(bookName), typed)
		if rank then
			-- By its full name when the client finds it so, so a part of the name and all of it give the same spell ID.
			Add(bookName, ns.ResolveSpell(bookName) or bookID, bookIcon, offSpec and true or false, rank)
		end
	end)
	table.sort(matches, function(a, b)
		if a.rank ~= b.rank then
			return a.rank < b.rank
		elseif a.offSpec ~= b.offSpec then
			return b.offSpec
		end
		return a.name < b.name
	end)
	return matches
end

-- What the client says about an ability, or nil when it hides the answer (in combat, since Midnight, it hides most
-- cooldowns or reports them as ready). Charge abilities give { max, cur, start, dur }, the others { start, dur, gcd }.
local function Read(spellID)
	local c = C_Spell.GetSpellCharges(spellID)
	if c then
		local cur, max, start, dur = c.currentCharges, c.maxCharges, c.cooldownStartTime, c.cooldownDuration
		if IsSecret(cur) or IsSecret(max) or IsSecret(start) or IsSecret(dur) then
			return nil
		end
		-- A recharge sped up (haste, for some) runs at chargeModRate: it takes duration / rate, as the bar's swipe shows.
		local rate = c.chargeModRate
		if rate ~= nil and not IsSecret(rate) and rate > 0 and dur then
			dur = dur / rate
		end
		return { max = max, cur = cur, start = start or 0, dur = dur or 0 }
	end
	local cd = C_Spell.GetSpellCooldown(spellID)
	if not cd then
		return { start = 0, dur = 0, gcd = false }
	end
	if IsSecret(cd.duration) or IsSecret(cd.startTime) or IsSecret(cd.isOnGCD) then
		return nil
	end
	return { start = cd.startTime or 0, dur = cd.duration or 0, gcd = cd.isOnGCD and true or false }
end

-- What the addon believes about each ability, so a hidden or untruthful reading cannot lose track of it:
--   readyAt   - GetTime() at which a plain cooldown ends (nil = unknown, 0 = ready)
--   trusted   - the client has shown this cooldown running since the last cast, so a "ready" reading is believed
--   max, charges, rechargeAt, rechargeDur - the same for a charge ability
--   castAt    - when the player last cast it; cast - it has been cast (so it is known)
--   active, activeRestricted, activeSuspect - the last "is a recharge running" reading (see WatchRecharge) and Restricted() then
--   chainAt, chainUses, chainHidden, chainClean - the recharges running since the last time every charge was back
--   flipAt    - a recharge started with no cast seen; the cast, if it comes in late, is that same use
--   hiddenSpends - uses counted from a recharge starting because the cast's spell ID was hidden
--   empty     - the client says a charge ability is on cooldown, so no charge is left (see WatchEmpty); emptySince, emptySure,
--               emptyRestricted - since when, for long enough to be believed, and Restricted() then; emptyClash - since when
--               the count has had a charge all the same
--   emptyFixes, emptyFixAt - times the count still had a charge then, and the clock time of the last one
local state = {}

local function GetState(spellID)
	local s = state[spellID]
	if not s then
		s = {}
		state[spellID] = s
	end
	return s
end

local STALE_WINDOW = 1 -- seconds after a cast in which a reading that shows the spent charge back is not believed

-- The longest cooldown (the recharge, for charge abilities) and the most charges seen, kept between sessions for when
-- the client hides them.
local function Remember(key, value)
	local memo = ns.db.cooldownMemory
	if value and value > 0 and (not memo[key] or value > memo[key]) then
		memo[key] = value
	end
end

local function BaseCooldown(spellID)
	local ms = GetSpellBaseCooldown and GetSpellBaseCooldown(spellID)
	return (ms and not IsSecret(ms) and ms > 0) and ms / 1000 or nil
end

local function Cooldown(spellID)
	return ns.db.cooldownMemory["spell:" .. spellID] or BaseCooldown(spellID)
end

-- True while the client may hide cooldowns or report them as ready (in combat, and in restricted content such as a
-- Mythic+ run). Readings taken then can only be believed when they show the ability on cooldown / short of charges.
local function Restricted()
	if UnitAffectingCombat("player") or InCombatLockdown() then
		return true
	end
	local secrets = C_Secrets
	if secrets and secrets.HasSecretRestrictions then
		local ok, restricted = pcall(secrets.HasSecretRestrictions)
		return ok and restricted == true
	end
	return false
end
ns.Restricted = Restricted -- also used by AbilityGlow.lua and Reminders.lua

-- Charges the ability has regained by now.
local function Regenerate(s, now)
	while s.max and s.charges and s.charges < s.max and s.rechargeAt and now >= s.rechargeAt do
		s.charges = s.charges + 1
		s.rechargeAt = (s.charges < s.max and s.rechargeDur) and (s.rechargeAt + s.rechargeDur) or nil
	end
end

-- A charge ability's recharge length, as this character has it now (talents, haste). It replaces the remembered one
-- rather than keeping the longest: Fiery Brand stayed remembered at 60 s while it recharged in about 44 s or less
-- (combat log 2026-12-16, two Mythic+ runs), so the addon thought the second charge was still recharging for up to
-- 16 s after it was back, and the ready glow stayed off.
local function LearnRecharge(spellID, s, dur, how)
	dur = math.floor(dur * 10 + 0.5) / 10
	s.rechargeDur = dur
	ns.db.cooldownMemory["spell:" .. spellID] = dur
	if ns.db.rechargeLearned == nil then
		ns.db.rechargeLearned = {}
	end
	ns.db.rechargeLearned[spellID] = { dur = dur, how = how, when = date("%Y-%m-%d %H:%M:%S") }
end

-- Folds a reading into what the addon believes.
local function Absorb(spellID, s, r, now)
	local restricted = Restricted()
	if r.max then
		s.max = r.max
		ns.db.cooldownMemory["charges:" .. spellID] = r.max
		-- One measured in combat (WatchRecharge) is kept over what the client says: it is what the recharges took.
		local learned = ns.db.rechargeLearned and ns.db.rechargeLearned[spellID]
		if r.dur > GCD_THRESHOLD and r.dur ~= s.rechargeDur and not (learned and learned.how == "measured") then
			LearnRecharge(spellID, s, r.dur, "client")
		end
		Regenerate(s, now)
		-- A reading that shows more charges than the addon counted is not believed while restricted, nor right after a
		-- cast (the client can still show the spent charge); regaining charges is counted from the recharge time.
		if not (s.charges and r.cur > s.charges and (restricted or (s.castAt and now - s.castAt < STALE_WINDOW))) then
			s.charges = r.cur
			s.rechargeAt = (r.cur < r.max and r.dur > 0) and (r.start + r.dur) or nil
		end
		return
	end
	if restricted and s.max then
		return -- a charge ability the client now answers about as a plain cooldown: not believed
	end
	s.max, s.charges, s.rechargeAt = nil, nil, nil
	ns.db.cooldownMemory["charges:" .. spellID] = nil
	local at = 0
	if not r.gcd and r.start > 0 and r.dur > GCD_THRESHOLD then
		at = r.start + r.dur
		Remember("spell:" .. spellID, r.dur)
	end
	if at > now then
		s.readyAt = at
		s.trusted = s.trusted or not restricted
	elseif not (s.readyAt and s.readyAt > now) or (s.trusted and not restricted) then
		-- "Ready" overrides a running cooldown only once the client has shown that cooldown running, and never while
		-- restricted: the cooldown can be started out of combat and then reported ready as soon as combat begins.
		s.readyAt = at
	end
end

local lastError

-- Same spell, or the same ability under another ID (form-specific versions such as Wild Charge's).
local function SameSpell(spellID, castID)
	if spellID == castID then
		return true
	end
	local a, b = C_Spell.GetSpellName(spellID), C_Spell.GetSpellName(castID)
	return a ~= nil and b ~= nil and not IsSecret(a) and not IsSecret(b) and a == b
end

-- For /mtr trackerdebug: casts the player did, how many had a hidden spell ID, and the last few casts of tracked
-- abilities.
local casts = { total = 0, hidden = 0, log = {} }

-- One use of an ability can report several casts: the trigger and the effect it fires (Charge casts Charge twice, with
-- different IDs). Casts of the same ability closer together than this are one use, or a 2-charge ability counts both.
local SAME_USE = 1
-- ...and a cast under another ID than the one counted is the same use for longer: Death Grip's pull is reported as a
-- second cast (another ID, same name) as the target arrives, which can be more than a second after the grip.
local SAME_USE_OTHER_ID = 4

-- A use of the ability: starts the remembered (or base) cooldown, or spends a charge, for when the client hides or
-- misreports it.
local function CountUse(id, s, now)
	local dur = Cooldown(id)
	local max = s.max or ns.db.cooldownMemory["charges:" .. id]
	if max then
		s.max = max
		s.rechargeDur = s.rechargeDur or dur
		Regenerate(s, now)
		local cur = s.charges or max
		if cur > 0 then
			s.charges = cur - 1
			if not s.rechargeAt and s.rechargeDur then
				s.rechargeAt = now + s.rechargeDur
			end
		end
	elseif dur and not (s.readyAt and s.readyAt > now) then
		s.readyAt = now + dur
		s.trusted = false
	end
end

-- Whether a charge ability is recharging is told even while the charges and times are hidden (isActive is not secret;
-- LibActionButton and CooldownManagerCentered rely on it in combat). Only its changes are acted on, and not one that
-- comes with combat starting or ending, when the client can report a running cooldown as ready:
--   it starts - a charge was spent; counted here when no cast of it was seen (its spell ID hidden, as in raid boss
--               fights), and the cast, if it comes in late, is not counted again
--   it stops  - every charge is back. The recharges ran back to back meanwhile, one per use, so if no cast was hidden
--               meanwhile, how long it ran over the uses seen is the recharge length (LearnRecharge). A one-charge
--               ability counts one use whatever was cast: Metamorphosis can be cast during its recharge for free
--               (Untethered Rage), which does not add a recharge.
--   it stops while the ability is still on cooldown (noneLeft) - not believed: the client said so of Metamorphosis with 44 s
--               left (2026-12-18), which made it full and taught it a recharge of 11.6 s
local function WatchRecharge(spellID, s, now, readable, noneLeft)
	local c = C_Spell.GetSpellCharges(spellID)
	local active = c and c.isActive
	if active == nil or IsSecret(active) then
		s.active = nil
		return
	end
	if not active and noneLeft then
		return
	end
	local restricted = Restricted()
	local was, wasRestricted, suspect = s.active, s.activeRestricted, s.activeSuspect
	s.active, s.activeRestricted = active, restricted
	local max = s.max or ns.db.cooldownMemory["charges:" .. spellID]
	if not max or was == nil or was == active then
		return
	end
	s.activeSuspect = nil
	-- "Not recharging" just as combat starts or ends may be the client hiding a running recharge: not believed, and the
	-- change back from it is not counted as a use either.
	if not active and wasRestricted ~= restricted then
		s.activeSuspect = true
		return
	end
	s.max = max
	if active then
		local castSeen = s.castAt ~= nil and now - s.castAt < SAME_USE
		s.chainAt, s.chainUses, s.chainHidden, s.chainClean = castSeen and s.castAt or now, 1, casts.hidden, castSeen
		if not castSeen and not readable and not suspect then
			s.flipAt = now
			s.hiddenSpends = (s.hiddenSpends or 0) + 1
			CountUse(spellID, s, now)
		end
	else
		local uses = max == 1 and 1 or (s.chainUses or 0)
		if s.chainAt and s.chainClean and uses >= 1 and casts.hidden == s.chainHidden then
			local dur = (now - s.chainAt) / uses
			if dur > GCD_THRESHOLD * 2 and dur < 600 then
				LearnRecharge(spellID, s, dur, "measured")
			end
		end
		s.chainAt = nil
		if not readable then
			s.charges, s.rechargeAt = max, nil
		end
	end
end

-- Whether a charge ability is on a cooldown of its own, which it is only with no charge left: true / false, or nil when the
-- client hides it. The second value is true during the global cooldown, which says nothing about the charges.
local function NoneLeft(spellID)
	local cd = C_Spell.GetSpellCooldown(spellID)
	local on, gcd = cd and cd.isActive, cd and cd.isOnGCD
	if on == nil or IsSecret(on) or IsSecret(gcd) then
		return nil, false
	end
	if on and gcd then
		return nil, true
	end
	return on and true or false, false
end

-- The use of the last charge leaves no other trace when the cast's spell ID is hidden: the recharge was already running, so
-- WatchRecharge sees nothing start. That is the likely reason Fiery Brand's bar button glowed with no charge left (user,
-- 2026-12-24; that day's key, replayed with the IDs hidden in its two boss fights, was lit 4 minutes too long). The client
-- does tell in combat that the ability is on cooldown (saved by the Fiery Brand icon the same day: "went to 0 charges by:
-- spell on cooldown 2"), so while it says so there is no charge, whatever was counted, and when it stops one charge has
-- just come back.
-- "Not on cooldown" by itself proves nothing: Metamorphosis' cooldown was seen empty during its recharge (2026-12-16).
-- During the global cooldown, which is most of a fight, the count decides alone.
local function WatchEmpty(spellID, s, now, readable, noneLeft, onGCD)
	local max = s.max or ns.db.cooldownMemory["charges:" .. spellID]
	if noneLeft == nil or not max or not C_Spell.GetSpellCharges(spellID) then
		s.empty = nil
		if not (onGCD and max) then
			s.emptySince, s.emptySure, s.emptyClash = nil, nil, nil
		end
		return
	end
	local restricted = Restricted()
	local wasSure, sameState = s.emptySure, s.emptyRestricted == restricted
	s.empty, s.emptyRestricted = noneLeft, restricted
	if noneLeft then
		s.emptySince = s.emptySince or now
		-- Some abilities lock for a moment between two charges: that is no empty one.
		s.emptySure = now - s.emptySince >= GCD_THRESHOLD
		Regenerate(s, now)
		if readable or (s.charges or max) <= 0 then
			s.emptyClash = nil
			return
		end
		-- The count can also be a moment early, when the next charge is just about to come back: only one that stays wrong
		-- is put right.
		s.emptyClash = s.emptyClash or now
		if s.emptySure and now - s.emptyClash >= GCD_THRESHOLD then
			s.max, s.charges, s.emptyClash = max, 0, nil
			s.rechargeDur = s.rechargeDur or Cooldown(spellID)
			s.emptyFixes, s.emptyFixAt = (s.emptyFixes or 0) + 1, date("%H:%M:%S")
		end
		return
	end
	s.emptySince, s.emptySure, s.emptyClash = nil, nil, nil
	-- Not one that comes with combat starting or ending, as in WatchRecharge.
	if wasSure and sameState and not readable and s.active and max > 1 then
		Regenerate(s, now)
		if (s.charges or 0) < 1 then
			s.max, s.charges = max, 1
			s.rechargeDur = s.rechargeDur or Cooldown(spellID)
			s.rechargeAt = s.rechargeDur and now + s.rechargeDur or nil
		end
	end
end

local function Poll(spellID)
	local ok, err = pcall(function()
		local s, now = GetState(spellID), GetTime()
		local r = Read(spellID)
		if r then
			Absorb(spellID, s, r, now)
		end
		-- otherwise keep what the addon believes, but for what the two isActive flags tell
		if C_Spell.GetSpellCharges then
			local noneLeft, onGCD = NoneLeft(spellID)
			WatchRecharge(spellID, s, now, r ~= nil, noneLeft or (onGCD and s.emptySure)) -- on the GCD: as last seen
			WatchEmpty(spellID, s, now, r ~= nil, noneLeft, onGCD)
		end
	end)
	if not ok then
		lastError = err
	end
end

-- Every ability whose cooldown the addon follows: the trackers', the ones set to glow (AbilityGlow.lua) and the ones
-- an icon counts charges of (ns.ExtraWatchedSpells: the Fiery Brand icon), each once.
local function Watched()
	local ids, seen = {}, {}
	for _, t in ipairs(ns.TrackerList()) do
		if t.spellID and not seen[t.spellID] then
			seen[t.spellID] = true
			ids[#ids + 1] = t.spellID
		end
	end
	for _, source in ipairs({ ns.GlowSpellIDs or false, ns.ExtraWatchedSpells or false }) do
		for _, id in ipairs(source and source() or {}) do
			if not seen[id] then
				seen[id] = true
				ids[#ids + 1] = id
			end
		end
	end
	return ids
end

local function OnCast(castID)
	casts.total = casts.total + 1
	if not castID or IsSecret(castID) then
		casts.hidden = casts.hidden + 1
		return
	end
	casts.lastID, casts.lastRestricted = castID, Restricted()
	local now = GetTime()
	for _, id in ipairs(Watched()) do
		if SameSpell(id, castID) then
			local s = GetState(id)
			local repeated = s.castAt ~= nil and (now - s.castAt < SAME_USE
				or (s.castID ~= castID and now - s.castAt < SAME_USE_OTHER_ID))
			-- the recharge starting already counted this use (WatchRecharge saw it before the cast came in)
			local flipped = not repeated and s.flipAt ~= nil and now - s.flipAt < SAME_USE
			table.insert(casts.log, ("%s %d %s%s"):format(date("%H:%M:%S"), castID, C_Spell.GetSpellName(castID) or "?",
				(repeated or flipped) and " (same use, not counted)" or ""))
			if #casts.log > 6 then
				table.remove(casts.log, 1)
			end
			s.cast = true
			if flipped then
				s.flipAt = nil
				s.hiddenSpends = math.max(0, (s.hiddenSpends or 1) - 1)
				s.castAt, s.castID = now, castID
				s.chainClean = s.chainAt ~= nil and s.chainHidden == casts.hidden
			elseif not repeated then
				s.castAt, s.castID = now, castID
				if s.chainAt then
					s.chainUses = (s.chainUses or 0) + 1
				end
				CountUse(id, s, now)
			end
		end
	end
end

-- True when the ability has no charge / is on cooldown.
local function Unavailable(spellID)
	local s = state[spellID]
	if not s then
		return false
	end
	local now = GetTime()
	if s.max then
		Regenerate(s, now)
		return s.empty == true or (s.charges ~= nil and s.charges <= 0)
	end
	return s.readyAt ~= nil and now < s.readyAt
end

local function IsKnown(spellID)
	local s = state[spellID]
	if s and s.cast then
		return true
	end
	local checked = false
	if IsPlayerSpell then
		checked = true
		if IsPlayerSpell(spellID) then
			return true
		end
	end
	if C_SpellBook and C_SpellBook.IsSpellKnownOrInSpellBook then
		checked = true
		local ok, known = pcall(C_SpellBook.IsSpellKnownOrInSpellBook, spellID)
		if ok and known then
			return true
		end
	end
	return not checked
end

-- Only a yes from the client: whether this character has the ability, for adopting shared trackers.
local function SurelyKnown(spellID)
	if IsPlayerSpell and IsPlayerSpell(spellID) then
		return true
	end
	if C_SpellBook and C_SpellBook.IsSpellKnownOrInSpellBook then
		local ok, known = pcall(C_SpellBook.IsSpellKnownOrInSpellBook, spellID)
		if ok and known == true then
			return true
		end
	end
	return false
end

local function CopyTracker(t)
	local copy = {}
	for k, v in pairs(t) do
		if type(v) == "table" then
			local inner = {}
			for k2, v2 in pairs(v) do
				inner[k2] = v2
			end
			v = inner
		end
		copy[k] = v
	end
	return copy
end

-- Copies into this class's list the trackers of the old shared list whose ability this character knows. Each one is
-- taken once per class (ns.db.trackersAdopted[class][index]), so one removed later does not come back; one whose ability
-- is not known yet (a talent taken later) comes over when it is. Returns true when it added any.
local function AdoptShared()
	local db = ns.db
	local shared = db.trackers
	if type(shared) ~= "table" or #shared == 0 then
		return false
	end
	local class = ClassToken()
	local done = db.trackersAdopted[class]
	if not done then
		done = {}
		db.trackersAdopted[class] = done
	end
	local list = ns.TrackerList()
	local added = false
	for i, t in ipairs(shared) do
		if not done[i] and t.spellID and #list < ns.MAX_TRACKERS and SurelyKnown(t.spellID) then
			list[#list + 1] = CopyTracker(t)
			done[i] = true
			added = true
		end
	end
	return added
end

-- For /mtr glowdebug: what the addon believes about a charge ability's charges and where its recharge length came from,
-- or nil for one without charges.
function ns.ChargeNote(spellID)
	local s = state[spellID]
	if not (s and s.max) then
		return nil
	end
	local now = GetTime()
	Regenerate(s, now)
	local learned = ns.db.rechargeLearned and ns.db.rechargeLearned[spellID]
	return ("%s of %d charges%s; recharge %s s (%s); recharging: %s; on cooldown: %s%s%s; casts with a hidden spell ID %d of %d"):format(
		tostring(s.charges or s.max), s.max,
		s.rechargeAt and (", next in %.0f s"):format(s.rechargeAt - now) or "",
		tostring(s.rechargeDur or ns.db.cooldownMemory["spell:" .. spellID]),
		learned and ("%s %s"):format(learned.how, learned.when) or "remembered, not learned yet",
		s.active == nil and "unknown" or tostring(s.active),
		s.empty == nil and "unknown" or tostring(s.empty),
		(s.hiddenSpends or 0) > 0 and ("; %d uses counted without a cast seen"):format(s.hiddenSpends) or "",
		(s.emptyFixes or 0) > 0 and ("; counted a charge while on cooldown %d times, last %s"):format(s.emptyFixes,
			s.emptyFixAt) or "", casts.hidden, casts.total)
end

-- "unknown" (not in your spellbook), "cooldown" (no charge / on cooldown) or "ready"; same belief as the trackers use.
function ns.SpellState(spellID)
	if not IsKnown(spellID) then
		return "unknown"
	end
	Poll(spellID)
	return Unavailable(spellID) and "cooldown" or "ready"
end

local function ShouldShow(t)
	if not ns.db.trackersEnabled or not t.enabled then
		return false
	end
	if ns.IsPreview() then
		return true
	end
	return t.spellID ~= nil and IsKnown(t.spellID) and Unavailable(t.spellID)
end

local function GetFrame(i)
	local f = frames[i]
	if f then
		return f
	end
	f = CreateFrame("Frame", "MonroTrackerTracker" .. i, UIParent)
	f:SetFrameStrata("MEDIUM")
	ns.MakeDraggable(f, "x", "y", function()
		return ns.TrackerList()[i]
	end)
	f.bg = f:CreateTexture(nil, "BACKGROUND")
	f.bg:SetAllPoints()
	f.bg:SetColorTexture(0.1, 0.8, 0.3, 0.35)
	f.text = f:CreateFontString(nil, "OVERLAY")
	f.text:SetPoint("CENTER")
	f.text:SetFont(ns.DEFAULT_FONT, 28, "OUTLINE") -- a font must be set before SetText
	frames[i] = f
	return f
end

-- Re-styles every tracker frame (settings changed) and refreshes visibility.
function ns.ApplyTrackers()
	local trackers = ns.TrackerList()
	for i, t in ipairs(trackers) do
		if t.spellID then
			Poll(t.spellID)
		end
		local f = GetFrame(i)
		local flags = t.outline and "OUTLINE" or ""
		if not f.text:SetFont(t.fontPath, t.fontSize, flags) then
			f.text:SetFont(ns.DEFAULT_FONT, t.fontSize, flags)
		end
		f.text:SetTextColor(t.color.r, t.color.g, t.color.b, 1)
		f.text:SetText(t.text)
		f:SetSize(math.max(f.text:GetStringWidth() + 16, 60), math.max(f.text:GetStringHeight() + 12, 24))
		ns.PlaceFrame(f, "x", "y", t)
		f:EnableMouse(ns.unlocked)
		f.bg:SetShown(ns.unlocked)
		f:SetShown(ShouldShow(t))
	end
	for i = #trackers + 1, #frames do
		frames[i]:Hide()
	end
end

-- Cheap pass for cooldown events: only visibility can change.
local function UpdateTrackers()
	for _, id in ipairs(Watched()) do
		Poll(id)
	end
	for i, t in ipairs(ns.TrackerList()) do
		if frames[i] then
			frames[i]:SetShown(ShouldShow(t))
		end
	end
end

-- /mtr trackerdebug: what the client says about each tracked ability and what the addon makes of it.
local function Hidden(v)
	return IsSecret(v) and "hidden" or tostring(v)
end

function ns.TrackerDebug()
	ns.Print("tracker debug")
	local trackers = ns.TrackerList()
	local shared, done = ns.db.trackers or {}, ns.db.trackersAdopted[ClassToken()] or {}
	local waiting = {}
	for i, t in ipairs(shared) do
		if not done[i] and t.spellID then
			waiting[#waiting + 1] = C_Spell.GetSpellName(t.spellID) or tostring(t.spellID)
		end
	end
	print(("  %d trackers for this class (%s); old shared trackers not taken over (ability not known here): %s"):format(
		#trackers, ClassToken(), #waiting > 0 and table.concat(waiting, ", ") or "none"))
	if #trackers == 0 then
		print("  no trackers")
	end
	local now = GetTime()
	print(("  restricted right now: %s; casts seen %d (%d with the spell ID hidden)%s"):format(tostring(Restricted()),
		casts.total, casts.hidden,
		casts.lastID and ("; last cast %d %s, restricted then: %s"):format(casts.lastID, C_Spell.GetSpellName(casts.lastID) or "?",
			tostring(casts.lastRestricted)) or ""))
	for _, line in ipairs(casts.log) do
		print("  cast: " .. line)
	end
	for i, t in ipairs(trackers) do
		local id = t.spellID
		if not id then
			print(("  %d. no ability set"):format(i))
		else
			local ok, err = pcall(function()
				local name = C_Spell.GetSpellName(id)
				print(("  %d. %s (%d): %s, known=%s"):format(i, name or "?", id, t.enabled and "on" or "off",
					tostring(IsKnown(id))))
				local c = C_Spell.GetSpellCharges(id)
				if c then
					print(("     client: charges %s/%s, recharge started %s, duration %s"):format(Hidden(c.currentCharges),
						Hidden(c.maxCharges), Hidden(c.cooldownStartTime), Hidden(c.cooldownDuration)))
				end
				local cd = C_Spell.GetSpellCooldown(id)
				if cd then
					print(("     client: cooldown started %s, duration %s, on GCD %s"):format(Hidden(cd.startTime),
						Hidden(cd.duration), Hidden(cd.isOnGCD)))
				else
					print("     client: no cooldown info")
				end
				local s = state[id] or {}
				local belief
				if s.max then
					belief = ("%s of %s charges"):format(tostring(s.charges), tostring(s.max))
					if s.rechargeAt then
						belief = belief .. (", next in %.0fs"):format(s.rechargeAt - now)
					end
				elseif s.readyAt and s.readyAt > now then
					belief = ("on cooldown, %.0fs left"):format(s.readyAt - now)
				else
					belief = "no cooldown"
				end
				print(("     addon: %s -> %s; trusted=%s; remembered cooldown %s, charges %s; base cooldown %s"):format(belief,
					Unavailable(id) and "SHOWING" or "hidden", tostring(s.trusted),
					tostring(ns.db.cooldownMemory["spell:" .. id]), tostring(ns.db.cooldownMemory["charges:" .. id]),
					tostring(BaseCooldown(id))))
			end)
			if not ok then
				print(("  %d. error: %s"):format(i, tostring(err)))
			end
		end
	end
	if lastError then
		print("  last polling error: " .. tostring(lastError))
	end
end

function ns.InitTrackers()
	local events = CreateFrame("Frame")
	events:RegisterEvent("PLAYER_ENTERING_WORLD")
	events:RegisterEvent("SPELLS_CHANGED")
	events:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED")
	events:RegisterEvent("SPELL_UPDATE_COOLDOWN")
	events:RegisterEvent("SPELL_UPDATE_CHARGES")
	events:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
	events:SetScript("OnEvent", function(_, event, _, _, spellID)
		if event == "UNIT_SPELLCAST_SUCCEEDED" then
			OnCast(spellID)
		elseif (event == "PLAYER_ENTERING_WORLD" or event == "SPELLS_CHANGED" or event == "PLAYER_SPECIALIZATION_CHANGED")
			and AdoptShared() then
			ns.ApplyTrackers()
			if ns.RefreshConfig then
				ns.RefreshConfig()
			end
		end
		UpdateTrackers()
	end)
	-- Safety net: a cooldown ending is not always announced by an event.
	C_Timer.NewTicker(0.25, UpdateTrackers)
end
