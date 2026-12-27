local ADDON_NAME, ns = ...

-- Combat potions (asked for 2026-12-26): a row with one icon for each combat potion in your bags (Potion of Recklessness
-- ...), glowing while you can drink it, grey with the time left while it is on cooldown. Any class.
--
--  * What counts as the same potion is its Use: spell: both ranks and the Fleeting version cast the same one, so they are
--    one icon with one number. COMBAT_POTIONS are shown unless switched off on the page; any other potion in your bags
--    (health, mana, invisibility, a later season's) is listed there too and can be switched on.
--  * The cooldown is the item's own (C_Container.GetItemCooldown). Unlike spell cooldowns, the client does not hide it in
--    combat (EllesmereUI's potion alert relies on the same), so nothing is estimated here. A cooldown that starts because
--    another potion was drunk (combat potions share theirs) shows as well, since the client reports it on every one.
--  * The glow is the one the trinket and the ability buttons use (ns.SetOwnerGlow, TrinketGlow.lua).

-- `spell` is the Use: spell. `items` are only needed for potions whose item data has not loaded yet (right after login).
local COMBAT_POTIONS = {
	{ spell = 1236994, name = "Potion of Recklessness", icon = 7548916, items = { 241288, 241289, 245902, 245903 } },
	{ spell = 1236616, name = "Light's Potential", icon = 7548911, items = { 241308, 241309, 245898, 245897 } },
	{ spell = 1295132, name = "Liquid Luster", items = { 271887, 271886, 274764, 274763 } },
	{ spell = 1236998, name = "Draught of Rampant Abandon", items = { 241292, 241293 } },
}
local CONSUMABLE = Enum.ItemClass and Enum.ItemClass.Consumable or 0
local POTION = Enum.ItemConsumableSubclass and Enum.ItemConsumableSubclass.Potion or 1
local FALLBACK_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"

local SPACING = 4
local POLL = 0.1 -- seconds between cooldown reads while the row is shown
local MIN_COOLDOWN = 2 -- anything this short is the global cooldown, not the potion's own
local PREVIEW_PERIOD = 2 -- while you place or style the row it is ready and on cooldown in turn, this long each
local PREVIEW_COUNT, PREVIEW_COOLDOWN, PREVIEW_ELAPSED = 5, 300, 28
local MAX_CHANGES = 20 -- kept in the saved record

local frame, unlockBg
local icons = {} -- icon frames, made as needed
local shown = {} -- the potions drawn now, in icon order
local bags = {} -- Use: spell -> { spell, itemID, count = nil when hidden, seen = { [itemID] = true } }
local spellOf = {} -- itemID -> its Use: spell, false when the item is no potion
local asked = {} -- itemID -> true once its data was requested
local known = {} -- Use: spell -> index in COMBAT_POTIONS
local changes = {} -- the last ready / cooldown changes, for the saved record
for i, p in ipairs(COMBAT_POTIONS) do
	known[p.spell] = i
	for _, id in ipairs(p.items) do
		spellOf[id] = p.spell
	end
end

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v)
end

-- Bags -----------------------------------------------------------------------------------------------------------------

-- The Use: spell of a potion, false for any other item, nil while the client has not loaded the item (it is asked to).
local function PotionSpell(itemID)
	local spell = spellOf[itemID]
	if spell ~= nil then
		return spell
	end
	local _, _, _, _, _, classID, subclassID = C_Item.GetItemInfoInstant(itemID)
	if classID == nil then
		return nil
	end
	if classID ~= CONSUMABLE or subclassID ~= POTION then
		spellOf[itemID] = false
		return false
	end
	local _, spellID = C_Item.GetItemSpell(itemID)
	if spellID and not IsSecret(spellID) then
		spellOf[itemID] = spellID
		return spellID
	end
	if not asked[itemID] then
		asked[itemID] = true
		C_Item.RequestLoadItemDataByID(itemID) -- ITEM_DATA_LOAD_RESULT scans again
	end
	return nil
end

local function Scan()
	wipe(bags)
	for bag = 0, NUM_BAG_SLOTS or 4 do
		for slot = 1, C_Container.GetContainerNumSlots(bag) do
			local itemID = C_Container.GetContainerItemID(bag, slot)
			local spell = itemID and not IsSecret(itemID) and PotionSpell(itemID)
			if spell then
				local potion = bags[spell]
				if not potion then
					potion = { spell = spell, itemID = itemID, count = 0, seen = {} }
					bags[spell] = potion
				end
				if not potion.seen[itemID] then
					potion.seen[itemID] = true
					local n = C_Item.GetItemCount(itemID)
					if IsSecret(n) or not potion.count then
						potion.count = nil
					else
						potion.count = potion.count + (n or 0)
					end
				end
			end
		end
	end
end

local function Icon(spell, itemID)
	local listed = COMBAT_POTIONS[known[spell]]
	return C_Item.GetItemIconByID(itemID or listed.items[1]) or listed and listed.icon or FALLBACK_ICON
end

local function Wanted(spell)
	local choice = ns.db.potShow[spell]
	if choice == nil then
		return known[spell] ~= nil
	end
	return choice
end
ns.PotionWanted = Wanted

-- Potions in COMBAT_POTIONS order, then the others by spell ID, so the icons never swap places.
local function InOrder(a, b)
	local ka, kb = known[a.spell] or math.huge, known[b.spell] or math.huge
	if ka ~= kb then
		return ka < kb
	end
	return a.spell < b.spell
end

-- For the settings page: every listed combat potion, then the other potions in your bags.
function ns.PotionChoices()
	local list = {}
	for _, p in ipairs(COMBAT_POTIONS) do
		local potion = bags[p.spell]
		local name = C_Spell.GetSpellName(p.spell)
		list[#list + 1] = { spell = p.spell, name = name and not IsSecret(name) and name or p.name,
			icon = Icon(p.spell, potion and potion.itemID), count = potion and (potion.count or "?") or 0 }
	end
	for spell, potion in pairs(bags) do
		if not known[spell] then
			list[#list + 1] = { spell = spell, name = C_Item.GetItemNameByID(potion.itemID) or ("item " .. potion.itemID),
				icon = Icon(spell, potion.itemID), count = potion.count or "?" }
		end
	end
	table.sort(list, InOrder)
	return list
end

-- Cooldown -------------------------------------------------------------------------------------------------------------

-- "ready"; "cooldown", start, duration; "waiting" (it starts running once a condition ends); or "hidden".
local function ReadCooldown(itemID)
	local start, duration, enabled = C_Container.GetItemCooldown(itemID)
	if IsSecret(start) or IsSecret(duration) or IsSecret(enabled) then
		return "hidden"
	end
	if enabled == false or enabled == 0 then
		return "waiting"
	end
	if not start or start <= 0 or not duration or duration <= MIN_COOLDOWN or start + duration <= GetTime() then
		return "ready"
	end
	return "cooldown", start, duration
end

local function TimeText(left)
	left = math.max(0, math.ceil(left))
	if left < 60 then
		return tostring(left)
	end
	return ("%d:%02d"):format(math.floor(left / 60), left % 60)
end

-- The row --------------------------------------------------------------------------------------------------------------

local function MakeIcon(i)
	local f = CreateFrame("Frame", nil, frame)
	f.tex = f:CreateTexture(nil, "ARTWORK")
	f.tex:SetAllPoints()
	f.tex:SetTexCoord(0.07, 0.93, 0.07, 0.93)
	f.swipe = CreateFrame("Cooldown", nil, f, "CooldownFrameTemplate")
	f.swipe:SetAllPoints()
	f.swipe:SetDrawEdge(false)
	f.swipe:SetDrawBling(false)
	f.swipe:SetHideCountdownNumbers(true)
	f.swipe.noCooldownCount = true -- no second countdown from OmniCC and the like
	-- Over the glow, which sits 10 levels above the icon.
	local carrier = CreateFrame("Frame", nil, f)
	carrier:SetAllPoints()
	carrier:SetFrameLevel(f:GetFrameLevel() + 20)
	f.count = carrier:CreateFontString(nil, "OVERLAY")
	f.count:SetFont(ns.DEFAULT_FONT, 16, "OUTLINE")
	f.count:SetPoint("BOTTOMRIGHT", -2, 2)
	f.timer = carrier:CreateFontString(nil, "OVERLAY")
	f.timer:SetFont(ns.DEFAULT_FONT, 16, "OUTLINE")
	f.timer:SetPoint("CENTER")
	icons[i] = f
	return f
end

-- The potions to draw: the wanted ones in your bags or, while you place or style the row and have none, a sample.
local function ToDraw()
	local list = {}
	for spell, potion in pairs(bags) do
		if Wanted(spell) then
			list[#list + 1] = potion
		end
	end
	table.sort(list, InOrder)
	if #list == 0 and ns.IsPreview() then
		for _, p in ipairs(COMBAT_POTIONS) do
			if Wanted(p.spell) then
				list[1] = { spell = p.spell, itemID = p.items[1], count = PREVIEW_COUNT }
				break
			end
		end
	end
	return list
end

local function ShouldShow()
	local db = ns.db
	if not db.potEnabled or #shown == 0 then
		return false
	end
	if ns.IsPreview() then
		return true
	end
	if db.potInstanceOnly then
		local _, kind = IsInInstance()
		if kind ~= "party" and kind ~= "raid" and kind ~= "scenario" then
			return false
		end
	end
	return not db.potCombatOnly or ns.InCombat()
end

local function Draw(icon, state, start, duration)
	local db = ns.db
	local cooling = state == "cooldown"
	icon.tex:SetDesaturated(cooling or state == "waiting")
	if not cooling then
		start, duration = nil, nil
	end
	if icon.start ~= start or icon.duration ~= duration then
		icon.start, icon.duration = start, duration
		if cooling then
			icon.swipe:SetCooldown(start, duration)
		else
			icon.swipe:Clear()
		end
	end
	icon.timer:SetText(cooling and db.potShowTimer and TimeText(start + duration - GetTime()) or "")
	ns.SetOwnerGlow(icon, state == "ready" and db.potGlow)
end

local function NoteChange(potion, state, duration)
	if potion.state == state then
		return
	end
	potion.state = state
	changes[#changes + 1] = ("%s %d %s%s%s"):format(date("%Y-%m-%d %H:%M:%S"), potion.spell, state,
		duration and (" %.0f s"):format(duration) or "", ns.InCombat() and ", in combat" or "")
	if #changes > MAX_CHANGES then
		table.remove(changes, 1)
	end
end

local function Feed()
	if ns.IsPreview() then
		local phase = math.floor(GetTime() / PREVIEW_PERIOD)
		local state = phase % 2 == 0 and "ready" or "cooldown"
		for i in ipairs(shown) do
			Draw(icons[i], state, phase * PREVIEW_PERIOD - PREVIEW_ELAPSED, PREVIEW_COOLDOWN)
		end
		return
	end
	for i, potion in ipairs(shown) do
		local state, start, duration = ReadCooldown(potion.itemID)
		NoteChange(potion, state, duration)
		Draw(icons[i], state, start, duration)
	end
end

local function Layout()
	local db = ns.db
	local size, n = db.potSize, #shown
	frame:SetSize(size * n + SPACING * (n - 1), size)
	ns.PlaceFrame(frame, "potX", "potY")
	for i, potion in ipairs(shown) do
		local icon = icons[i] or MakeIcon(i)
		if icon.size ~= size then
			ns.SetOwnerGlow(icon, false) -- the glow takes the icon's size when it comes on
			icon:SetSize(size, size)
			icon.size = size
		end
		icon:ClearAllPoints()
		icon:SetPoint("LEFT", frame, "LEFT", (i - 1) * (size + SPACING), 0)
		icon.tex:SetTexture(Icon(potion.spell, potion.itemID))
		icon.count:SetFont(ns.DEFAULT_FONT, db.potCountFontSize, "OUTLINE")
		icon.count:SetText(db.potShowCount and potion.count or "")
		icon.timer:SetFont(ns.DEFAULT_FONT, db.potTimerFontSize, "OUTLINE")
		icon:Show()
	end
	for i = n + 1, #icons do
		icons[i]:Hide()
	end
end

-- Settings, combat or your bags changed.
function ns.ApplyPotions()
	if not frame then
		return
	end
	shown = ToDraw()
	local show = ShouldShow()
	frame:EnableMouse(ns.unlocked)
	unlockBg:SetShown(ns.unlocked)
	if show then
		Layout()
	end
	frame:SetShown(show)
	if show then
		Feed()
	end
end

local function BagsChanged()
	local old = {}
	for spell, potion in pairs(bags) do
		old[spell] = potion.state
	end
	Scan()
	for spell, potion in pairs(bags) do
		potion.state = old[spell]
	end
	ns.ApplyPotions()
	if ns.configOpen and ns.RefreshPotionList then
		ns.RefreshPotionList()
	end
end

-- Kept in MonroTrackerDB.potionDiag at logout and /reload, to compare with the combat log.
local function SaveRecord()
	if #changes > 0 then
		ns.db.potionDiag = { when = date("%Y-%m-%d %H:%M:%S"), changes = changes }
	end
end

function ns.InitPotions()
	if frame then
		return
	end
	frame = CreateFrame("Frame", "MonroTrackerPotions", UIParent)
	frame:SetFrameStrata("MEDIUM")
	frame:Hide()
	ns.MakeDraggable(frame, "potX", "potY")
	unlockBg = frame:CreateTexture(nil, "BACKGROUND")
	unlockBg:SetPoint("TOPLEFT", -4, 4) -- the icons cover the row itself
	unlockBg:SetPoint("BOTTOMRIGHT", 4, -4)
	unlockBg:SetColorTexture(0.1, 0.8, 0.3, 0.35)
	unlockBg:Hide()

	local elapsed = 0
	frame:SetScript("OnUpdate", function(_, dt)
		elapsed = elapsed + dt
		if elapsed >= POLL then
			elapsed = 0
			Feed()
		end
	end)

	local events = CreateFrame("Frame")
	events:RegisterEvent("PLAYER_ENTERING_WORLD")
	events:RegisterEvent("BAG_UPDATE_DELAYED")
	events:RegisterEvent("ITEM_DATA_LOAD_RESULT")
	events:RegisterEvent("PLAYER_LOGOUT")
	events:SetScript("OnEvent", function(_, event, itemID)
		if event == "PLAYER_LOGOUT" then
			SaveRecord()
		elseif event ~= "ITEM_DATA_LOAD_RESULT" or asked[itemID] then
			BagsChanged()
		end
	end)
	Scan()
end

-- /mtr potiondebug
function ns.PotionDebug()
	local db = ns.db
	local function Show(v)
		return IsSecret(v) and "(hidden)" or tostring(v)
	end
	ns.Print("Combat potions debug")
	print(("  row %s, shown: %s; in combat: %s; glow %s; only in combat %s, only in dungeons and raids %s"):format(
		db.potEnabled and "on" or "off", tostring(frame and frame:IsShown() or false), tostring(ns.InCombat()),
		db.potGlow and "on" or "off", tostring(db.potCombatOnly), tostring(db.potInstanceOnly)))
	BagsChanged()
	local any = false
	for _, p in ipairs(ns.PotionChoices()) do
		local potion = bags[p.spell]
		if potion then
			any = true
			local start, duration, enabled = C_Container.GetItemCooldown(potion.itemID)
			print(("  %s x%s: %s; item %d, spell %d; %s (start %s, duration %s, enabled %s)"):format(p.name, tostring(p.count),
				Wanted(p.spell) and "shown" or "not shown", potion.itemID, p.spell, (ReadCooldown(potion.itemID)), Show(start),
				Show(duration), Show(enabled)))
		end
	end
	if not any then
		print("  no potions found in your bags")
	end
end
