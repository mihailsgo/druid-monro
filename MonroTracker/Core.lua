local ADDON_NAME, ns = ...
_G.MonroTracker = ns

ns.DEFAULT_FONT = "Fonts\\FRIZQT__.TTF"

ns.defaults = {
	textEnabled = true,
	textCombatOnly = true, -- otherwise shown whenever not in Bear Form
	textDungeonOnly = false, -- when set, shown only inside 5-player dungeons
	text = "NOT IN BEAR FORM",
	fontPath = ns.DEFAULT_FONT,
	fontSize = 32,
	outline = true,
	color = { r = 1, g = 0.1, b = 0.1 },
	x = 0, -- offsets from the screen center
	y = 150,

	indicatorEnabled = true,
	indicatorSize = 64,
	glow = "proc", -- none | pulse | pixel | proc
	indX = 0,
	indY = 60,

	trackersEnabled = true, -- master switch; each tracker also has its own `enabled`
	classTrackers = {}, -- class token -> list of trackers, see ns.NewTracker in Tracker.lua
	trackers = {}, -- the old list for every class (before 2026-12-11); each class takes over the ones it knows
	trackersAdopted = {}, -- class token -> { [index in trackers] = true } for the old trackers that class took over

	rageEnabled = true,
	rageWidth = 200,
	rageHeight = 20,
	rageColor = { r = 0.8, g = 0.1, b = 0.1 },
	rageShowText = true,
	rageGlow = false, -- pulsing border while rage is full
	rageCombatOnly = false, -- otherwise shown whenever in Bear Form
	rageInCat = false, -- also show the rage bar in Cat Form
	rageX = 0,
	rageY = -100,

	cpEnabled = true, -- Feral druid only: combo point bar, one segment per point, shown in Cat Form
	cpWidth = 200,
	cpHeight = 16,
	cpGap = 3, -- pixels between segments
	cpColor = { r = 1, g = 0.75, b = 0.1 },
	cpFullHighlight = true, -- recolor every segment while at the maximum number of points
	cpFullColor = { r = 1, g = 0.25, b = 0.1 },
	cpAsNumber = false, -- show the count as a number instead of segments
	cpFontSize = 36, -- size of that number
	cpGlow = true, -- pulsing border while you have at least cpGlowAt combo points
	cpGlowAt = 5,
	cpCombatOnly = false,
	cpX = 0,
	cpY = -130,

	energyEnabled = true, -- Feral druid only: energy bar shown in Cat Form, with a split line at energySplit
	energyWidth = 200,
	energyHeight = 20,
	energyColor = { r = 1, g = 0.9, b = 0.2 },
	energySplit = 50, -- energy value where the split line sits; energy past it is drawn in energyAboveColor. 0 = no line
	energyAboveColor = { r = 0.15, g = 0.9, b = 0.2 },
	energyAboveWhole = false, -- once energy reaches the line, draw the whole fill in energyAboveColor, not only the part past it
	energyGlow = true, -- once energy reaches the line, a pulsing border around the side past it (the whole bar with energyAboveWhole)
	energyShowText = true,
	energyCombatOnly = false,
	energyX = 0,
	energyY = -155,

	rpEnabled = true, -- Death Knight only: runic power bar with a split line at rpPercent
	rpWidth = 200,
	rpHeight = 20,
	rpColor = { r = 0, g = 0.82, b = 1 },
	rpShowText = true,
	rpPercent = 75, -- split line position as a percentage of the bar, and the point from which the bar glows
	rpGlow = true, -- pulsing border while runic power is at or above the threshold
	rpCombatOnly = false,
	rpX = 0,
	rpY = -100,

	bsEnabled = true, -- Blood Death Knight only: Bone Shield icon with its stacks and time left, drawn by the engine so it works in combat
	bsSize = 64,
	bsSwipe = true, -- cooldown swipe over the icon
	bsShowStacks = true,
	bsStackFontSize = 28,
	bsShowTimer = true,
	bsTimerFontSize = 18,
	bsTimerDecimals = 5, -- show tenths of a second below this many seconds; 0 = whole seconds only
	bsLowSeconds = 5, -- low time: the timer turns red and "REFRESH" shows below this many seconds left; 0 = never
	bsLowStacks = 5, -- low stacks: "REFRESH" shows below this many stacks; 0 = never
	bsLowWarn = true, -- in combat, the "REFRESH" message while the time or the stacks are low (compared by the engine)
	bsLowPlace = "above", -- the message's place: above | below | left | right of the icon, or free = its own spot on the screen (bsLowX / bsLowY, set by dragging it)
	bsLowFont = ns.DEFAULT_FONT, -- the message's font file
	bsLowFontSize = 22,
	bsCombatOnly = false,
	bsWarnMissing = true, -- in combat with no Bone Shield: a red pulsing warning icon in the tracker's place
	bsVoice = true, -- says "Refresh Bone Shield" in combat when the buff drops, falls under 5 stacks (Ossuary) or is under bsLowSeconds
	bsRefreshSpells = {}, -- spellID -> true/false: casts seen to refresh Bone Shield or not, for the voice's own clock
	bsX = 0,
	bsY = -170,

	-- Vengeance Demon Hunter only (Vengeance.lua)
	furyEnabled = true, -- Fury bar
	furyWidth = 200,
	furyHeight = 20,
	furyColor = { r = 0.79, g = 0.26, b = 0.99 },
	furyShowText = true,
	furySplit = 0, -- Fury value where a split line sits (the bar glows from there with furyGlow); 0 = no line
	furyGlow = true,
	furyCombatOnly = false,
	furyX = 0,
	furyY = -100,

	sfEnabled = true, -- Soul Fragments display
	sfStyle = "bar", -- bar: one pip per fragment | icon: the Soul Fragments icon with the count in its corner, like a buff
	sfHideEmpty = false, -- show nothing at all while you have no fragments (either style)
	sfIconSize = 48,
	sfIconFontSize = 20, -- the icon's count
	sfIconShowEmpty = true, -- icon style: a dim icon while you have no fragments (unless sfHideEmpty)
	sfPips = 6, -- pips drawn (the most fragments you can hold)
	sfWidth = 200,
	sfHeight = 14,
	sfGap = 3,
	sfColor = { r = 0.55, g = 0.3, b = 1 },
	sfFullHighlight = true, -- recolor every pip while all of them are full
	sfFullColor = { r = 1, g = 0.3, b = 0.9 },
	sfGlow = true, -- pulsing border from sfGlowAt fragments
	sfGlowAt = 4,
	sfShowNumber = false, -- the count as a number right of the pips
	sfFontSize = 20,
	sfCombatOnly = false,
	sfX = 0,
	sfY = -124,

	-- Vengeance: glows on the action bars from your Soul Fragments (and Voidfall), drawn so they work in combat
	glowSoulsEnabled = true,
	glowBombEnabled = true, -- Spirit Bomb glows from glowBombAt fragments
	glowBombAt = 5,
	glowBombStyle = "proc", -- proc | pulse
	glowBombColor = { r = 1, g = 0.82, b = 0.25 },
	glowBombVoid = true, -- and gets the Voidfall glow on top while Voidfall is ready
	glowCleaveEnabled = true, -- Soul Cleave glows from glowCleaveAt fragments
	glowCleaveAt = 3,
	glowCleaveStyle = "pulse",
	glowCleaveColor = { r = 0.4, g = 0.9, b = 1 },
	glowCleaveVoid = false,
	glowVoidEnabled = true, -- the Voidfall glow, at glowVoidAt stacks
	glowVoidAt = 3,
	glowVoidNeedsSouls = true, -- only while the spell's own fragment glow is on too
	glowVoidStyle = "proc",
	glowVoidColor = { r = 0.7, g = 0.3, b = 1 },
	glowSoulScale = 140, -- size of every Vengeance glow, percent
	glowSoulBright = 2, -- 1-3 stacked copies, brighter
	glowSoulThick = 4, -- thick border style, pixels
	glowMetaEnabled = true, -- Metamorphosis glows while Voidfall is at or below glowMetaMax stacks
	glowMetaMax = 1,
	glowMetaDuringFree = true, -- the paid one also glows while a free one (Untethered Rage) runs; off: held for 10 s per cast
	glowMetaStyle = "both",
	glowMetaColor = { r = 1, g = 0.25, b = 0.2 },

	vfEnabled = true, -- Voidfall (Annihilator) icon with its stacks, drawn by the engine so it works in combat
	vfSize = 44,
	vfFontSize = 24,
	vfReadyAt = 3, -- the stack number turns gold from this many stacks (0 = never)
	vfReadyColor = true,
	vfShowEmpty = true, -- a dim icon while you have no Voidfall
	vfCombatOnly = false,
	vfX = -134,
	vfY = -110,
	urEnabled = true, -- Untethered Rage (free Metamorphosis) icon with its time left, drawn by the engine so it works in combat; any DH spec
	urSize = 44,
	urSwipe = true, -- cooldown swipe over the icon
	urShowTimer = true,
	urTimerFontSize = 18,
	urShowEmpty = false, -- a dim icon while you have no Untethered Rage
	urCombatOnly = false,
	urGlow = true, -- a glow around the icon while you have Untethered Rage
	urGlowStyle = "proc", -- one of ns.SOUL_GLOW_STYLES (Vengeance.lua)
	urGlowColor = { r = 0.35, g = 1, b = 0.25 },
	urGlowScale = 140, -- the icon glow's own size, percent of the icon (the bar glows use glowSoulScale)
	urGlowBright = 2, -- 1-3 stacked copies, brighter
	urOnlyOnCooldown = false, -- icon and Metamorphosis glow only while Metamorphosis is on cooldown (off: a free one with Meta ready is a second Meta)
	urX = 134,
	urY = -110,
	fbEnabled = true, -- Vengeance: Fiery Brand icon: charges (green spare, yellow last, red none), the next charge, and the time left on its buff (your defensive)
	fbSize = 56,
	fbCombatOnly = false,
	fbCountFontSize = 22, -- the charges, bottom right
	fbShowTimer = true, -- the buff's time left, in the middle; the game keeps it, so every refresh shows
	fbTimerFontSize = 24,
	fbBuffSwipe = false, -- a swipe for the buff's time too (the recharge already has one)
	fbSwipe = true, -- recharge swipe: dark with no charge left, light with one
	fbShowRecharge = true, -- seconds until the next charge comes back, top left
	fbRechargeFontSize = 14,
	fbEmptyLook = "red", -- the icon while no charge is left: "red", "grey" or "none" (FieryBrand.lua)
	fbEmptyBorder = true, -- thin red border while no charge is left (over the glows)
	fbGlow = true, -- a glow around the icon while the buff is on you (a brand of yours is up)
	fbGlowStyle = "frame", -- one of ns.SOUL_GLOW_STYLES (Vengeance.lua); a thick border, unlike the gold ready glow
	fbGlowColor = { r = 1, g = 0.45, b = 0 },
	fbGlowScale = 140,
	fbGlowBright = 2,
	fbReadyGlow = true, -- the icon glows while you can press Fiery Brand, as its bar button does
	fbReadyGlowBoth = false, -- ...only with both charges in hand
	fbReadyGlowHold = true, -- ...and not while a brand of yours is up (the buff on you; the client closes the glow)
	fbX = -210,
	fbY = -110,
	cmEnabled = true, -- Demon Hunter: big Consume Magic icon while an enemy in the pull has a buff you can remove and it is ready (ConsumeMagic.lua)
	cmSize = 96,
	cmWhere = "best", -- best: the dungeons where the top players use it | all: every dungeon
	cmFilter = "mine", -- mine: buffs the game says you can remove | any: every removable buff, enrages too
	cmMarker = true, -- a small one beside that enemy's nameplate
	cmMarkerSize = 36,
	cmMarkerSide = "left", -- right | left | above | below the nameplate
	cmX = 0,
	cmY = 60,
	glowUrEnabled = true, -- Metamorphosis glows on the action bars while Untethered Rage is up
	glowUrStyle = "proc",
	glowUrColor = { r = 0.35, g = 1, b = 0.25 },
	urBarCountdown = true, -- a red countdown on the Metamorphosis bar buttons in the last 4 s of Untethered Rage (UR_WARN, Vengeance.lua)
	glowFfEnabled = true, -- Infernal Strike glows while a Felfire Fist buff is on you (it would place a Sigil of Flame)
	glowFfStyle = "proc",
	glowFfColor = { r = 1, g = 0.45, b = 0.1 },

	-- Brewmaster Monk only (Brewmaster.lua)
	stgEnabled = true, -- Stagger bar: green, yellow from stgModerateAt, red from stgHeavyAt (percent of maximum health, as the game's own)
	stgWidth = 200,
	stgHeight = 20,
	stgMax = 200, -- the bar is full at this percentage of maximum health (top +23/+24 keys: over 100 for 40% of the time, over 200 for 8%)
	stgModerateAt = 30,
	stgHeavyAt = 60,
	stgLines = true, -- a line at each of the two limits
	stgLightColor = { r = 0.52, g = 0.9, b = 0.52 },
	stgModerateColor = { r = 1, g = 0.85, b = 0.25 },
	stgHeavyColor = { r = 1, g = 0.25, b = 0.2 },
	stgShowText = true, -- percent of maximum health (the amount while the client hides it)
	stgGlow = true, -- pulsing red border from stgGlowAt
	stgGlowAt = 150, -- in top +23/+24 keys Stagger is heavy most of the time, so the glow has a limit of its own
	stgCombatOnly = false,
	stgX = 0,
	stgY = -100,

	pbEnabled = true, -- Purifying Brew icon: charges (green all, yellow last, red none) and the next charge
	pbSize = 48,
	pbCombatOnly = false,
	pbCountFontSize = 20,
	pbShowRecharge = true, -- seconds until the next charge, in the middle
	pbRechargeFontSize = 18,
	pbSwipe = true,
	pbEmptyLook = "red", -- the icon with no charge left: "red", "grey" or "none"
	pbGlow = true, -- glow while Stagger is high enough and a charge is in hand
	pbGlowIcon = true, -- ...around the icon
	pbGlowBars = true, -- ...on the action bar buttons
	-- In 12 top keys, +23 and +24 (2026-12-30), Stagger is heavy (60%) most of the time: from there on the glow would be lit
	-- for 60% of the fight. These limits: 21% of the time.
	pbGlowAt = 150, -- from this much Stagger (percent of maximum health)
	pbGlowFullAt = 100, -- from this much with every charge in hand
	pbGlowStyle = "proc", -- one of ns.SOUL_GLOW_STYLES (Vengeance.lua)
	pbGlowColor = { r = 0.2, g = 1, b = 0.65 },
	pbGlowScale = 140,
	pbGlowBright = 2,
	pbX = -134,
	pbY = -110,

	cbEnabled = true, -- Celestial Brew or Celestial Infusion icon (the one talented): its cooldown, and the time left on its buff
	cbSize = 48,
	cbCombatOnly = false,
	cbShowTimer = true, -- the buff's time left, in the middle
	cbTimerFontSize = 22,
	cbShowRecharge = true, -- the cooldown's seconds, top left
	cbRechargeFontSize = 14,
	cbSwipe = true,
	cbEmptyLook = "grey", -- the icon on cooldown
	cbGlow = true, -- a glow around the icon while the buff is on you
	cbGlowStyle = "frame",
	cbGlowColor = { r = 0.35, g = 0.75, b = 1 },
	cbGlowScale = 140,
	cbGlowBright = 2,
	cbReadyGlow = true, -- in combat, the icon glows gold while every charge is in hand
	cbX = 134,
	cbY = -110,

	shEnabled = true, -- Shuffle icon with its time left, drawn by the engine so it works in combat
	shSize = 44,
	shCombatOnly = false,
	shSwipe = true,
	shShowTimer = true,
	shTimerFontSize = 18,
	shLowSeconds = 3, -- low time: the timer turns red and "REFRESH" shows below this many seconds; 0 = never
	shWarnMissing = true, -- in combat with no Shuffle: a red pulsing warning icon in its place
	shLowWarn = true, -- in combat, "REFRESH" above the icon below shLowSeconds
	shLowFontSize = 18,
	shVoice = true, -- the game says "Refresh Shuffle" when it drops in combat
	shX = -190,
	shY = -110,

	hlEnabled = true, -- glows on the action bar buttons for special situations (Purifying Brew's is pbGlow above)
	hlCombatOnly = true,
	hlBarrel = true, -- Keg Smash: Empty Barrel is on you
	hlBarrelStyle = "proc",
	hlBarrelColor = { r = 1, g = 0.55, b = 0.15 },
	hlCelestial = true, -- Celestial Brew / Celestial Infusion: every charge in hand
	hlCelestialStyle = "proc",
	hlCelestialColor = { r = 1, g = 0.82, b = 0.25 },
	hlOx = true, -- Black Ox Brew: ready
	hlOxStyle = "proc",
	hlOxColor = { r = 0.4, g = 0.7, b = 1 },
	hlTouch = true, -- Touch of Death: ready, and usable on your target
	hlTouchStyle = "proc",
	hlTouchColor = { r = 1, g = 0.2, b = 0.2 },
	hlNiuzao = true, -- Invoke Niuzao: ready
	hlNiuzaoStyle = "proc",
	hlNiuzaoColor = { r = 0.75, g = 0.45, b = 1 },
	hlSweep = true, -- Leg Sweep: ready
	hlSweepStyle = "proc",
	hlSweepColor = { r = 1, g = 1, b = 1 },
	hlGlowScale = 140,
	hlGlowBright = 2,

	bmEnergyEnabled = true, -- energy bar (its own settings: the energy* ones above are the Feral Druid's)
	bmEnergyWidth = 200,
	bmEnergyHeight = 14,
	bmEnergyColor = { r = 1, g = 0.9, b = 0.2 },
	bmEnergyShowText = true,
	bmEnergySplit = 40, -- energy value where a line sits (40 = Keg Smash); 0 = no line
	bmEnergyGlow = false, -- pulsing border from the line on
	bmEnergyCombatOnly = false,
	bmEnergyX = 0,
	bmEnergyY = -124,

	edEnabled = true, -- row of the external defensives other players put on you, drawn by the engine so it works in combat
	edSize = 48,
	edMax = 4, -- icons shown at once (1 to 8)
	edSwipe = true, -- cooldown swipe over the icons
	edShowTimer = true,
	edTimerFontSize = 16,
	edGlow = true, -- pulsing golden border on each icon
	edCombatOnly = false,
	edOthers = true, -- also show external defensives that are not in the list on the page (unless switched off there)
	edOff = {}, -- first spell ID of each listed defensive that is switched off, see ns.EXTDEF_CATALOG
	edX = -260,
	edY = 40,

	potEnabled = true, -- one icon per combat potion in your bags, glowing while you can drink it (Potions.lua)
	potSize = 48,
	potGlow = true,
	potShowCount = true, -- how many you have, bottom right
	potCountFontSize = 16,
	potShowTimer = true, -- the cooldown's time left, in the middle
	potTimerFontSize = 18,
	potCombatOnly = false,
	potInstanceOnly = false, -- only in dungeons, raids and scenarios (delves)
	potShow = {}, -- Use: spell -> true/false, for potions switched on or off by hand (unset: the combat potions are shown)
	potX = 210,
	potY = -110,
	potSoonEnabled = true, -- the potion's icon in the middle of the screen for the last seconds of its cooldown (Potions.lua)
	potSoonSeconds = 5, -- the look and these defaults are KiraUI's Bloodlust icon; its place is right under that one
	potSoonSize = 48,
	potSoonFontSize = 22,
	potSoonGlow = true, -- the moving dashed border
	potSoonGlowColor = { r = 0.95, g = 0.95, b = 0.32 },
	potSoonGlowThick = 2,
	potSoonSay = false, -- say "Potion ready" when it is
	potSoonX = 0,
	potSoonY = 98,

	enrageEnabled = true, -- Druid only: panel listing the mobs that are enraged right now, i.e. where to cast Soothe
	enrageSay = true, -- say "Soothe" when a mob enrages
	enrageVoice = true, -- the game plays "Enrage" when a Season 2 enrage (e.g. Mother's Wrath) lands on a nameplate mob; works in dungeon combat
	enrageMarker = true, -- Soothe icon over the enraged mob's nameplate
	enrageMarkerSize = 40,
	enrageMarkerSide = "right", -- right | left | above | below the nameplate, clear of the raid markers
	enrageRecord = false, -- note what the client returns in combat into MonroTrackerDB.enrageLog (see /mtr enragelog)
	enrageMarkerFilter = "mine", -- mine: only enrages your class can remove | any: every dispellable buff (Magic too)
	enrageWidth = 230,
	enrageRows = 4, -- mobs listed at once
	enrageX = 260,
	enrageY = 40,

	dispelEnabled = true, -- Druid only: says "Dispel poison" / "Dispel curse" when someone in your group has one and your dispel is ready
	dispelPoison = true,
	dispelCurse = true,
	dispelSelf = true, -- also announce debuffs on yourself
	dispelCombatOnly = false,

	absorbEnabled = true, -- Power Word: Shield icon with the total absorb on you, shown while you have any absorb
	absorbFrenziedOnly = false, -- only while Frenzied Regeneration is active
	absorbSize = 64,
	absorbFontSize = 20,
	absorbX = -120,
	absorbY = 0,

	-- Voice reminders (Reminders.lua / Voice.lua); voiceName is unset for "Automatic"
	trinketEnabled = true, -- "Trinket ready" when the selected on-use trinket comes off cooldown
	trinketItemID = nil,
	trinketGlow = true, -- glow the trinket on the default action bars while it can be used
	glowEnabled = true, -- master switch for the Glow page: abilities that glow on the action bars while they can be used
	glowSpells = {}, -- class token -> { { spellID, enabled }, ... }, see AbilityGlow.lua
	glowNeedsPower = true, -- abilities with a cost (Chaos Nova: 25 Fury) glow only while you can pay it
	dhFieryBrandHold = true, -- Demon Hunter: Fiery Brand does not glow while its buff (the defensive) is on you
	dhFieryBrandHoldSeconds = 12, -- the hold after each cast where the buff cannot be followed (the buff's own length)
	dhMetaHold = true, -- Demon Hunter: Metamorphosis does not glow while it is up (the buff, or 10 s per cast in combat)
	dkHeartStrikeDecay = true, -- Death Knight: glow Heart Strike on the action bars while the Death and Decay buff is on you
	heartEnabled = true, -- "Heart of the Wild ready"
	apexEnabled = true, -- "Apex" when Wild Guardian's Answered Calling procs
	weaponEnabled = true, -- Death Knight: "Weapon" when Dancing Rune Weapon comes up, cast by you or triggered by a talent
	cooldownMemory = {}, -- "item:<id>" / "spell:<id>" -> longest cooldown seen, used when the client hides cooldowns

	minimap = { hide = false, angle = 200 }, -- minimap button; angle in degrees around the minimap
}

local function ApplyDefaults(dst, src)
	for k, v in pairs(src) do
		if dst[k] == nil then
			if type(v) == "table" then
				dst[k] = {}
				ApplyDefaults(dst[k], v)
			else
				dst[k] = v
			end
		end
	end
end

-- Saved settings -----------------------------------------------------------------
-- Every character has settings and positions of its own, in MonroTrackerDB.chars["Name - Realm"]; ns.db is the table of the
-- one being played. Until 2026-12-30 all characters shared one set, kept in MonroTrackerDB itself. That set stays there,
-- never edited again, as what each character starts from at its first login with this version (a copy).
-- The diagnostic records (RECORDS) are no settings: they stay in MonroTrackerDB itself and are not copied.
local RECORDS = {
	brewDiag = true, brewErrors = true, consumeDiag = true, enrageErrors = true, enrageLog = true, glowGateDiag = true,
	potionDiag = true, vengeanceDiag = true, vengeanceErrors = true,
}

local function CharacterSettings()
	-- Unmodified, as AceDB does it: UnitName can return an altered name, which would look like a new character.
	local key = UnitNameUnmodified("player") .. " - " .. GetRealmName()
	local chars = MonroTrackerDB.chars
	if not chars then
		chars = {}
		MonroTrackerDB.chars = chars
	end
	if not chars[key] then
		local mine = {}
		for k, v in pairs(MonroTrackerDB) do
			if k ~= "chars" and not RECORDS[k] then
				mine[k] = type(v) == "table" and CopyTable(v) or v
			end
		end
		chars[key] = mine
	end
	return chars[key]
end

function ns.Print(msg)
	print("|cff33ff99MonroTracker|r: " .. tostring(msg))
end

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("ADDON_LOADED")
eventFrame:SetScript("OnEvent", function(self, event, arg1)
	if event == "ADDON_LOADED" and arg1 == ADDON_NAME then
		MonroTrackerDB = MonroTrackerDB or {}
		local old = CharacterSettings()
		-- The Moonfire count feature was removed; its icon position and size now belong to the proc indicator.
		if old.moonCountX ~= nil then
			old.indX, old.indY, old.indicatorSize = old.moonCountX, old.moonCountY, old.moonCountSize
		end
		-- The Bone Shield voice reminder was replaced by the Bone Shield tracker.
		for _, k in ipairs({ "boneEnabled", "boneStacks", "boneSeconds", "boneLossSeconds", "boneLog", "bsShowMissing" }) do
			old[k] = nil
		end
		for _, k in ipairs({ "moonCountEnabled", "moonCountSize", "moonCountFontSize", "moonCountColor", "moonCountX", "moonCountY" }) do
			old[k] = nil
		end
		-- The Bone Shield "REFRESH" message used to scale with the icon; its size is now a setting, starting from what was shown.
		if old.bsLowFontSize == nil and type(old.bsSize) == "number" then
			old.bsLowFontSize = math.max(12, math.floor(old.bsSize * 0.34 + 0.5))
		end
		-- 2026-12-08: the enrage log answered its question (in dungeon combat every enemy buff read is refused), so recording
		-- stops and the log goes. The short-lived "spells" marker filter is gone too (it errored on enemies in combat).
		if not old.enrageLogRetired then
			old.enrageLogRetired = true
			old.enrageRecord, old.enrageLog = nil, nil
		end
		if old.enrageMarkerFilter == "spells" then
			old.enrageMarkerFilter = nil
		end
		old.enrageSpellMarker = nil
		-- 2026-12-16: the Felfire Fist glow watches both of its buffs; its "also out of combat" option is gone.
		old.glowFfOutOfCombat = nil
		-- 2026-12-18: the Untethered Rage icon was hidden while Metamorphosis was ready (urOnlyOnCooldown, on by default),
		-- on the belief that a press then used both. The combat logs show it uses the free one and keeps the charge, so
		-- that is a second Meta to press; the option is now off by default and every saved "on" goes back to it, once.
		if not old.urShowWhileReadyV2 then
			old.urShowWhileReadyV2 = true
			old.urOnlyOnCooldown = nil
		end
		-- 2026-12-18: the Fiery Brand icon's glow while a brand is up first defaulted to an orange Blizzard proc, too
		-- close to the gold ready glow (the user wants the two clearly apart); it now defaults to a thick border. A look
		-- still at that first default moves to the new one, once.
		if not old.fbActiveLookV2 then
			old.fbActiveLookV2 = true
			if old.fbGlowStyle == "proc" then
				old.fbGlowStyle = nil
			end
			local c = old.fbGlowColor
			if type(c) == "table" and c.r == 1 and c.g == 0.55 and c.b == 0.1 then
				old.fbGlowColor = nil
			end
		end
		-- 2026-12-18: "Grey icon at 0 charges" (fbDimEmpty) became a choice of red, grey or as it is, red by default; a
		-- grey icon switched off stays as it is.
		if old.fbDimEmpty ~= nil then
			if old.fbDimEmpty == false and old.fbEmptyLook == nil then
				old.fbEmptyLook = "none"
			end
			old.fbDimEmpty = nil
		end
		-- 2026-12-18: Metamorphosis on the Glow page lit its bar buttons gold with 44 s of cooldown left (screenshot): its
		-- tracker had measured the recharge at 11.6 s (it is about 70 s; the client said the recharge stopped while the
		-- cooldown went on). The Vengeance page's Metamorphosis and Untethered Rage glows already cover it, so it leaves the
		-- Demon Hunter list, once, and the wrong length goes with it (it can be added back and is then measured again).
		if not old.dhMetaOffGlowList then
			old.dhMetaOffGlowList = true
			local list = type(old.glowSpells) == "table" and old.glowSpells.DEMONHUNTER
			if type(list) == "table" then
				for i = #list, 1, -1 do
					local e = list[i]
					if type(e) == "table" and (e.spellID == 187827 or e.spellID == 191427) then
						table.remove(list, i)
					end
				end
			end
			if type(old.rechargeLearned) == "table" then
				old.rechargeLearned[187827] = nil
			end
			if type(old.cooldownMemory) == "table" then
				old.cooldownMemory["spell:187827"] = nil
			end
		end
		-- The first Brewmaster glows pointed at every button of the rotation, which was too much (2026-12-30). They are for
		-- special situations now: the purify limits go up, if they are still the first ones, and the rest is cleared out.
		-- (Invoke Niuzao's glow came back later the same day, on request; clearing its first look here is still right.)
		if not old.brewSpecialGlows then
			old.brewSpecialGlows = true
			if old.pbGlowAt == 60 and old.pbGlowFullAt == 30 then
				old.pbGlowAt, old.pbGlowFullAt = nil, nil
			end
			for _, k in ipairs({ "hlLoop", "hlNiuzao", "hlChi" }) do
				old[k], old[k .. "Style"], old[k .. "Color"] = nil, nil, nil
			end
			if type(old.cooldownMemory) == "table" then
				for _, id in ipairs({ 121253, 115181, 205523, 100780 }) do
					old.cooldownMemory["attack:" .. id] = nil
				end
			end
		end
		ApplyDefaults(old, ns.defaults)
		ns.db = old
		if ns.InitDisplay then
			ns.InitDisplay()
		end
		if ns.InitConfig then
			ns.InitConfig()
		end
		self:UnregisterEvent("ADDON_LOADED")
	end
end)

function ns.PrintHelp()
	ns.Print("commands")
	print("  /mtr - open the configuration panel")
	print("  /mtr unlock - show the text and Moonfire indicator and unlock them for dragging (run again to lock)")
	print("  /mtr minimap - show or hide the minimap button")
	print("  /mtr reset - reset this character's settings and positions to defaults")
	print("  /mtr glowdebug - show why the trinket and the Glow page's abilities are or are not glowing")
	print("  /mtr spy - print your casts and new buffs (to find proc spell IDs); run again to stop")
	print("  /mtr cddebug - show what the trinket / Heart of the Wild voice reminders see right now")
	print("  /mtr trackerdebug - show what the client reports for each ability tracker and what the addon makes of it")
	print("  /mtr enragedebug - show what the client lets the enrage panel read on each enemy nameplate")
	print("  /mtr dispeldebug - show what the client lets the dispel callout read on each group member")
	print("  /mtr bonedebug - show what the Bone Shield tracker reads, whether the engine display is built and the state of its warning and voice")
	print("  /mtr extdefdebug - show whether the external defensives display is built and what is switched on")
	print("  /mtr potiondebug - show the potions found in your bags and what the client reports for their cooldowns")
	print("  /mtr rpdebug - show what the client reports for the runic power bar and its glow")
	print("  /mtr absorbdebug - show what the client reports for the absorb icon")
	print("  /mtr cpdebug - show what the client reports for the combo point bar")
	print("  /mtr vengeancedebug - show what the Fury, Soul Fragments, Voidfall, Untethered Rage, Felfire Fist and Consume Magic displays read (and which Voidfall IDs are on you)")
	print("  /mtr brewdebug - show what the Stagger, Purifying Brew, Celestial Brew, Shuffle and energy displays read (Brewmaster Monk)")
	print("  /mtr energydebug - show what the client reports for the energy bar and where its split line is")
	print("  /mtr enragelog [clear|on|off] - the enrage panel notes what the client returns in combat; saved on /reload")
end

-- The one-time changes to saved settings made at login (see ADDON_LOADED), by the name each is noted under once done.
local MIGRATIONS = { "enrageLogRetired", "urShowWhileReadyV2", "fbActiveLookV2", "dhMetaOffGlowList", "brewSpecialGlows" }

-- This character's settings only; the other characters keep theirs.
function ns.ResetAll()
	wipe(ns.db)
	-- The defaults are already the current ones: without these notes the next login would run the one-time changes again,
	-- over whatever has been set since the reset.
	for _, key in ipairs(MIGRATIONS) do
		ns.db[key] = true
	end
	ApplyDefaults(ns.db, ns.defaults)
	ns.SetUnlocked(false)
	ns.Print("this character's settings were reset")
end

SLASH_MONROTRACKER1 = "/mtr"
SLASH_MONROTRACKER2 = "/monrotracker"
SLASH_MONROTRACKER3 = "/druidm" -- old names, still accepted
SLASH_MONROTRACKER4 = "/druidmonro"
SlashCmdList["MONROTRACKER"] = function(msg)
	if not ns.db then
		return
	end
	local cmd = strtrim(msg or ""):lower()
	if cmd == "" or cmd == "config" then
		ns.OpenConfig()
	elseif cmd == "unlock" or cmd == "lock" then
		ns.SetUnlocked(not ns.unlocked)
		ns.Print(ns.unlocked and "unlocked - drag the text, then run /mtr unlock again" or "locked")
	elseif cmd == "minimap" then
		ns.db.minimap.hide = not ns.db.minimap.hide
		ns.Apply()
		ns.RefreshConfig()
		ns.Print("minimap button " .. (ns.db.minimap.hide and "hidden" or "shown"))
	elseif cmd == "absorbdebug" then
		ns.AbsorbDebug()
	elseif cmd == "glowdebug" then
		ns.GlowDebug()
	elseif cmd == "spy" then
		ns.ToggleSpy()
	elseif cmd == "cddebug" then
		ns.CooldownDebug()
	elseif cmd == "trackerdebug" then
		ns.TrackerDebug()
	elseif cmd == "enragedebug" then
		ns.EnrageDebug()
	elseif cmd == "dispeldebug" then
		ns.DispelDebug()
	elseif cmd == "bonedebug" then
		ns.BoneShieldDebug()
	elseif cmd == "extdefdebug" then
		ns.ExtDefDebug()
	elseif cmd == "potiondebug" then
		ns.PotionDebug()
	elseif cmd == "rpdebug" then
		ns.RunicPowerDebug()
	elseif cmd == "cpdebug" then
		ns.ComboPointsDebug()
	elseif cmd == "vengeancedebug" or cmd == "vdhdebug" then
		ns.VengeanceDebug()
	elseif cmd == "brewdebug" or cmd == "brewmasterdebug" then
		ns.BrewmasterDebug()
	elseif cmd == "energydebug" then
		ns.EnergyDebug()
	elseif cmd == "enragelog" or cmd:sub(1, 10) == "enragelog " then
		ns.EnrageLogCommand(strtrim(cmd:sub(11)))
	elseif cmd == "reset" then
		ns.ResetAll()
	else
		ns.PrintHelp()
	end
end
