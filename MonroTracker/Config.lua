local ADDON_NAME, ns = ...

local panel, category
local widgets = {} -- main panel widgets with a Refresh method
local trackerWidgets = {} -- tracker editor widgets with a Refresh method
local openCount = 0
local refreshReported = {} -- widget key -> true once its refresh error was printed

local BUILTIN_FONTS = {
	{ name = "Friz Quadrata", path = "Fonts\\FRIZQT__.TTF" },
	{ name = "Arial Narrow", path = "Fonts\\ARIALN.TTF" },
	{ name = "Morpheus", path = "Fonts\\MORPHEUS.TTF" },
	{ name = "Skurri", path = "Fonts\\skurri.ttf" },
	{ name = "2002", path = "Fonts\\2002.TTF" },
	{ name = "2002 Bold", path = "Fonts\\2002B.TTF" },
}

-- Built-in fonts plus anything registered with LibSharedMedia (if some addon provides it).
local function GetFonts()
	local fonts, seen = {}, {}
	for _, f in ipairs(BUILTIN_FONTS) do
		fonts[#fonts + 1] = f
		seen[f.path:lower()] = true
	end
	local lsm = LibStub and LibStub("LibSharedMedia-3.0", true)
	if lsm then
		local extra = {}
		for name, path in pairs(lsm:HashTable("font")) do
			if not seen[path:lower()] then
				extra[#extra + 1] = { name = name, path = path }
			end
		end
		table.sort(extra, function(a, b)
			return a.name < b.name
		end)
		for _, f in ipairs(extra) do
			fonts[#fonts + 1] = f
		end
	end
	return fonts
end

-- Widget helpers -------------------------------------------------------------

local function Label(parent, text, x, y, template)
	local fs = parent:CreateFontString(nil, "ARTWORK", template or "GameFontNormal")
	fs:SetPoint("TOPLEFT", x, y)
	fs:SetText(text)
	return fs
end

local function Checkbox(parent, label, x, y, get, set)
	local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
	cb:SetPoint("TOPLEFT", x, y)
	cb.Text:SetText(label)
	cb:SetScript("OnClick", function(self)
		set(self:GetChecked() and true or false)
		ns.Apply()
	end)
	cb.Refresh = function(self)
		self:SetChecked(get())
	end
	return cb
end

-- Plain slider built from textures so it does not depend on Blizzard's slider templates.
local function Slider(parent, label, x, y, minV, maxV, step, get, set)
	Label(parent, label, x, y)
	local s = CreateFrame("Slider", nil, parent)
	s:SetPoint("TOPLEFT", x, y - 24)
	s:SetSize(220, 16)
	s:SetOrientation("HORIZONTAL")
	s:SetMinMaxValues(minV, maxV)
	s:SetValueStep(step)
	s:SetObeyStepOnDrag(true)
	s:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
	local track = s:CreateTexture(nil, "BACKGROUND")
	track:SetPoint("LEFT")
	track:SetPoint("RIGHT")
	track:SetHeight(4)
	track:SetColorTexture(0.3, 0.3, 0.3, 0.9)
	local value = s:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	value:SetPoint("LEFT", s, "RIGHT", 10, 0)
	s:SetScript("OnValueChanged", function(self, v)
		v = math.floor(v + 0.5)
		value:SetText(v)
		if v ~= get() then
			set(v)
			ns.Apply()
		end
	end)
	s.Refresh = function(self)
		self:SetValue(get())
		value:SetText(get())
	end
	return s
end

local function ColorSwatch(parent, x, y, getColor)
	local btn = CreateFrame("Button", nil, parent)
	btn:SetPoint("TOPLEFT", x, y)
	btn:SetSize(28, 28)
	local border = btn:CreateTexture(nil, "BACKGROUND")
	border:SetAllPoints()
	border:SetColorTexture(1, 1, 1, 1)
	local fill = btn:CreateTexture(nil, "ARTWORK")
	fill:SetPoint("TOPLEFT", 2, -2)
	fill:SetPoint("BOTTOMRIGHT", -2, 2)

	btn:SetScript("OnClick", function()
		-- The color picked for stays the same while the picker is open, even when another tracker is selected meanwhile.
		local c = getColor()
		local function setColor(r, g, b)
			c.r, c.g, c.b = r, g, b
			if c == getColor() then
				fill:SetColorTexture(r, g, b, 1)
			end
			ns.Apply()
		end
		ColorPickerFrame:SetupColorPickerAndShow({
			r = c.r,
			g = c.g,
			b = c.b,
			hasOpacity = false,
			swatchFunc = function()
				setColor(ColorPickerFrame:GetColorRGB())
			end,
			cancelFunc = function(previous)
				setColor(previous.r, previous.g, previous.b)
			end,
		})
	end)
	btn.Refresh = function()
		local c = getColor()
		fill:SetColorTexture(c.r, c.g, c.b, 1)
	end
	return btn
end

local function Dropdown(parent, x, y, width, items, isSelected, onSelect)
	local dd = CreateFrame("DropdownButton", nil, parent, "WowStyle1DropdownTemplate")
	dd:SetPoint("TOPLEFT", x, y)
	dd:SetWidth(width)
	dd:SetupMenu(function(_, root)
		root:SetScrollMode(260)
		for _, item in ipairs(items()) do
			root:CreateRadio(item.name, function()
				return isSelected(item)
			end, function()
				onSelect(item)
				ns.Apply()
			end)
		end
	end)
	dd.Refresh = function(self)
		self:GenerateMenu()
	end
	return dd
end

local function TextBox(parent, x, y, width, maxLetters, onCommit, onChange)
	local edit = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
	edit:SetPoint("TOPLEFT", x, y)
	edit:SetSize(width, 24)
	edit:SetAutoFocus(false)
	edit:SetMaxLetters(maxLetters)
	if onChange then
		edit:SetScript("OnTextChanged", function(self, userInput)
			if userInput then
				onChange(self:GetText())
			end
		end)
	end
	edit:SetScript("OnEscapePressed", edit.ClearFocus)
	edit:SetScript("OnEnterPressed", edit.ClearFocus)
	if onCommit then
		edit:SetScript("OnEditFocusLost", function(self)
			onCommit(self:GetText())
		end)
	end
	return edit
end

local function ActionButton(parent, label, width, onClick)
	local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(width, 26)
	b:SetText(label)
	b:SetScript("OnClick", onClick)
	return b
end

local function TrackConfigVisibility(p)
	p:SetScript("OnShow", function()
		openCount = openCount + 1
		ns.configOpen = true
		ns.RefreshConfig()
		ns.Apply()
	end)
	p:SetScript("OnHide", function()
		openCount = math.max(0, openCount - 1)
		ns.configOpen = openCount > 0
		ns.Apply()
	end)
end

-- Panels and pages -----------------------------------------------------------

local NAV_WIDTH = 150
local NAV_ROW = 24 -- a Demon Hunter's 18 entries just clear the buttons at the bottom of the sidebar
local DIM_ALPHA = 0.45

local navItems = {} -- sidebar entries, each with a Refresh method

local function RefreshNav()
	for _, item in ipairs(navItems) do
		item:Refresh()
	end
end

local function Border(f, r, g, b, a)
	local function edge(p1, p2, w, h)
		local t = f:CreateTexture(nil, "BORDER")
		t:SetColorTexture(r, g, b, a)
		t:SetPoint(p1)
		t:SetPoint(p2)
		if w then
			t:SetWidth(w)
		end
		if h then
			t:SetHeight(h)
		end
	end
	edge("TOPLEFT", "TOPRIGHT", nil, 1)
	edge("BOTTOMLEFT", "BOTTOMRIGHT", nil, 1)
	edge("TOPLEFT", "BOTTOMLEFT", 1, nil)
	edge("TOPRIGHT", "BOTTOMRIGHT", 1, nil)
end

-- A titled box that groups related controls; put them in `panel.content`.
-- With `get`/`set` the title becomes a checkbox (`panel.toggle`) that switches the whole feature on
-- or off and dims the controls while it is off.
local function Panel(parent, title, get, set)
	local p = CreateFrame("Frame", nil, parent)
	local bg = p:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints()
	bg:SetColorTexture(0, 0, 0, 0.3)
	Border(p, 1, 1, 1, 0.12)

	local divider = p:CreateTexture(nil, "ARTWORK")
	divider:SetPoint("TOPLEFT", 8, -38)
	divider:SetPoint("TOPRIGHT", -8, -38)
	divider:SetHeight(1)
	divider:SetColorTexture(1, 1, 1, 0.12)

	p.content = CreateFrame("Frame", nil, p)
	p.content:SetPoint("TOPLEFT", 12, -50)
	p.content:SetPoint("BOTTOMRIGHT", -12, 12)

	if get then
		local function dim(on)
			p.content:SetAlpha(on and 1 or DIM_ALPHA)
		end
		local toggle = Checkbox(p, title, 6, -4, get, function(v)
			set(v)
			dim(v)
			RefreshNav()
		end)
		toggle.Text:SetFontObject("GameFontNormalLarge")
		local refresh = toggle.Refresh
		toggle.Refresh = function(self)
			refresh(self)
			dim(get())
		end
		p.toggle = toggle
	else
		Label(p, title, 12, -12, "GameFontNormalLarge")
	end
	return p
end

local SUGGEST_ROWS = 6
local SUGGEST_ROW_HEIGHT = 22

-- The abilities whose name contains what is typed in `edit`, listed under it: the first is the one Enter takes, a click
-- takes any (onPick gets its spell ID). Call list:Update(text) as the text changes.
local function SpellSuggestions(edit, width, onPick)
	local list = CreateFrame("Frame", nil, edit)
	list:SetFrameStrata("FULLSCREEN_DIALOG") -- over the controls below the box, like a dropdown's menu
	list:SetIgnoreParentAlpha(true) -- readable on a page that is dimmed because its feature is off
	list:SetPoint("TOPLEFT", edit, "BOTTOMLEFT", -6, 0)
	list:SetWidth(width)
	list:EnableMouse(true)
	local bg = list:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints()
	bg:SetColorTexture(0.06, 0.06, 0.06, 0.97)
	Border(list, 1, 1, 1, 0.3)
	list:Hide()
	list:SetScript("OnHide", list.Hide) -- closed with its page, so it is not there again when the page is

	local rows = {}
	for i = 1, SUGGEST_ROWS do
		local row = CreateFrame("Button", nil, list)
		row:SetHeight(SUGGEST_ROW_HEIGHT)
		row:SetPoint("TOPLEFT", 2, -2 - (i - 1) * SUGGEST_ROW_HEIGHT)
		row:SetPoint("TOPRIGHT", -2, -2 - (i - 1) * SUGGEST_ROW_HEIGHT)
		local hover = row:CreateTexture(nil, "HIGHLIGHT")
		hover:SetAllPoints()
		hover:SetColorTexture(1, 1, 1, 0.12)
		row.icon = row:CreateTexture(nil, "ARTWORK")
		row.icon:SetSize(18, 18)
		row.icon:SetPoint("LEFT", 4, 0)
		row.name = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
		row.name:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
		row.name:SetPoint("RIGHT", i == 1 and -42 or -6, 0) -- the first one has "Enter" at its end
		row.name:SetJustifyH("LEFT")
		row.name:SetWordWrap(false)
		row:SetScript("OnClick", function(self)
			onPick(self.spellID)
		end)
		rows[i] = row
	end
	local first = rows[1]:CreateTexture(nil, "BACKGROUND")
	first:SetAllPoints()
	first:SetColorTexture(1, 0.82, 0, 0.2)
	local key = rows[1]:CreateFontString(nil, "ARTWORK", "GameFontDisable")
	key:SetPoint("RIGHT", -6, 0)
	key:SetText("Enter")

	function list:Update(text)
		local matches = ns.FindSpells(text)
		for i, row in ipairs(rows) do
			local m = matches[i]
			if m then
				row.spellID = m.id
				row.icon:SetTexture(m.icon or 134400)
				row.name:SetText(m.name)
			end
			row:SetShown(m ~= nil)
		end
		self:SetHeight(4 + math.min(#matches, SUGGEST_ROWS) * SUGGEST_ROW_HEIGHT)
		self:SetShown(#matches > 0)
	end
	return list
end

-- A text box for an ability: its name, part of it, or a spell ID, with the abilities that fit listed under it.
--   onCommit(text, id) - one was taken from the list (Enter or a click), or, with no id, the box was left: a part of a name
--                        is no more than a guess then, so it should not count
--   onEdit()           - the text is being changed
--   current()          - optional: the text the box rests at, which is nothing to look up
local function SpellBox(parent, x, y, width, listWidth, onCommit, onEdit, current)
	local edit, list
	edit = TextBox(parent, x, y, width, 60, function(text)
		if list:IsVisible() and list:IsMouseOver() then
			return -- the click that took the focus is on its way to the list
		end
		list:Hide()
		onCommit(text)
	end, function(text)
		onEdit()
		list:Update(text)
	end)
	local function Take(id)
		list:Hide()
		onCommit(edit:GetText(), id)
		edit:ClearFocus()
	end
	list = SpellSuggestions(edit, listWidth, Take)
	local function Resting()
		return current ~= nil and edit:GetText() == current()
	end
	edit:SetScript("OnEnterPressed", function(self)
		local best = not Resting() and ns.FindSpells(self:GetText())[1]
		if best then
			Take(best.id)
		else
			list:Hide()
			self:ClearFocus()
		end
	end)
	edit:SetScript("OnEscapePressed", function(self)
		list:Hide()
		self:ClearFocus()
	end)
	edit:SetScript("OnEditFocusGained", function(self)
		onEdit()
		if not Resting() then
			list:Update(self:GetText())
		end
	end)
	edit.suggestions = list
	return edit
end

local SPELL_NOT_FOUND = "|cffff5555Spell not found|r - type the name of a spell you know, or part of it, or its ID"

local content -- right-hand area that holds the pages
local pages = {}
local currentPage = "general"

local PAGE_TOP = -72 -- where a page's panels start: room for the title and a description of two or three lines
local DESCRIPTION_TOP = -32
local DESCRIPTION_GAP = 8 -- least space between the description and the first panel

-- A page fills the content area. Returns the frame its panels go on, placed at PAGE_TOP in it: that frame moves down when
-- the description needs more room (its length, or a UI font that runs wide), so the text never runs into the panels.
local function Page(key, title, description)
	local f = CreateFrame("Frame", nil, content)
	f:SetAllPoints()
	f:Hide()
	Label(f, title, 0, 0, "GameFontNormalHuge")
	local d = Label(f, description, 0, DESCRIPTION_TOP, "GameFontHighlight")
	d:SetJustifyH("LEFT")

	local body = CreateFrame("Frame", nil, f)
	body:SetPoint("TOPLEFT")
	body:SetPoint("BOTTOMRIGHT")
	-- The text's height is known only once the page has its width, which the settings window gives it when it opens.
	local function Fit()
		local width = f:GetWidth()
		if width < 1 then
			return
		end
		d:SetWidth(width)
		local bottom = DESCRIPTION_TOP - math.ceil(d:GetStringHeight()) - DESCRIPTION_GAP
		body:SetPoint("TOPLEFT", 0, math.min(0, bottom - PAGE_TOP))
	end
	f:SetScript("OnShow", Fit)
	f:SetScript("OnSizeChanged", Fit)

	pages[key] = f
	return body
end

local function SelectPage(key)
	currentPage = key
	for k, page in pairs(pages) do
		page:SetShown(k == key)
	end
	for _, item in ipairs(navItems) do
		item.selectedTex:SetShown(item.key == key)
	end
end

-- Sidebar entry; `isOn` (optional) drives the green/grey status dot for feature pages.
local function NavItem(parent, key, label, y, isOn)
	local b = CreateFrame("Button", nil, parent)
	b:SetSize(NAV_WIDTH, NAV_ROW)
	b:SetPoint("TOPLEFT", 0, y)
	b.key = key
	b.selectedTex = b:CreateTexture(nil, "BACKGROUND")
	b.selectedTex:SetAllPoints()
	b.selectedTex:SetColorTexture(1, 0.82, 0, 0.2)
	b.selectedTex:Hide()
	local hover = b:CreateTexture(nil, "HIGHLIGHT")
	hover:SetAllPoints()
	hover:SetColorTexture(1, 1, 1, 0.08)
	b.dot = b:CreateTexture(nil, "ARTWORK")
	b.dot:SetSize(8, 8)
	b.dot:SetPoint("LEFT", 8, 0)
	local text = b:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	text:SetPoint("LEFT", 24, 0)
	text:SetText(label)
	b:SetScript("OnClick", function()
		SelectPage(key)
	end)
	b.Refresh = function(self)
		if isOn then
			local on = isOn()
			self.dot:SetColorTexture(on and 0.2 or 0.4, on and 0.9 or 0.4, on and 0.4 or 0.4, 1)
			self.dot:Show()
		else
			self.dot:Hide()
		end
	end
	navItems[#navItems + 1] = b
	return b
end

-- Pages ----------------------------------------------------------------------

local function BuildGeneralPage()
	local description = "Every setting and position is saved for this character only."
	if not ns.IsDruid() then
		description = description .. " Druid-only features (Bear Form text, Moonfire indicator, Rage panel, combo point and energy bars, Enrage panel, Heart of the Wild "
			.. "and Apex reminders) are hidden on this character."
	end
	local page = Page("general", "General", description)

	local ui = Panel(page, "Interface")
	ui:SetPoint("TOPLEFT", 0, PAGE_TOP)
	ui:SetPoint("TOPRIGHT", 0, PAGE_TOP)
	ui:SetHeight(100)
	widgets.minimap = Checkbox(ui.content, "Show minimap button", 0, 0, function()
		return not ns.db.minimap.hide
	end, function(v)
		ns.db.minimap.hide = not v
	end)

	local cmds = Panel(page, "Slash commands")
	cmds:SetPoint("TOPLEFT", ui, "BOTTOMLEFT", 0, -12)
	cmds:SetPoint("TOPRIGHT", ui, "BOTTOMRIGHT", 0, -12)
	cmds:SetHeight(150)
	local list = cmds.content:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	list:SetPoint("TOPLEFT")
	list:SetPoint("TOPRIGHT")
	list:SetJustifyH("LEFT")
	list:SetSpacing(4)
	list:SetText(
		"|cff33ff99/mtr|r  open these settings\n"
			.. "|cff33ff99/mtr unlock|r  show and drag every element (run again to lock)\n"
			.. "|cff33ff99/mtr minimap|r  show or hide the minimap button\n"
			.. "|cff33ff99/mtr reset|r  reset this character's settings and positions"
	)
end

local function BuildBearPage()
	local page = Page("bear", "Bear Form text", "Warns you while you are not in Bear Form. Feral druids are also fine in Cat Form.")
	local p = Panel(page, "Show the text", function()
		return ns.db.textEnabled
	end, function(v)
		ns.db.textEnabled = v
	end)
	p:SetPoint("TOPLEFT", 0, PAGE_TOP)
	p:SetPoint("TOPRIGHT", 0, PAGE_TOP)
	p:SetHeight(320)
	widgets.textEnabled = p.toggle
	local c = p.content

	Label(c, "Text", 0, 0)
	widgets.edit = TextBox(c, 8, -18, 300, 80, nil, function(text)
		ns.db.text = text
		ns.Apply()
	end)
	widgets.edit.Refresh = function(self)
		self:SetText(ns.db.text)
		self:SetCursorPosition(0)
	end

	Label(c, "Font", 0, -56)
	widgets.font = Dropdown(c, 0, -74, 220, GetFonts, function(item)
		return ns.db.fontPath == item.path
	end, function(item)
		ns.db.fontPath = item.path
	end)

	Label(c, "Color", 250, -56)
	widgets.color = ColorSwatch(c, 250, -76, function()
		return ns.db.color
	end)

	widgets.size = Slider(c, "Font size", 0, -116, 12, 96, 1, function()
		return ns.db.fontSize
	end, function(v)
		ns.db.fontSize = v
	end)

	widgets.outline = Checkbox(c, "Outline", 300, -136, function()
		return ns.db.outline
	end, function(v)
		ns.db.outline = v
	end)

	widgets.textCombatOnly = Checkbox(c, "Only show in combat", 0, -176, function()
		return ns.db.textCombatOnly
	end, function(v)
		ns.db.textCombatOnly = v
	end)

	widgets.textDungeonOnly = Checkbox(c, "Only show in dungeons", 0, -206, function()
		return ns.db.textDungeonOnly
	end, function(v)
		ns.db.textDungeonOnly = v
	end)
end

local function BuildIndicatorPage()
	local page = Page(
		"indicator",
		"Moonfire proc indicator",
		"Shows an icon with a glow when Moonfire procs."
	)
	local p = Panel(page, "Show the indicator", function()
		return ns.db.indicatorEnabled
	end, function(v)
		ns.db.indicatorEnabled = v
	end)
	p:SetPoint("TOPLEFT", 0, PAGE_TOP)
	p:SetPoint("TOPRIGHT", 0, PAGE_TOP)
	p:SetHeight(180)
	widgets.indEnabled = p.toggle
	local c = p.content

	Label(c, "Glow effect", 0, 0)
	widgets.glow = Dropdown(c, 0, -18, 220, function()
		return ns.GLOW_OPTIONS
	end, function(item)
		return ns.db.glow == item.key
	end, function(item)
		ns.db.glow = item.key
	end)

	widgets.indSize = Slider(c, "Indicator size", 0, -60, 24, 200, 1, function()
		return ns.db.indicatorSize
	end, function(v)
		ns.db.indicatorSize = v
	end)
end

-- Ability trackers page ------------------------------------------------------

local selected = 1
local listButtons = {}
local addButton, editorPanel, emptyHint
local EMPTY = {
	enabled = true,
	text = "",
	fontPath = ns.DEFAULT_FONT,
	fontSize = 28,
	outline = true,
	color = { r = 1, g = 1, b = 1 },
}

local function T()
	return ns.TrackerList()[selected] or EMPTY
end

local function SpellLabel(t)
	if t.spellID then
		local name = C_Spell.GetSpellName(t.spellID)
		return name or tostring(t.spellID)
	end
	return "no ability"
end

local function UpdateListButtons()
	local trackers = ns.TrackerList()
	for i = 1, ns.MAX_TRACKERS do
		local b = listButtons[i]
		local t = trackers[i]
		if t then
			b:SetText(("%d. %s"):format(i, SpellLabel(t)))
			b:Show()
			b.selectedTex:SetShown(i == selected)
		else
			b:Hide()
		end
	end
	addButton:SetEnabled(#trackers < ns.MAX_TRACKERS)
end

local function BuildTrackerPage()
	local page = Page(
		"trackers",
		"Ability trackers",
		"Show a text while an ability has no charge or is on cooldown, e.g. \"NO CHARGE\" or \"NO KICK\". The list is for this character only."
	)

	-- Left: tracker list
	local list = Panel(page, "Trackers", function()
		return ns.db.trackersEnabled
	end, function(v)
		ns.db.trackersEnabled = v
	end)
	list:SetPoint("TOPLEFT", 0, PAGE_TOP)
	list:SetPoint("BOTTOMLEFT", 0, 0)
	list:SetWidth(190)
	widgets.trackersEnabled = list.toggle

	addButton = ActionButton(list.content, "Add tracker", 166, function()
		local i = ns.NewTracker()
		if i then
			selected = i
			ns.Apply()
			ns.RefreshConfig()
		end
	end)
	addButton:SetPoint("TOPLEFT", 0, 0)

	for i = 1, ns.MAX_TRACKERS do
		local b = CreateFrame("Button", nil, list.content, "UIPanelButtonTemplate")
		b:SetSize(166, 24)
		b:SetPoint("TOPLEFT", 0, -34 - (i - 1) * 26)
		local fs = b:GetFontString()
		fs:SetWordWrap(false)
		fs:SetJustifyH("LEFT")
		fs:ClearAllPoints()
		fs:SetPoint("LEFT", 10, 0)
		fs:SetPoint("RIGHT", -10, 0)
		b.selectedTex = b:CreateTexture(nil, "OVERLAY")
		b.selectedTex:SetAllPoints()
		b.selectedTex:SetColorTexture(1, 0.82, 0, 0.25)
		b:SetScript("OnClick", function()
			selected = i
			ns.RefreshConfig()
		end)
		listButtons[i] = b
	end

	-- Right: editor for the selected tracker
	local ed = Panel(page, "Tracker settings", function()
		return T().enabled
	end, function(v)
		if T() ~= EMPTY then
			T().enabled = v
		end
	end)
	ed:SetPoint("TOPLEFT", list, "TOPRIGHT", 12, 0)
	ed:SetPoint("BOTTOMRIGHT", 0, 0)
	editorPanel = ed
	trackerWidgets.enabled = ed.toggle
	local c = ed.content

	emptyHint = Label(page, "Add a tracker to get started.", 0, 0, "GameFontHighlight")
	emptyHint:ClearAllPoints()
	emptyHint:SetPoint("CENTER", ed, "CENTER")

	Label(c, "Ability (name, part of it, or ID)", 0, 0)
	local status = c:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	status:SetPoint("TOPLEFT", 0, -50)
	status:SetPoint("TOPRIGHT", 0, -50)
	status:SetJustifyH("LEFT")
	local function ShowStatus()
		local t = T()
		if t.spellID then
			local name, icon = C_Spell.GetSpellName(t.spellID), C_Spell.GetSpellTexture(t.spellID)
			status:SetText(("|cff33ff99Tracking:|r |T%s:16|t %s (%d)"):format(tostring(icon or 134400), name or "?", t.spellID))
		else
			status:SetText("|cffff5555No ability selected|r - type a spell you know and press Enter")
		end
	end
	local function CurrentName()
		local t = T()
		return t.spellID and C_Spell.GetSpellName(t.spellID) or ""
	end
	local ability
	ability = SpellBox(c, 8, -18, 250, 256, function(input, id)
		local t = T()
		if t == EMPTY then
			return
		end
		-- The same ability by name leaves it as it was: looking the name up again could find another version of the spell
		-- than the ID entered.
		local name = id and C_Spell.GetSpellName(id) or strtrim(input)
		if t.spellID and name == CurrentName() and not tonumber(input) then
			ability:Refresh()
			return
		end
		id = id or ns.ResolveSpell(input)
		if not id and strtrim(input) ~= "" then
			status:SetText(ns.FindSpells(input)[1] and "|cffffaa00Not changed|r - press Enter in the box to pick it" or SPELL_NOT_FOUND)
			return
		end
		t.spellID = id
		ability:Refresh()
		ns.Apply()
		UpdateListButtons()
	end, ShowStatus, CurrentName)
	ability.Refresh = function(self)
		self.suggestions:Hide()
		self:SetText(CurrentName())
		self:SetCursorPosition(0)
		ShowStatus()
	end
	trackerWidgets.ability = ability

	Label(c, "Text", 0, -92)
	trackerWidgets.text = TextBox(c, 8, -110, 250, 80, nil, function(value)
		if T() ~= EMPTY then
			T().text = value
			ns.Apply()
		end
	end)
	trackerWidgets.text.Refresh = function(self)
		self:SetText(T().text)
		self:SetCursorPosition(0)
	end

	Label(c, "Font", 0, -148)
	trackerWidgets.font = Dropdown(c, 0, -166, 160, GetFonts, function(item)
		return T().fontPath == item.path
	end, function(item)
		T().fontPath = item.path
	end)

	Label(c, "Color", 190, -148)
	trackerWidgets.color = ColorSwatch(c, 190, -168, function()
		return T().color
	end)

	trackerWidgets.size = Slider(c, "Font size", 0, -208, 12, 96, 1, function()
		return T().fontSize
	end, function(v)
		T().fontSize = v
	end)

	trackerWidgets.outline = Checkbox(c, "Outline", 0, -256, function()
		return T().outline
	end, function(v)
		T().outline = v
	end)

	local remove = ActionButton(c, "Remove this tracker", 160, function()
		if ns.TrackerList()[selected] then
			table.remove(ns.TrackerList(), selected)
			selected = math.max(1, math.min(selected, #ns.TrackerList()))
			ns.Apply()
			ns.RefreshConfig()
		end
	end)
	remove:SetPoint("BOTTOMLEFT", 0, 0)
end

-- Ability glow page ----------------------------------------------------------

local GLOW_ROW_HEIGHT = 30
local glowRows = {}
local glowScrollChild, glowEmptyHint

local GLOW_STATUS = {
	ready = "|cff33ff99ready - glowing|r",
	cooldown = "|cff999999on cooldown|r",
	unknown = "|cffffaa00not known|r",
	cost = "|cff7f9fffready - not enough to cast|r",
}

local function GlowRowStatus(row, entry)
	if not entry.enabled then
		row.status:SetText("|cff999999off|r")
		return
	end
	local state = ns.SpellState(entry.spellID)
	if state == "ready" and ns.GlowShortOfCost(entry.spellID) then
		state = "cost"
	end
	row.status:SetText(GLOW_STATUS[state])
end

local function GetGlowRow(i)
	local row = glowRows[i]
	if row then
		return row
	end
	row = CreateFrame("Frame", nil, glowScrollChild)
	row:SetHeight(GLOW_ROW_HEIGHT)
	row:SetPoint("TOPLEFT", 0, -(i - 1) * GLOW_ROW_HEIGHT)
	row:SetPoint("TOPRIGHT", 0, -(i - 1) * GLOW_ROW_HEIGHT)
	row.icon = row:CreateTexture(nil, "ARTWORK")
	row.icon:SetSize(24, 24)
	row.icon:SetPoint("LEFT", 4, 0)
	row.enabled = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
	row.enabled:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
	row.enabled:SetScript("OnClick", function(self)
		local entry = ns.GlowList()[row.index]
		if entry then
			entry.enabled = self:GetChecked() and true or false
			GlowRowStatus(row, entry)
			ns.Apply()
		end
	end)
	row.remove = ActionButton(row, "Remove", 70, function()
		local list = ns.GlowList()
		if list[row.index] then
			table.remove(list, row.index)
			ns.Apply()
			ns.RefreshConfig()
		end
	end)
	row.remove:SetPoint("RIGHT", -4, 0)
	row.status = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	row.status:SetPoint("RIGHT", row.remove, "LEFT", -10, 0)
	row.status:SetJustifyH("RIGHT")
	row.name = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	row.name:SetPoint("LEFT", row.enabled, "RIGHT", 2, 0)
	row.name:SetPoint("RIGHT", row.status, "LEFT", -8, 0)
	row.name:SetJustifyH("LEFT")
	row.name:SetWordWrap(false)
	glowRows[i] = row
	return row
end

local function RefreshGlowList()
	if not glowScrollChild then
		return
	end
	local list = ns.GlowList()
	for i, entry in ipairs(list) do
		local row = GetGlowRow(i)
		row.index = i
		row.icon:SetTexture(C_Spell.GetSpellTexture(entry.spellID) or 134400)
		row.name:SetText(C_Spell.GetSpellName(entry.spellID) or tostring(entry.spellID))
		row.enabled:SetChecked(entry.enabled)
		GlowRowStatus(row, entry)
		row:Show()
	end
	for i = #list + 1, #glowRows do
		glowRows[i]:Hide()
	end
	glowScrollChild:SetHeight(math.max(1, #list * GLOW_ROW_HEIGHT))
	glowEmptyHint:SetShown(#list == 0)
end

local function BuildGlowPage()
	local className = UnitClass("player")
	local page = Page(
		"glow",
		"Ability glow",
		("Add as many %s abilities as you like: their action-bar buttons glow while the ability can be used and stop when it "
			.. "is on cooldown or out of charges."):format(className)
	)
	local p = Panel(page, "Glow abilities", function()
		return ns.db.glowEnabled
	end, function(v)
		ns.db.glowEnabled = v
	end)
	p:SetPoint("TOPLEFT", 0, PAGE_TOP)
	p:SetPoint("BOTTOMRIGHT", 0, 0)
	widgets.glowEnabled = p.toggle
	local c = p.content

	Label(c, "Add an ability (its name or part of it, or spell ID)", 0, 0)
	local status = c:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	status:SetPoint("TOPLEFT", 270, -22)
	status:SetPoint("TOPRIGHT", 0, -22)
	status:SetJustifyH("LEFT")
	local add
	add = SpellBox(c, 8, -18, 250, 320, function(input, id)
		if strtrim(input) == "" then
			return
		end
		id = id or ns.ResolveSpell(input)
		if not id then
			status:SetText(ns.FindSpells(input)[1] and "|cffffaa00Not added|r - press Enter in the box to add it" or SPELL_NOT_FOUND)
			return
		end
		add:SetText("")
		if ns.AddGlowSpell(id) then
			status:SetText(("|cff33ff99Added|r |T%s:16|t %s"):format(tostring(C_Spell.GetSpellTexture(id) or 134400),
				C_Spell.GetSpellName(id) or id))
		else
			status:SetText("|cffffaa00Already in the list|r")
		end
		ns.Apply()
		ns.RefreshConfig()
	end, function()
		status:SetText("")
	end)

	widgets.glowNeedsPower = Checkbox(c, "Only while you can pay its cost (Fury, rage, runic power...)", 0, -56, function()
		return ns.db.glowNeedsPower
	end, function(v)
		ns.db.glowNeedsPower = v
	end)

	local listTop = -92
	if ns.IsDeathKnight() then
		widgets.dkHeartStrikeDecay = Checkbox(c, "Heart Strike: glow while Death and Decay is on you (hits up to 5 targets)", 0, -86,
			function()
				return ns.db.dkHeartStrikeDecay
			end, function(v)
				ns.db.dkHeartStrikeDecay = v
			end)
		listTop = -122
	elseif ns.IsDemonHunter() then
		widgets.dhFieryBrandHold = Checkbox(c, "Fiery Brand: no glow while its buff (your defensive) is on you", 0, -86,
			function()
				return ns.db.dhFieryBrandHold
			end, function(v)
				ns.db.dhFieryBrandHold = v
			end)
		widgets.dhFieryBrandHoldSeconds = Slider(c, "If the buff can't be followed: seconds without glow (it lasts 12)",
			28, -114, 12, 30, 1, function()
				return ns.db.dhFieryBrandHoldSeconds
			end, function(v)
				ns.db.dhFieryBrandHoldSeconds = v
			end)
		widgets.dhMetaHold = Checkbox(c, "Metamorphosis: no glow while it is up (10 s after each cast in combat)", 0, -164,
			function()
				return ns.db.dhMetaHold
			end, function(v)
				ns.db.dhMetaHold = v
			end)
		listTop = -200
	end

	local scroll = CreateFrame("ScrollFrame", nil, c, "UIPanelScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT", 0, listTop)
	scroll:SetPoint("BOTTOMRIGHT", -26, 0)
	glowScrollChild = CreateFrame("Frame", nil, scroll)
	glowScrollChild:SetSize(1, 1)
	scroll:SetScrollChild(glowScrollChild)
	scroll:SetScript("OnSizeChanged", function(_, width)
		glowScrollChild:SetWidth(width)
	end)

	glowEmptyHint = Label(c, "No abilities yet - type a spell above and press Enter.", 0, listTop - 14, "GameFontHighlight")

	-- The state of each ability changes as cooldowns end, so keep the status column current while the page is showing.
	local elapsed = 0
	page:SetScript("OnUpdate", function(_, dt)
		elapsed = elapsed + dt
		if elapsed < 0.5 then
			return
		end
		elapsed = 0
		local list = ns.GlowList()
		for i, entry in ipairs(list) do
			if glowRows[i] then
				GlowRowStatus(glowRows[i], entry)
			end
		end
	end)

	widgets.glowList = { Refresh = RefreshGlowList }
end

-- Rage panel page ------------------------------------------------------------

local function BuildRagePage()
	local page = Page("rage", "Rage panel", "A bar showing your current rage while you are in Bear Form (optionally in Cat Form too).")
	local p = Panel(page, "Show the rage panel", function()
		return ns.db.rageEnabled
	end, function(v)
		ns.db.rageEnabled = v
	end)
	p:SetPoint("TOPLEFT", 0, PAGE_TOP)
	p:SetPoint("TOPRIGHT", 0, PAGE_TOP)
	p:SetHeight(320)
	widgets.rageEnabled = p.toggle
	local c = p.content

	widgets.rageWidth = Slider(c, "Width", 0, 0, 50, 600, 1, function()
		return ns.db.rageWidth
	end, function(v)
		ns.db.rageWidth = v
	end)

	widgets.rageHeight = Slider(c, "Height", 0, -56, 8, 100, 1, function()
		return ns.db.rageHeight
	end, function(v)
		ns.db.rageHeight = v
	end)

	Label(c, "Color", 0, -112)
	widgets.rageColor = ColorSwatch(c, 0, -132, function()
		return ns.db.rageColor
	end)

	widgets.rageShowText = Checkbox(c, "Show rage number", 0, -170, function()
		return ns.db.rageShowText
	end, function(v)
		ns.db.rageShowText = v
	end)

	widgets.rageCombatOnly = Checkbox(c, "Only show in combat", 0, -200, function()
		return ns.db.rageCombatOnly
	end, function(v)
		ns.db.rageCombatOnly = v
	end)

	widgets.rageGlow = Checkbox(c, "Glow when rage is full", 0, -230, function()
		return ns.db.rageGlow
	end, function(v)
		ns.db.rageGlow = v
	end)

	widgets.rageInCat = Checkbox(c, "Show rage bar also in Cat Form", 0, -260, function()
		return ns.db.rageInCat
	end, function(v)
		ns.db.rageInCat = v
	end)
end

-- Combo points page (Feral druid) ----------------------------------------------

local function BuildComboPointsPage()
	local page = Page(
		"combo",
		"Combo point bar",
		"Your combo points as a bar with one segment per point, or as a number, shown while a Feral druid is in Cat Form."
	)
	local p = Panel(page, "Show the combo points", function()
		return ns.db.cpEnabled
	end, function(v)
		ns.db.cpEnabled = v
	end)
	p:SetPoint("TOPLEFT", 0, PAGE_TOP)
	p:SetPoint("TOPRIGHT", 0, PAGE_TOP)
	p:SetHeight(436)
	widgets.cpEnabled = p.toggle
	local c = p.content

	-- The settings area is narrow, so the checkboxes and the two colors sit in two columns.
	local COL2 = 215

	widgets.cpAsNumber = Checkbox(c, "Show as a number", 0, 0, function()
		return ns.db.cpAsNumber
	end, function(v)
		ns.db.cpAsNumber = v
	end)

	widgets.cpCombatOnly = Checkbox(c, "Only show in combat", COL2, 0, function()
		return ns.db.cpCombatOnly
	end, function(v)
		ns.db.cpCombatOnly = v
	end)

	widgets.cpFullHighlight = Checkbox(c, "Recolor at the maximum", 0, -30, function()
		return ns.db.cpFullHighlight
	end, function(v)
		ns.db.cpFullHighlight = v
	end)

	widgets.cpGlow = Checkbox(c, "Glow at the chosen points", COL2, -30, function()
		return ns.db.cpGlow
	end, function(v)
		ns.db.cpGlow = v
	end)

	widgets.cpWidth = Slider(c, "Bar width", 0, -70, 50, 600, 1, function()
		return ns.db.cpWidth
	end, function(v)
		ns.db.cpWidth = v
	end)

	widgets.cpHeight = Slider(c, "Bar height", 0, -120, 6, 100, 1, function()
		return ns.db.cpHeight
	end, function(v)
		ns.db.cpHeight = v
	end)

	widgets.cpGap = Slider(c, "Space between points", 0, -170, 0, 20, 1, function()
		return ns.db.cpGap
	end, function(v)
		ns.db.cpGap = v
	end)

	widgets.cpFontSize = Slider(c, "Number size", 0, -220, 12, 96, 1, function()
		return ns.db.cpFontSize
	end, function(v)
		ns.db.cpFontSize = v
	end)

	widgets.cpGlowAt = Slider(c, "Glow at (combo points)", 0, -270, 1, 7, 1, function()
		return ns.db.cpGlowAt
	end, function(v)
		ns.db.cpGlowAt = v
	end)

	Label(c, "Color", 0, -322)
	widgets.cpColor = ColorSwatch(c, 0, -342, function()
		return ns.db.cpColor
	end)

	Label(c, "Color at the maximum", COL2, -322)
	widgets.cpFullColor = ColorSwatch(c, COL2, -342, function()
		return ns.db.cpFullColor
	end)
end

-- Energy page (Feral druid) ----------------------------------------------------

local function BuildEnergyPage()
	local page = Page(
		"energy",
		"Energy bar",
		"A bar showing your energy while a Feral druid is in Cat Form. Energy past a split line you choose is drawn in its own color, and that side of the bar glows once energy reaches the line."
	)
	local p = Panel(page, "Show the energy bar", function()
		return ns.db.energyEnabled
	end, function(v)
		ns.db.energyEnabled = v
	end)
	p:SetPoint("TOPLEFT", 0, PAGE_TOP)
	p:SetPoint("TOPRIGHT", 0, PAGE_TOP)
	p:SetHeight(410)
	widgets.energyEnabled = p.toggle
	local c = p.content

	widgets.energyWidth = Slider(c, "Width", 0, 0, 50, 600, 1, function()
		return ns.db.energyWidth
	end, function(v)
		ns.db.energyWidth = v
	end)

	widgets.energyHeight = Slider(c, "Height", 0, -56, 8, 100, 1, function()
		return ns.db.energyHeight
	end, function(v)
		ns.db.energyHeight = v
	end)

	widgets.energySplit = Slider(c, "Split line at (energy, 0 = no line)", 0, -112, 0, 150, 1, function()
		return ns.db.energySplit
	end, function(v)
		ns.db.energySplit = v
	end)

	Label(c, "Color", 0, -168)
	widgets.energyColor = ColorSwatch(c, 0, -188, function()
		return ns.db.energyColor
	end)

	Label(c, "Color past the split line", 150, -168)
	widgets.energyAboveColor = ColorSwatch(c, 150, -188, function()
		return ns.db.energyAboveColor
	end)

	widgets.energyAboveWhole = Checkbox(c, "Recolor the whole bar once energy reaches the line", 0, -226, function()
		return ns.db.energyAboveWhole
	end, function(v)
		ns.db.energyAboveWhole = v
	end)

	widgets.energyGlow = Checkbox(c, "Glow the side past the line once energy reaches it", 0, -256, function()
		return ns.db.energyGlow
	end, function(v)
		ns.db.energyGlow = v
	end)

	widgets.energyShowText = Checkbox(c, "Show energy number", 0, -286, function()
		return ns.db.energyShowText
	end, function(v)
		ns.db.energyShowText = v
	end)

	widgets.energyCombatOnly = Checkbox(c, "Only show in combat", 0, -316, function()
		return ns.db.energyCombatOnly
	end, function(v)
		ns.db.energyCombatOnly = v
	end)
end

-- Runic power page (Death Knight) ----------------------------------------------

local function BuildRunicPowerPage()
	local page = Page(
		"runic",
		"Runic power bar",
		"A bar showing your runic power, with a split line at a percentage of the bar you choose. The bar glows once runic power reaches that line."
	)
	local p = Panel(page, "Show the runic power bar", function()
		return ns.db.rpEnabled
	end, function(v)
		ns.db.rpEnabled = v
	end)
	p:SetPoint("TOPLEFT", 0, PAGE_TOP)
	p:SetPoint("TOPRIGHT", 0, PAGE_TOP)
	p:SetHeight(380)
	widgets.rpEnabled = p.toggle
	local c = p.content

	widgets.rpWidth = Slider(c, "Width", 0, 0, 50, 600, 1, function()
		return ns.db.rpWidth
	end, function(v)
		ns.db.rpWidth = v
	end)

	widgets.rpHeight = Slider(c, "Height", 0, -56, 8, 100, 1, function()
		return ns.db.rpHeight
	end, function(v)
		ns.db.rpHeight = v
	end)

	widgets.rpPercent = Slider(c, "Split line and glow at (% of the bar)", 0, -112, 1, 100, 1, function()
		return ns.db.rpPercent
	end, function(v)
		ns.db.rpPercent = v
	end)

	Label(c, "Color", 0, -168)
	widgets.rpColor = ColorSwatch(c, 0, -188, function()
		return ns.db.rpColor
	end)

	widgets.rpShowText = Checkbox(c, "Show runic power number", 0, -226, function()
		return ns.db.rpShowText
	end, function(v)
		ns.db.rpShowText = v
	end)

	widgets.rpCombatOnly = Checkbox(c, "Only show in combat", 0, -256, function()
		return ns.db.rpCombatOnly
	end, function(v)
		ns.db.rpCombatOnly = v
	end)

	widgets.rpGlow = Checkbox(c, "Glow when at or above the split line", 0, -286, function()
		return ns.db.rpGlow
	end, function(v)
		ns.db.rpGlow = v
	end)
end

-- Vengeance Demon Hunter pages ------------------------------------------------

-- Small builders for the three Vengeance pages, which all bind straight to one saved setting each.
local function BoundCheckbox(c, key, label, x, y)
	widgets[key] = Checkbox(c, label, x, y, function()
		return ns.db[key]
	end, function(v)
		ns.db[key] = v
	end)
end

local function BoundSlider(c, key, label, x, y, minV, maxV)
	widgets[key] = Slider(c, label, x, y, minV, maxV, 1, function()
		return ns.db[key]
	end, function(v)
		ns.db[key] = v
	end)
end

local function BoundColor(c, key, label, x, y)
	Label(c, label, x, y)
	widgets[key] = ColorSwatch(c, x, y - 20, function()
		return ns.db[key]
	end)
end

local function FeaturePanel(page, key, title, height)
	local p = Panel(page, title, function()
		return ns.db[key]
	end, function(v)
		ns.db[key] = v
	end)
	p:SetPoint("TOPLEFT", 0, PAGE_TOP)
	p:SetPoint("TOPRIGHT", 0, PAGE_TOP)
	p:SetHeight(height)
	widgets[key] = p.toggle
	return p.content
end

local function BuildFuryPage()
	local page = Page("fury", "Fury bar",
		"Your Fury as a bar (Vengeance Demon Hunter). Optionally a split line at a Fury value you choose, with a glow once Fury reaches it.")
	local c = FeaturePanel(page, "furyEnabled", "Show the Fury bar", 400)
	local COL2 = 215
	BoundCheckbox(c, "furyShowText", "Show the Fury number", 0, 0)
	BoundCheckbox(c, "furyCombatOnly", "Only show in combat", COL2, 0)
	BoundCheckbox(c, "furyGlow", "Glow at the split line", 0, -30)
	BoundSlider(c, "furyWidth", "Width", 0, -70, 50, 600)
	BoundSlider(c, "furyHeight", "Height", 0, -120, 8, 100)
	BoundSlider(c, "furySplit", "Split line at (Fury, 0 = none)", 0, -170, 0, 120)
	BoundColor(c, "furyColor", "Color", 0, -222)
end

ns.SOUL_STYLES = {
	{ key = "bar", name = "Bar, one pip per fragment" },
	{ key = "icon", name = "Icon with stack count" },
}

local function BuildSoulFragmentsPage()
	local page = Page("souls", "Soul Fragments",
		"Your Soul Fragments (Vengeance Demon Hunter) as a bar with one pip per fragment, or as the Soul Fragments icon with the count in its corner like a buff. Read from Soul Cleave's count, so it works in combat.")
	local c = FeaturePanel(page, "sfEnabled", "Show the Soul Fragments", 490)
	local COL2 = 215
	local barOpts, iconOpts

	Label(c, "Style", 0, 0)
	widgets.sfStyle = Dropdown(c, 0, -18, 220, function()
		return ns.SOUL_STYLES
	end, function(item)
		return ns.db.sfStyle == item.key
	end, function(item)
		ns.db.sfStyle = item.key
		ns.RefreshConfig() -- swaps the style's own options
	end)
	BoundCheckbox(c, "sfHideEmpty", "Hide when you have none", 0, -52)
	BoundCheckbox(c, "sfCombatOnly", "Only show in combat", COL2, -52)
	BoundCheckbox(c, "sfGlow", "Glow at the chosen count", 0, -80)
	BoundSlider(c, "sfGlowAt", "Glow at (fragments)", 0, -114, 1, 6)

	-- Options of one style only; the other style's are hidden (the settings area is too narrow for both side by side).
	barOpts = CreateFrame("Frame", nil, c)
	barOpts:SetPoint("TOPLEFT", 0, -170)
	barOpts:SetPoint("BOTTOMRIGHT")
	iconOpts = CreateFrame("Frame", nil, c)
	iconOpts:SetPoint("TOPLEFT", 0, -170)
	iconOpts:SetPoint("BOTTOMRIGHT")
	widgets.sfStyleOptions = {
		Refresh = function()
			local icon = ns.db.sfStyle == "icon"
			barOpts:SetShown(not icon)
			iconOpts:SetShown(icon)
		end,
	}

	BoundCheckbox(barOpts, "sfShowNumber", "Number next to the bar", 0, 0)
	BoundCheckbox(barOpts, "sfFullHighlight", "Recolor when all are full", COL2, 0)
	BoundSlider(barOpts, "sfPips", "Pips (most fragments you can hold)", 0, -40, 3, 6)
	BoundSlider(barOpts, "sfWidth", "Bar width", 0, -84, 50, 600)
	BoundSlider(barOpts, "sfHeight", "Bar height", 0, -128, 6, 60)
	BoundSlider(barOpts, "sfGap", "Space between pips", 0, -172, 0, 20)
	BoundSlider(barOpts, "sfFontSize", "Number size", 0, -216, 10, 72)
	BoundColor(barOpts, "sfColor", "Color", 300, -40)
	BoundColor(barOpts, "sfFullColor", "Color when full", 300, -100)

	BoundCheckbox(iconOpts, "sfIconShowEmpty", "Dim icon when you have none", 0, 0)
	BoundSlider(iconOpts, "sfIconSize", "Icon size", 0, -40, 20, 128)
	BoundSlider(iconOpts, "sfIconFontSize", "Stack number size", 0, -90, 10, 72)
end

-- Dropdown of the Soul Fragment glow styles bound to one setting.
local function GlowStyleDropdown(c, key, x, y)
	widgets[key] = Dropdown(c, x, y, 180, function()
		return ns.SOUL_GLOW_STYLES
	end, function(item)
		return ns.db[key] == item.key
	end, function(item)
		ns.db[key] = item.key
	end)
end

local function BuildSoulGlowPage()
	local page = Page("soulglow", "Fragment glows",
		"Glows on your action bars (Vengeance): Spirit Bomb and Soul Cleave from the number of Soul Fragments you choose, and a glow of its own while Voidfall is at its ready stacks. The game itself decides, so it works in combat.")
	local c = FeaturePanel(page, "glowSoulsEnabled", "Glow abilities from Soul Fragments", 492)
	local COL2 = 215

	local function Section(y, title, enabledKey, voidKey, atKey, styleKey, colorKey)
		Label(c, title, 0, y, "GameFontNormalLarge")
		BoundCheckbox(c, enabledKey, "Glow it", 0, y - 20)
		BoundCheckbox(c, voidKey, "Voidfall glow on it too", COL2, y - 20)
		BoundSlider(c, atKey, "From (fragments)", 0, y - 54, 1, 6)
		GlowStyleDropdown(c, styleKey, 0, y - 104)
		widgets[colorKey] = ColorSwatch(c, 200, y - 104, function()
			return ns.db[colorKey]
		end)
	end
	Section(0, "Spirit Bomb", "glowBombEnabled", "glowBombVoid", "glowBombAt", "glowBombStyle", "glowBombColor")
	Section(-150, "Soul Cleave", "glowCleaveEnabled", "glowCleaveVoid", "glowCleaveAt", "glowCleaveStyle", "glowCleaveColor")

	Label(c, "Voidfall", 0, -300, "GameFontNormalLarge")
	BoundCheckbox(c, "glowVoidEnabled", "Own glow at Voidfall stacks", 0, -320)
	BoundCheckbox(c, "glowVoidNeedsSouls", "Only with the fragments too", COL2, -320)
	BoundSlider(c, "glowVoidAt", "From (Voidfall stacks)", 0, -354, 1, 6)
	GlowStyleDropdown(c, "glowVoidStyle", 0, -404)
	widgets.glowVoidColor = ColorSwatch(c, 200, -404, function()
		return ns.db.glowVoidColor
	end)
end

local function BuildMetaGlowPage()
	local page = Page("metaglow", "Metamorphosis glow",
		"Metamorphosis glows on your action bars while you have no Voidfall or at most the stacks you choose (1 by default), so you press it before the stacks are spent. The game itself decides, so it works in combat.")
	local c = FeaturePanel(page, "glowMetaEnabled", "Glow Metamorphosis at low Voidfall", 260)
	BoundSlider(c, "glowMetaMax", "Up to (Voidfall stacks)", 0, 0, 1, 5)
	GlowStyleDropdown(c, "glowMetaStyle", 0, -54)
	widgets.glowMetaColor = ColorSwatch(c, 200, -54, function()
		return ns.db.glowMetaColor
	end)
	BoundCheckbox(c, "glowMetaDuringFree", "Also glow while a free Metamorphosis is running", 0, -98)
	local note = Label(c, "A free one (Untethered Rage) gives you 3 Voidfall. On: your normal one glows as soon as those are spent, so you press it right after Spirit Bomb and lose the last seconds of the free one. Off: it glows only once the free one is over.",
		28, -128, "GameFontHighlightSmall")
	note:SetPoint("TOPRIGHT", 0, -128)
	note:SetJustifyH("LEFT")
end

local function BuildGlowLookPage()
	local page = Page("glowlook", "Glow look",
		"How big and bright the Spirit Bomb, Soul Cleave, Voidfall, Metamorphosis, Untethered Rage and Felfire Fist glows on your bars are (the Untethered Rage icon's own glow has its size and brightness on its page). Open this window to see every glow lit on your bars while you change them.")
	local p = Panel(page, "Look of all Vengeance glows")
	p:SetPoint("TOPLEFT", 0, PAGE_TOP)
	p:SetPoint("TOPRIGHT", 0, PAGE_TOP)
	p:SetHeight(230)
	local c = p.content
	BoundSlider(c, "glowSoulScale", "Glow size (percent)", 0, 0, 100, 250)
	BoundSlider(c, "glowSoulBright", "Brightness (1-3)", 0, -52, 1, 3)
	BoundSlider(c, "glowSoulThick", "Thick border width (pixels)", 0, -104, 1, 16)
end

local function BuildVoidfallPage()
	local page = Page("voidfall", "Voidfall",
		"The Voidfall buff (Annihilator) with its stacks, drawn by the game so it works in combat. The number turns gold from the stacks you choose (3 = meteors ready).")
	local c = FeaturePanel(page, "vfEnabled", "Show Voidfall stacks", 330)
	local COL2 = 215
	BoundCheckbox(c, "vfShowEmpty", "Dim icon at 0 stacks", 0, 0)
	BoundCheckbox(c, "vfCombatOnly", "Only show in combat", COL2, 0)
	BoundCheckbox(c, "vfReadyColor", "Gold number when ready", 0, -30)
	BoundSlider(c, "vfSize", "Icon size", 0, -70, 20, 128)
	BoundSlider(c, "vfFontSize", "Stack number size", 0, -120, 10, 72)
	BoundSlider(c, "vfReadyAt", "Ready at (stacks)", 0, -170, 1, 6)
end

local function BuildUntetheredPage()
	local page = Page("untethered", "Untethered Rage",
		"A free Metamorphosis for 12 seconds: an icon with the time left (red in the last 4 seconds) and a glow on your action bars. A press uses the free one first and keeps your normal one. Works in combat.")
	local c = FeaturePanel(page, "urEnabled", "Show the Untethered Rage icon", 340)
	local COL2 = 215
	-- Two sliders to a row, narrowed so both fit with their values.
	local function PairedSlider(key, label, x, y, minV, maxV)
		BoundSlider(c, key, label, x, y, minV, maxV)
		widgets[key]:SetWidth(150)
	end
	BoundCheckbox(c, "urShowTimer", "Show the time left", 0, 0)
	BoundCheckbox(c, "urCombatOnly", "Only show in combat", COL2, 0)
	BoundCheckbox(c, "urSwipe", "Cooldown swipe", 0, -30)
	BoundCheckbox(c, "urShowEmpty", "Dim icon while you have none", COL2, -30)
	PairedSlider("urSize", "Icon size", 0, -70, 20, 128)
	PairedSlider("urTimerFontSize", "Time text size", COL2, -70, 8, 48)

	BoundCheckbox(c, "urGlow", "Glow around the icon while you have it", 0, -124)
	GlowStyleDropdown(c, "urGlowStyle", 0, -158)
	widgets.urGlowColor = ColorSwatch(c, 200, -158, function()
		return ns.db.urGlowColor
	end)
	PairedSlider("urGlowScale", "Glow size (percent)", 0, -198, 100, 250)
	PairedSlider("urGlowBright", "Glow brightness (1-3)", COL2, -198, 1, 3)
	BoundCheckbox(c, "urOnlyOnCooldown", "Only while Metamorphosis is on cooldown (icon and bar glow)", 0, -250)

	local g = Panel(page, "Glow Metamorphosis while it is free", function()
		return ns.db.glowUrEnabled
	end, function(v)
		ns.db.glowUrEnabled = v
	end)
	g:SetPoint("TOPLEFT", c:GetParent(), "BOTTOMLEFT", 0, -12)
	g:SetPoint("TOPRIGHT", c:GetParent(), "BOTTOMRIGHT", 0, -12)
	g:SetHeight(140)
	widgets.glowUrEnabled = g.toggle
	GlowStyleDropdown(g.content, "glowUrStyle", 0, 0)
	widgets.glowUrColor = ColorSwatch(g.content, 200, 0, function()
		return ns.db.glowUrColor
	end)
	BoundCheckbox(g.content, "urBarCountdown", "Red countdown on the buttons in the last 4 seconds", 0, -44)
end

local function BuildFieryBrandPage()
	local page = Page("fierybrand", "Fiery Brand",
		"A big icon with your charges (green spare, yellow last, red none) and the next charge's time. It glows gold while you can press it; the brand glow and the buff's time left show while the buff is on you. Works in combat.")
	local c = FeaturePanel(page, "fbEnabled", "Show the Fiery Brand icon", 380)
	local COL2 = 215
	-- Two sliders to a row, narrowed so both fit with their values.
	local function PairedSlider(parent, key, label, x, y, minV, maxV)
		BoundSlider(parent, key, label, x, y, minV, maxV)
		widgets[key]:SetWidth(150)
	end
	BoundCheckbox(c, "fbShowTimer", "Show the buff's time left", 0, 0)
	BoundCheckbox(c, "fbCombatOnly", "Only show in combat", COL2, 0)
	BoundCheckbox(c, "fbShowRecharge", "Next charge's time (top left)", 0, -28)
	BoundCheckbox(c, "fbSwipe", "Recharge swipe", COL2, -28)
	BoundCheckbox(c, "fbEmptyBorder", "Thin red border at 0 charges", 0, -56)
	Label(c, "At 0 charges:", COL2 + 4, -62, "GameFontHighlight")
	widgets.fbEmptyLook = Dropdown(c, COL2 + 92, -58, 110, function()
		return ns.FIERY_BRAND_EMPTY_LOOKS or {}
	end, function(item)
		return ns.db.fbEmptyLook == item.key
	end, function(item)
		ns.db.fbEmptyLook = item.key
	end)
	BoundCheckbox(c, "fbBuffSwipe", "Swipe for the buff's time", 0, -84)
	PairedSlider(c, "fbSize", "Icon size", 0, -120, 24, 128)
	PairedSlider(c, "fbTimerFontSize", "Buff time text size", COL2, -120, 8, 64)
	PairedSlider(c, "fbCountFontSize", "Charges text size", 0, -164, 8, 64)
	PairedSlider(c, "fbRechargeFontSize", "Next charge text size", COL2, -164, 8, 48)

	BoundCheckbox(c, "fbGlow", "Brand glow while its buff is on you (pick a look unlike the gold one)", 0, -210)
	GlowStyleDropdown(c, "fbGlowStyle", 0, -240)
	widgets.fbGlowColor = ColorSwatch(c, 200, -240, function()
		return ns.db.fbGlowColor
	end)
	PairedSlider(c, "fbGlowScale", "Glow size (percent)", 0, -278, 100, 250)
	PairedSlider(c, "fbGlowBright", "Glow brightness (1-3)", COL2, -278, 1, 3)

	-- The ready glow, as Fiery Brand's bar button glows (the Glow page).
	local g = Panel(page, "Gold glow while you can press it", function()
		return ns.db.fbReadyGlow
	end, function(v)
		ns.db.fbReadyGlow = v
	end)
	g:SetPoint("TOPLEFT", c:GetParent(), "BOTTOMLEFT", 0, -12)
	g:SetPoint("TOPRIGHT", c:GetParent(), "BOTTOMRIGHT", 0, -12)
	g:SetHeight(90)
	widgets.fbReadyGlow = g.toggle
	BoundCheckbox(g.content, "fbReadyGlowHold", "Not while its buff is on you", 0, 0)
	BoundCheckbox(g.content, "fbReadyGlowBoth", "Only with both charges", COL2, 0)
end

local function BuildConsumeMagicPage()
	local page = Page("consume", "Consume Magic",
		"A big Consume Magic icon in the middle of the screen while an enemy in your pull has a buff you can remove and Consume Magic is ready. You don't need to target it: a smaller icon beside its nameplate shows which enemy to use it on. Enemy nameplates must be on.")
	local c = FeaturePanel(page, "cmEnabled", "Show the Consume Magic icon", 250)
	local COL2 = 230
	local function KeyDropdown(key, x, y, items)
		widgets[key] = Dropdown(c, x, y, 200, function()
			return items or {}
		end, function(item)
			return ns.db[key] == item.key
		end, function(item)
			ns.db[key] = item.key
		end)
	end
	BoundSlider(c, "cmSize", "Icon size", 0, 0, 40, 200)
	widgets.cmSize:SetWidth(150)
	Label(c, "Show it in", COL2, 0)
	KeyDropdown("cmWhere", COL2, -18, ns.CONSUME_PLACES)
	BoundSlider(c, "cmMarkerSize", "Nameplate icon size", 0, -56, 16, 80)
	widgets.cmMarkerSize:SetWidth(150)
	Label(c, "Show it for", COL2, -56)
	KeyDropdown("cmFilter", COL2, -74, ns.CONSUME_FILTERS)
	BoundCheckbox(c, "cmMarker", "Mark that enemy's nameplate", 0, -112)
	KeyDropdown("cmMarkerSide", COL2, -114, ns.MARKER_SIDES)
	widgets.cmStatus = Label(c, "", 0, -154, "GameFontHighlight")
	widgets.cmStatus:SetPoint("TOPRIGHT", 0, -154)
	widgets.cmStatus:SetJustifyH("LEFT")
	widgets.cmStatus.Refresh = function(self)
		if ns.KnowsConsumeMagic and ns.KnowsConsumeMagic() then
			self:SetText("|cff33ff99Consume Magic is in your talents.|r")
		else
			self:SetText("|cffff6060Consume Magic is not in your talents, so the icon will not show.|r")
		end
	end
end

local function BuildFelfirePage()
	local page = Page("felfire", "Felfire Fist",
		"With the Felfire Fist talent, Infernal Strike places a Sigil of Flame where you land if you use it out of combat or within 5 seconds of entering combat. Infernal Strike glows on your action bars while the Felfire Fist buff is on you. The game itself shows the glow, so it works in combat.")
	local c = FeaturePanel(page, "glowFfEnabled", "Glow Infernal Strike while Felfire Fist is up", 110)
	GlowStyleDropdown(c, "glowFfStyle", 0, 0)
	widgets.glowFfColor = ColorSwatch(c, 200, 0, function()
		return ns.db.glowFfColor
	end)
end

-- Brewmaster Monk pages --------------------------------------------------------

local BREW_COL2 = 215

-- A slider narrowed so two fit in a row with their values.
local function PairedSlider(c, key, label, x, y, minV, maxV)
	BoundSlider(c, key, label, x, y, minV, maxV)
	widgets[key]:SetWidth(150)
end

-- The look of a brew icon with nothing in hand (red, grey or as it is), with its label, in the second column.
local function EmptyLookDropdown(c, key, label, y)
	Label(c, label, BREW_COL2 + 4, y - 6, "GameFontHighlight")
	widgets[key] = Dropdown(c, BREW_COL2 + 92, y - 2, 110, function()
		return ns.FIERY_BRAND_EMPTY_LOOKS or {}
	end, function(item)
		return ns.db[key] == item.key
	end, function(item)
		ns.db[key] = item.key
	end)
end

-- A glow's style, colour, size and brightness: `prefix` .. "Style", "Color", "Scale", "Bright".
local function GlowLookControls(c, prefix, y)
	GlowStyleDropdown(c, prefix .. "Style", 0, y)
	widgets[prefix .. "Color"] = ColorSwatch(c, 200, y, function()
		return ns.db[prefix .. "Color"]
	end)
	PairedSlider(c, prefix .. "Scale", "Glow size (percent)", 0, y - 38, 100, 250)
	PairedSlider(c, prefix .. "Bright", "Glow brightness (1-3)", BREW_COL2, y - 38, 1, 3)
end

local function BuildStaggerPage()
	local page = Page("stagger", "Stagger bar",
		"The damage you are staggering, as a part of your maximum health (Brewmaster Monk). The bar turns yellow and red at the limits below, and can glow while Stagger is very high. Works in combat.")
	local c = FeaturePanel(page, "stgEnabled", "Show the Stagger bar", 336)
	BoundCheckbox(c, "stgShowText", "Show the percentage", 0, 0)
	BoundCheckbox(c, "stgCombatOnly", "Only show in combat", BREW_COL2, 0)
	BoundCheckbox(c, "stgLines", "Lines at the two limits", 0, -28)
	BoundCheckbox(c, "stgGlow", "Glow while it is very high", BREW_COL2, -28)
	PairedSlider(c, "stgWidth", "Width", 0, -66, 50, 600)
	PairedSlider(c, "stgHeight", "Height", BREW_COL2, -66, 8, 100)
	PairedSlider(c, "stgModerateAt", "Moderate from (percent)", 0, -114, 5, 100)
	PairedSlider(c, "stgHeavyAt", "Heavy from (percent)", BREW_COL2, -114, 5, 150)
	PairedSlider(c, "stgMax", "Bar is full at (percent)", 0, -162, 30, 400)
	PairedSlider(c, "stgGlowAt", "Glow from (percent)", BREW_COL2, -162, 10, 400)
	BoundColor(c, "stgLightColor", "Light", 0, -214)
	BoundColor(c, "stgModerateColor", "Moderate", 90, -214)
	BoundColor(c, "stgHeavyColor", "Heavy", 200, -214)
end

local function BuildPurifyingPage()
	local page = Page("purifying", "Purifying Brew",
		"An icon with your charges (green all, yellow last, red none) and the time to the next one. A glow on it and on your action bars says when to purify: your Stagger is very high and you have a charge. Works in combat.")
	local c = FeaturePanel(page, "pbEnabled", "Show the Purifying Brew icon", 212)
	BoundCheckbox(c, "pbShowRecharge", "Show the next charge's time", 0, 0)
	BoundCheckbox(c, "pbCombatOnly", "Only show in combat", BREW_COL2, 0)
	BoundCheckbox(c, "pbSwipe", "Recharge swipe", 0, -28)
	EmptyLookDropdown(c, "pbEmptyLook", "At 0 charges:", -28)
	PairedSlider(c, "pbSize", "Icon size", 0, -64, 24, 128)
	PairedSlider(c, "pbCountFontSize", "Charges text size", BREW_COL2, -64, 8, 64)
	PairedSlider(c, "pbRechargeFontSize", "Next charge text size", 0, -108, 8, 64)

	local g = Panel(page, "Glow when to purify", function()
		return ns.db.pbGlow
	end, function(v)
		ns.db.pbGlow = v
	end)
	g:SetPoint("TOPLEFT", c:GetParent(), "BOTTOMLEFT", 0, -12)
	g:SetPoint("TOPRIGHT", c:GetParent(), "BOTTOMRIGHT", 0, -12)
	g:SetHeight(230)
	widgets.pbGlow = g.toggle
	BoundCheckbox(g.content, "pbGlowIcon", "On the icon", 0, 0)
	BoundCheckbox(g.content, "pbGlowBars", "On your action bars", BREW_COL2, 0)
	PairedSlider(g.content, "pbGlowAt", "From Stagger (percent)", 0, -36, 1, 300)
	PairedSlider(g.content, "pbGlowFullAt", "With all charges, from", BREW_COL2, -36, 1, 300)
	GlowLookControls(g.content, "pbGlow", -88)
end

local function BuildCelestialPage()
	local page = Page("celestial", "Celestial Brew",
		"An icon for Celestial Brew or Celestial Infusion, whichever you have talented: its cooldown, and the time left with a glow while its buff is on you. The game itself draws the buff, so it works in combat.")
	local c = FeaturePanel(page, "cbEnabled", "Show the Celestial Brew icon", 358)
	BoundCheckbox(c, "cbShowTimer", "Show the buff's time left", 0, 0)
	BoundCheckbox(c, "cbCombatOnly", "Only show in combat", BREW_COL2, 0)
	BoundCheckbox(c, "cbShowRecharge", "Cooldown's time (top left)", 0, -28)
	BoundCheckbox(c, "cbSwipe", "Cooldown swipe", BREW_COL2, -28)
	BoundCheckbox(c, "cbReadyGlow", "Gold with all charges, in combat", 0, -56)
	EmptyLookDropdown(c, "cbEmptyLook", "On cooldown:", -56)
	PairedSlider(c, "cbSize", "Icon size", 0, -92, 24, 128)
	PairedSlider(c, "cbTimerFontSize", "Buff time text size", BREW_COL2, -92, 8, 64)
	PairedSlider(c, "cbRechargeFontSize", "Cooldown text size", 0, -136, 8, 48)
	BoundCheckbox(c, "cbGlow", "Glow while its buff is on you", 0, -184)
	GlowLookControls(c, "cbGlow", -216)
end

local function BuildShufflePage()
	local page = Page("shuffle", "Shuffle",
		"Your Shuffle buff with its time left, and warnings in combat, as on the Bone Shield tracker: \"REFRESH\" when little time is left, a red pulsing icon and a voice when it is gone.")
	local c = FeaturePanel(page, "shEnabled", "Show the Shuffle tracker", 270)
	BoundCheckbox(c, "shShowTimer", "Show the time left", 0, 0)
	BoundCheckbox(c, "shCombatOnly", "Only show in combat", BREW_COL2, 0)
	BoundCheckbox(c, "shSwipe", "Swipe on the icon", 0, -28)
	BoundCheckbox(c, "shWarnMissing", "Warn if missing in combat", BREW_COL2, -28)
	BoundCheckbox(c, "shLowWarn", "\"REFRESH\" if low in combat", 0, -56)
	BoundCheckbox(c, "shVoice", "Say \"Refresh Shuffle\"", BREW_COL2, -56)
	PairedSlider(c, "shSize", "Icon size", 0, -94, 24, 128)
	PairedSlider(c, "shTimerFontSize", "Time text size", BREW_COL2, -94, 8, 64)
	PairedSlider(c, "shLowSeconds", "Low below (seconds)", 0, -138, 0, 10)
	PairedSlider(c, "shLowFontSize", "REFRESH text size", BREW_COL2, -138, 8, 64)
	local test = ActionButton(c, "Test voice", 100, function()
		ns.TestShuffleSound()
	end)
	test:SetPoint("TOPLEFT", 0, -182)
end

local function BuildBrewGlowPage()
	local page = Page("brewglow", "Button highlights",
		"Glows on your action bars for special situations, and for Black Ox Brew, Invoke Niuzao and Leg Sweep while ready. Purifying Brew's glow is on its own page. The Ability glow page can light any other ability while it is ready.")
	local c = FeaturePanel(page, "hlEnabled", "Highlight special situations", 458)
	local function Row(key, label, y)
		BoundCheckbox(c, key, label, 0, y)
		GlowStyleDropdown(c, key .. "Style", 30, y - 28)
		widgets[key .. "Color"] = ColorSwatch(c, 230, y - 28, function()
			return ns.db[key .. "Color"]
		end)
	end
	Row("hlBarrel", "Keg Smash: you have Empty Barrel (stronger Keg Smash)", 0)
	Row("hlCelestial", "Celestial Brew or Infusion: every charge in hand", -55)
	Row("hlOx", "Black Ox Brew: ready", -110)
	Row("hlTouch", "Touch of Death: usable on your target", -165)
	Row("hlNiuzao", "Invoke Niuzao: ready", -220)
	Row("hlSweep", "Leg Sweep: ready", -275)
	BoundCheckbox(c, "hlCombatOnly", "Only in combat", 0, -332)
	PairedSlider(c, "hlGlowScale", "Glow size (percent)", 0, -368, 100, 250)
	PairedSlider(c, "hlGlowBright", "Glow brightness (1-3)", BREW_COL2, -368, 1, 3)
end

local function BuildBrewEnergyPage()
	local page = Page("brewenergy", "Energy bar",
		"Your energy as a bar (Brewmaster Monk), with a line at an energy value you choose: 40 is what Keg Smash costs. The bar can glow from that line on.")
	local c = FeaturePanel(page, "bmEnergyEnabled", "Show the energy bar", 290)
	BoundCheckbox(c, "bmEnergyShowText", "Show the energy number", 0, 0)
	BoundCheckbox(c, "bmEnergyCombatOnly", "Only show in combat", BREW_COL2, 0)
	BoundCheckbox(c, "bmEnergyGlow", "Glow from the line on", 0, -28)
	PairedSlider(c, "bmEnergyWidth", "Width", 0, -66, 50, 600)
	PairedSlider(c, "bmEnergyHeight", "Height", BREW_COL2, -66, 8, 100)
	PairedSlider(c, "bmEnergySplit", "Line at (energy, 0 = none)", 0, -114, 0, 120)
	BoundColor(c, "bmEnergyColor", "Color", 0, -166)
end

-- Bone Shield page (Death Knight) ----------------------------------------------

local function BuildBoneShieldPage()
	local page = Page(
		"bone",
		"Bone Shield",
		"An icon with your Bone Shield stacks and the time left, and a warning when it is gone in combat. The game itself draws it, so it keeps working in combat when addons cannot see the buff."
	)
	local p = Panel(page, "Show the Bone Shield tracker", function()
		return ns.db.bsEnabled
	end, function(v)
		ns.db.bsEnabled = v
	end)
	p:SetPoint("TOPLEFT", 0, PAGE_TOP)
	p:SetPoint("TOPRIGHT", 0, PAGE_TOP)
	p:SetHeight(488)
	widgets.bsEnabled = p.toggle
	local c = p.content

	widgets.bsSize = Slider(c, "Icon size", 0, 0, 24, 200, 1, function()
		return ns.db.bsSize
	end, function(v)
		ns.db.bsSize = v
	end)

	widgets.bsStackFontSize = Slider(c, "Stack font size", 0, -52, 8, 96, 1, function()
		return ns.db.bsStackFontSize
	end, function(v)
		ns.db.bsStackFontSize = v
	end)

	widgets.bsTimerFontSize = Slider(c, "Time font size", 0, -104, 8, 96, 1, function()
		return ns.db.bsTimerFontSize
	end, function(v)
		ns.db.bsTimerFontSize = v
	end)

	widgets.bsTimerDecimals = Slider(c, "Tenths of a second below (0 = whole seconds)", 0, -156, 0, 10, 1, function()
		return ns.db.bsTimerDecimals
	end, function(v)
		ns.db.bsTimerDecimals = v
	end)

	widgets.bsLowSeconds = Slider(c, "Low time below, seconds (0 = never)", 0, -208, 0, 30, 1, function()
		return ns.db.bsLowSeconds
	end, function(v)
		ns.db.bsLowSeconds = v
	end)

	widgets.bsLowStacks = Slider(c, "Low stacks below (0 = never)", 0, -260, 0, 12, 1, function()
		return ns.db.bsLowStacks
	end, function(v)
		ns.db.bsLowStacks = v
	end)

	widgets.bsLowFontSize = Slider(c, "REFRESH font size", 0, -312, 8, 96, 1, function()
		return ns.db.bsLowFontSize
	end, function(v)
		ns.db.bsLowFontSize = v
	end)

	widgets.bsShowStacks = Checkbox(c, "Show stack count", 258, 0, function()
		return ns.db.bsShowStacks
	end, function(v)
		ns.db.bsShowStacks = v
	end)

	widgets.bsShowTimer = Checkbox(c, "Show time left", 258, -30, function()
		return ns.db.bsShowTimer
	end, function(v)
		ns.db.bsShowTimer = v
	end)

	widgets.bsSwipe = Checkbox(c, "Cooldown swipe on the icon", 258, -60, function()
		return ns.db.bsSwipe
	end, function(v)
		ns.db.bsSwipe = v
	end)

	widgets.bsCombatOnly = Checkbox(c, "Only show in combat", 258, -90, function()
		return ns.db.bsCombatOnly
	end, function(v)
		ns.db.bsCombatOnly = v
	end)

	widgets.bsWarnMissing = Checkbox(c, "Warn if missing in combat", 258, -120, function()
		return ns.db.bsWarnMissing
	end, function(v)
		ns.db.bsWarnMissing = v
	end)

	widgets.bsLowWarn = Checkbox(c, "\"REFRESH\" if low in combat", 258, -150, function()
		return ns.db.bsLowWarn
	end, function(v)
		ns.db.bsLowWarn = v
	end)

	widgets.bsVoice = Checkbox(c, "Say \"Refresh Bone Shield\"", 258, -180, function()
		return ns.db.bsVoice
	end, function(v)
		ns.db.bsVoice = v
	end)
	local voiceTest = ActionButton(c, "Test voice", 100, function()
		ns.TestBoneSound()
	end)
	voiceTest:SetPoint("TOPLEFT", 262, -214)

	-- Where the message sits; dragging it while unlocked picks "Own place" by itself.
	Label(c, "REFRESH position", 258, -252)
	widgets.bsLowPlace = Dropdown(c, 258, -270, 175, function()
		return ns.BONE_LOW_PLACES
	end, function(item)
		return ns.db.bsLowPlace == item.key
	end, function(item)
		ns.db.bsLowPlace = item.key
	end)

	Label(c, "REFRESH font", 258, -306)
	widgets.bsLowFont = Dropdown(c, 258, -324, 175, GetFonts, function(item)
		return ns.db.bsLowFont == item.path
	end, function(item)
		ns.db.bsLowFont = item.path
	end)

	local hint = Label(c, "Low = under either limit: red timer and, in combat, the REFRESH message (unlock to drag it anywhere). The voice speaks in combat when the buff drops, falls under 5 stacks (needs the Ossuary talent) or is under the time limit (timed from your casts). Fonts, limits and the first three checkboxes show a moment after you stop.",
		0, -368, "GameFontHighlightSmall")
	hint:SetPoint("TOPRIGHT", 0, -368)
	hint:SetJustifyH("LEFT")
end

-- External defensives page ---------------------------------------------------

local EXTDEF_ROW_HEIGHT = 34
local EXTDEF_ROW_WIDTH = 200
local extDefRows = {}

local function ClassLabel(class)
	local color = RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
	local name = (LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[class]) or class
	return color and ("|c%s%s|r"):format(color.colorStr, name) or name
end

-- The settings area is narrow (about 430 wide), so this page is one column: the look on top, the choice of spells below.
local function BuildExtDefPage()
	local page = Page(
		"extdef",
		"External defensives",
		"Big defensives other players put on you, as icons with the time left. The game draws them, so it works in combat."
	)
	local p = Panel(page, "Show external defensives", function()
		return ns.db.edEnabled
	end, function(v)
		ns.db.edEnabled = v
	end)
	p:SetPoint("TOPLEFT", 0, PAGE_TOP)
	p:SetPoint("BOTTOMRIGHT", 0, 0)
	widgets.edEnabled = p.toggle
	local c = p.content

	widgets.edSize = Slider(c, "Icon size", 0, 0, 24, 120, 1, function()
		return ns.db.edSize
	end, function(v)
		ns.db.edSize = v
	end)
	widgets.edMax = Slider(c, "Icons shown at once", 0, -52, 1, 8, 1, function()
		return ns.db.edMax
	end, function(v)
		ns.db.edMax = v
	end)
	widgets.edTimerFontSize = Slider(c, "Time font size", 0, -104, 8, 48, 1, function()
		return ns.db.edTimerFontSize
	end, function(v)
		ns.db.edTimerFontSize = v
	end)

	-- Beside the sliders, with short labels so they fit
	local CX = 276
	widgets.edShowTimer = Checkbox(c, "Show time", CX, 0, function()
		return ns.db.edShowTimer
	end, function(v)
		ns.db.edShowTimer = v
	end)
	widgets.edSwipe = Checkbox(c, "Swipe", CX, -30, function()
		return ns.db.edSwipe
	end, function(v)
		ns.db.edSwipe = v
	end)
	widgets.edGlow = Checkbox(c, "Glow on icons", CX, -90, function()
		return ns.db.edGlow
	end, function(v)
		ns.db.edGlow = v
	end)
	widgets.edCombatOnly = Checkbox(c, "Combat only", CX, -120, function()
		return ns.db.edCombatOnly
	end, function(v)
		ns.db.edCombatOnly = v
	end)
	local hint = Label(c, "Size, font, time, swipe and glow apply a moment after you stop. Use Unlock to move it.", 0, -150,
		"GameFontHighlightSmall")
	hint:SetPoint("TOPRIGHT", c, "TOPRIGHT", 0, -150)
	hint:SetJustifyH("LEFT")

	-- Which defensives
	Label(c, "Show these defensives", 0, -178, "GameFontNormalLarge")
	local x = 0
	for _, preset in ipairs({ { "Select all", "all" }, { "Deselect all", "none" }, { "Healers only", "healers" } }) do
		local b = ActionButton(c, preset[1], 96, function()
			ns.ExtDefPreset(preset[2])
		end)
		b:SetPoint("TOPLEFT", x, -204)
		x = x + 100
	end
	widgets.edOthers = Checkbox(c, "Also show defensives not in this list", -4, -234, function()
		return ns.db.edOthers
	end, function(v)
		ns.db.edOthers = v
	end)

	-- Two columns of rows, in a scroll frame in case the list grows
	local scroll = CreateFrame("ScrollFrame", nil, c, "UIPanelScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT", 0, -266)
	scroll:SetPoint("BOTTOMRIGHT", -26, 0)
	local child = CreateFrame("Frame", nil, scroll)
	child:SetSize(EXTDEF_ROW_WIDTH * 2, 1)
	scroll:SetScrollChild(child)

	for i, e in ipairs(ns.EXTDEF_CATALOG) do
		local col, line = (i - 1) % 2, math.floor((i - 1) / 2)
		local row = CreateFrame("Frame", nil, child)
		row:SetSize(EXTDEF_ROW_WIDTH, EXTDEF_ROW_HEIGHT)
		row:SetPoint("TOPLEFT", col * EXTDEF_ROW_WIDTH, -line * EXTDEF_ROW_HEIGHT)
		row.entry = e
		row.check = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
		row.check:SetSize(24, 24)
		row.check:SetPoint("LEFT", 0, 0)
		row.check:SetScript("OnClick", function(self)
			ns.db.edOff[e.ids[1]] = (not self:GetChecked()) or nil
			ns.Apply()
		end)
		local icon = row:CreateTexture(nil, "ARTWORK")
		icon:SetSize(26, 26)
		icon:SetPoint("LEFT", row.check, "RIGHT", 2, 0)
		icon:SetTexture(C_Spell.GetSpellTexture(e.ids[1]) or 134400)
		local name = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
		name:SetPoint("TOPLEFT", icon, "TOPRIGHT", 5, 0)
		name:SetPoint("RIGHT", row, "RIGHT", -2, 0)
		name:SetJustifyH("LEFT")
		name:SetWordWrap(false)
		name:SetText(C_Spell.GetSpellName(e.ids[1]) or e.name)
		local detail = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
		detail:SetPoint("BOTTOMLEFT", icon, "BOTTOMRIGHT", 5, 0)
		detail:SetText(ClassLabel(e.class) .. (e.healer and "  |cff33ff99healer|r" or ""))
		extDefRows[i] = row
	end
	child:SetHeight(math.ceil(#ns.EXTDEF_CATALOG / 2) * EXTDEF_ROW_HEIGHT)

	widgets.edList = {
		Refresh = function()
			for _, row in ipairs(extDefRows) do
				row.check:SetChecked(not ns.db.edOff[row.entry.ids[1]])
			end
		end,
	}
end

-- Combat potions page ---------------------------------------------------------

local POTION_ROW_WIDTH, POTION_ROW_HEIGHT = 200, 34

local function BuildPotionsPage()
	local page = Page("potions", "Combat potions",
		"An icon for each combat potion in your bags, such as Potion of Recklessness. It glows while you can drink the potion and turns grey with the time left while it is on cooldown.")
	local c = FeaturePanel(page, "potEnabled", "Show combat potions", 240)
	local COL2 = 215
	local function PairedSlider(key, label, x, y, minV, maxV)
		BoundSlider(c, key, label, x, y, minV, maxV)
		widgets[key]:SetWidth(150)
	end
	BoundCheckbox(c, "potGlow", "Glow while ready", 0, 0)
	BoundCheckbox(c, "potCombatOnly", "Only show in combat", COL2, 0)
	BoundCheckbox(c, "potShowTimer", "Cooldown time left", 0, -28)
	BoundCheckbox(c, "potInstanceOnly", "Only in dungeons and raids", COL2, -28)
	BoundCheckbox(c, "potShowCount", "How many you have", 0, -56)
	PairedSlider("potSize", "Icon size", 0, -92, 24, 128)
	PairedSlider("potTimerFontSize", "Time text size", COL2, -92, 8, 64)
	PairedSlider("potCountFontSize", "Count text size", 0, -136, 8, 48)

	-- The listed combat potions and whatever other potions are in the bags: rows are made as they turn up.
	local p = Panel(page, "Potions to show")
	p:SetPoint("TOPLEFT", c:GetParent(), "BOTTOMLEFT", 0, -12)
	p:SetPoint("BOTTOMRIGHT", 0, 0)
	local scroll = CreateFrame("ScrollFrame", nil, p.content, "UIPanelScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT", 0, 0)
	scroll:SetPoint("BOTTOMRIGHT", -26, 0)
	local child = CreateFrame("Frame", nil, scroll)
	child:SetSize(POTION_ROW_WIDTH * 2, 1)
	scroll:SetScrollChild(child)

	local rows = {}
	local function Row(i)
		local row = CreateFrame("Frame", nil, child)
		row:SetSize(POTION_ROW_WIDTH, POTION_ROW_HEIGHT)
		row:SetPoint("TOPLEFT", (i - 1) % 2 * POTION_ROW_WIDTH, -math.floor((i - 1) / 2) * POTION_ROW_HEIGHT)
		row.check = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
		row.check:SetSize(24, 24)
		row.check:SetPoint("LEFT", 0, 0)
		row.check:SetScript("OnClick", function(self)
			ns.db.potShow[row.spell] = self:GetChecked() and true or false
			ns.Apply()
		end)
		row.icon = row:CreateTexture(nil, "ARTWORK")
		row.icon:SetSize(26, 26)
		row.icon:SetPoint("LEFT", row.check, "RIGHT", 2, 0)
		row.name = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
		row.name:SetPoint("TOPLEFT", row.icon, "TOPRIGHT", 5, 0)
		row.name:SetPoint("RIGHT", row, "RIGHT", -2, 0)
		row.name:SetJustifyH("LEFT")
		row.name:SetWordWrap(false)
		row.detail = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
		row.detail:SetPoint("BOTTOMLEFT", row.icon, "BOTTOMRIGHT", 5, 0)
		rows[i] = row
		return row
	end
	widgets.potList = {
		Refresh = function()
			local list = ns.PotionChoices()
			for i, potion in ipairs(list) do
				local row = rows[i] or Row(i)
				local none = potion.count == 0
				row.spell = potion.spell
				row.check:SetChecked(ns.PotionWanted(potion.spell))
				row.icon:SetTexture(potion.icon)
				row.icon:SetDesaturated(none)
				row.name:SetText(potion.name)
				row.detail:SetText(none and "|cff808080none in your bags|r" or ("|cff33ff99%s in your bags|r"):format(potion.count))
				row:Show()
			end
			for i = #list + 1, #rows do
				rows[i]:Hide()
			end
			child:SetHeight(math.max(1, math.ceil(#list / 2) * POTION_ROW_HEIGHT))
		end,
	}
	ns.RefreshPotionList = widgets.potList.Refresh -- your bags changed while the window is open
end

local function BuildPotionCountdownPage()
	local page = Page("potioncountdown", "Potion countdown",
		"In the last seconds of your potion's cooldown, its icon shows in the middle of the screen and counts down, then goes away when you can drink. It follows the potions ticked on the Combat potions page.")
	local c = FeaturePanel(page, "potSoonEnabled", "Show the countdown", 300)
	local COL2 = 215
	local function PairedSlider(key, label, x, y, minV, maxV)
		BoundSlider(c, key, label, x, y, minV, maxV)
		widgets[key]:SetWidth(150)
	end
	BoundSlider(c, "potSoonSeconds", "Show it at this many seconds left", 0, 0, 1, 30)
	PairedSlider("potSoonSize", "Icon size", 0, -50, 16, 128)
	PairedSlider("potSoonFontSize", "Time text size", COL2, -50, 8, 64)
	BoundCheckbox(c, "potSoonGlow", "Moving border", 0, -104)
	widgets.potSoonGlowColor = ColorSwatch(c, COL2, -106, function()
		return ns.db.potSoonGlowColor
	end)
	PairedSlider("potSoonGlowThick", "Border thickness", 0, -146, 1, 10)
	BoundCheckbox(c, "potSoonSay", "Say \"Potion ready\" when you can drink it", 0, -200)
end

-- Absorb page ----------------------------------------------------------------

local function BuildAbsorbPage()
	local druid = ns.IsDruid()
	local page = Page(
		"absorb",
		"Absorb shield",
		druid and "Shows a Power Word: Shield icon with your total absorb (Frenzied Regeneration and any other absorbs) while you have one."
			or "Shows a Power Word: Shield icon with your total absorb while you have one."
	)
	local p = Panel(page, "Show the absorb icon", function()
		return ns.db.absorbEnabled
	end, function(v)
		ns.db.absorbEnabled = v
	end)
	p:SetPoint("TOPLEFT", 0, PAGE_TOP)
	p:SetPoint("TOPRIGHT", 0, PAGE_TOP)
	p:SetHeight(druid and 230 or 170)
	widgets.absorbEnabled = p.toggle
	local c = p.content

	widgets.absorbSize = Slider(c, "Icon size", 0, 0, 24, 200, 1, function()
		return ns.db.absorbSize
	end, function(v)
		ns.db.absorbSize = v
	end)

	widgets.absorbFontSize = Slider(c, "Font size", 0, -56, 8, 96, 1, function()
		return ns.db.absorbFontSize
	end, function(v)
		ns.db.absorbFontSize = v
	end)

	if druid then
		widgets.absorbFrenziedOnly = Checkbox(c, "Only while Frenzied Regeneration is active", 0, -112, function()
			return ns.db.absorbFrenziedOnly
		end, function(v)
			ns.db.absorbFrenziedOnly = v
		end)
	end
end

-- Voice reminders page -------------------------------------------------------

local function SpeakOrReport(text)
	local ok, err = ns.Speak(text)
	if not ok then
		ns.Print("voice failed: " .. err)
	end
end

local function VoiceItems()
	local items = { { name = "Automatic" } }
	for _, voice in ipairs(ns.GetVoices()) do
		items[#items + 1] = { name = ns.ShortVoiceName(voice.name), voiceName = voice.name }
	end
	return items
end

local function TrinketItems()
	local items = { { name = "None" } }
	local found = false
	for _, t in ipairs(ns.GetUseTrinkets()) do
		local where = t.where == "bags" and " |cff888888(bags)|r" or ""
		items[#items + 1] = { itemID = t.itemID, name = ("|T%s:16|t %s%s"):format(tostring(t.icon or 134400), t.name, where) }
		found = found or t.itemID == ns.db.trinketItemID
	end
	-- Keep the current pick listed (and the dropdown labelled) after it left the character.
	local id = ns.db.trinketItemID
	if id and not found then
		local name = C_Item.GetItemNameByID(id) or ("item " .. id)
		items[#items + 1] = { itemID = id, name = name .. " |cff888888(not on character)|r" }
	end
	return items
end

local function BuildRemindersPage()
	local page = Page(
		"reminders",
		"Voice reminders",
		ns.IsDruid() and "Text-to-speech callouts when a cooldown is ready again or a proc happens."
			or ns.IsDeathKnight() and "A callout when Dancing Rune Weapon comes up, and a text-to-speech callout and action-bar glow when your on-use trinket is ready again."
			or "Text-to-speech callout and action-bar glow when your on-use trinket is ready again."
	)

	local v = Panel(page, "Voice")
	v:SetPoint("TOPLEFT", 0, PAGE_TOP)
	v:SetPoint("TOPRIGHT", 0, PAGE_TOP)
	v:SetHeight(110)
	widgets.voice = Dropdown(v.content, 0, 0, 220, VoiceItems, function(item)
		return item.voiceName == ns.db.voiceName
	end, function(item)
		ns.db.voiceName = item.voiceName
		SpeakOrReport("Trinket ready")
	end)
	local test = ActionButton(v.content, "Test", 80, function()
		SpeakOrReport("Trinket ready")
	end)
	test:SetPoint("TOPLEFT", 240, 0)
	local hint = Label(v.content, "Automatic uses the voice picked in MonroMDTTrack, otherwise the best installed one.", 0, -36,
		"GameFontHighlightSmall")
	hint:SetPoint("TOPRIGHT", 0, -36)
	hint:SetJustifyH("LEFT")

	local t = Panel(page, "Trinket")
	t:SetPoint("TOPLEFT", v, "BOTTOMLEFT", 0, -12)
	t:SetPoint("TOPRIGHT", v, "BOTTOMRIGHT", 0, -12)
	t:SetHeight(165)
	Label(t.content, "On-use trinket", 0, 0)
	widgets.trinket = Dropdown(t.content, 0, -18, 300, TrinketItems, function(item)
		return item.itemID == ns.db.trinketItemID
	end, function(item)
		ns.db.trinketItemID = item.itemID
		widgets.trinketStatus:Refresh()
	end)
	widgets.trinketEnabled = Checkbox(t.content, "Say \"Trinket ready\"", 0, -50, function()
		return ns.db.trinketEnabled
	end, function(value)
		ns.db.trinketEnabled = value
		RefreshNav()
	end)
	widgets.trinketGlow = Checkbox(t.content, "Glow on action bars while ready", 220, -50, function()
		return ns.db.trinketGlow
	end, function(value)
		ns.db.trinketGlow = value
		RefreshNav()
	end)
	widgets.trinketStatus = Label(t.content, "", 0, -86, "GameFontHighlight")
	widgets.trinketStatus.Refresh = function(self)
		local id = ns.db.trinketItemID
		if not id then
			self:SetText("|cffff5555No trinket selected|r - only trinkets with a Use: effect are listed")
		elseif C_Item.IsEquippedItem(id) then
			self:SetText("|cff33ff99Equipped|r - the glow is previewed on its action button while this panel is open")
		else
			self:SetText("|cffffaa00Not equipped|r - no reminder or glow until you equip it")
		end
	end

	if ns.IsDeathKnight() then
		local w = Panel(page, "Dancing Rune Weapon", function()
			return ns.db.weaponEnabled
		end, function(value)
			ns.db.weaponEnabled = value
		end)
		w:SetPoint("TOPLEFT", t, "BOTTOMLEFT", 0, -12)
		w:SetPoint("TOPRIGHT", t, "BOTTOMRIGHT", 0, -12)
		w:SetHeight(95)
		widgets.weaponEnabled = w.toggle
		local weaponTest = ActionButton(w, "Test", 60, function()
			PlaySoundFile(ns.WEAPON_SOUND, "Master")
		end)
		weaponTest:SetPoint("TOPRIGHT", -8, -8)
		local weaponText = Label(w.content, "Says \"Weapon\" when Dancing Rune Weapon comes up, whether you cast it or a talent triggers it.",
			0, 0, "GameFontHighlight")
		weaponText:SetPoint("TOPRIGHT")
		weaponText:SetJustifyH("LEFT")
	end

	if not ns.IsDruid() then
		return -- Heart of the Wild and Apex are Druid-only
	end

	-- Heart of the Wild and Apex share a row.
	local h = Panel(page, "Heart of the Wild ready", function()
		return ns.db.heartEnabled
	end, function(value)
		ns.db.heartEnabled = value
	end)
	h:SetPoint("TOPLEFT", t, "BOTTOMLEFT", 0, -12)
	h:SetPoint("TOPRIGHT", t, "BOTTOM", -6, -12)
	h:SetHeight(95)
	widgets.heartEnabled = h.toggle
	widgets.heartStatus = Label(h.content, "", 0, 0, "GameFontHighlight")
	widgets.heartStatus:SetPoint("TOPRIGHT")
	widgets.heartStatus:SetJustifyH("LEFT")
	widgets.heartStatus.Refresh = function(self)
		if ns.KnownHeartOfTheWild() then
			self:SetText("|cff33ff99Talented|r - says \"Heart of the Wild ready\" when its cooldown ends")
		else
			self:SetText("|cffffaa00Not talented|r - no reminder until you take it")
		end
	end

	local a = Panel(page, "Apex proc", function()
		return ns.db.apexEnabled
	end, function(value)
		ns.db.apexEnabled = value
	end)
	a:SetPoint("TOPLEFT", t, "BOTTOM", 6, -12)
	a:SetPoint("TOPRIGHT", t, "BOTTOMRIGHT", 0, -12)
	a:SetHeight(95)
	widgets.apexEnabled = a.toggle
	local apexTest = ActionButton(a, "Test", 60, function()
		PlaySoundFile(ns.APEX_SOUND, "Master")
	end)
	apexTest:SetPoint("TOPRIGHT", -8, -8)
	local apexText = Label(a.content, "Says \"Apex\" when Wild Guardian awakens a spirit (Answered Calling).", 0, 0,
		"GameFontHighlight")
	apexText:SetPoint("TOPRIGHT")
	apexText:SetJustifyH("LEFT")
end

-- Enrage panel page ----------------------------------------------------------

local function BuildEnragePage()
	local page = Page(
		"enrage",
		"Enrage panel",
		"Lists the enemies that are enraged right now, so you know which one to cast Soothe on. Needs enemy nameplates turned on."
	)
	local p = Panel(page, "Show the enrage panel", function()
		return ns.db.enrageEnabled
	end, function(v)
		ns.db.enrageEnabled = v
	end)
	p:SetPoint("TOPLEFT", 0, PAGE_TOP)
	p:SetPoint("TOPRIGHT", 0, PAGE_TOP)
	p:SetHeight(440)
	widgets.enrageEnabled = p.toggle
	local c = p.content

	widgets.enrageWidth = Slider(c, "Panel width", 0, 0, 160, 400, 1, function()
		return ns.db.enrageWidth
	end, function(v)
		ns.db.enrageWidth = v
	end)

	widgets.enrageRows = Slider(c, "Mobs listed", 0, -56, 1, 6, 1, function()
		return ns.db.enrageRows
	end, function(v)
		ns.db.enrageRows = v
	end)

	widgets.enrageMarkerSize = Slider(c, "Nameplate marker size", 0, -112, 24, 96, 1, function()
		return ns.db.enrageMarkerSize
	end, function(v)
		ns.db.enrageMarkerSize = v
	end)

	-- Beside the marker size, so a marker that collides with your raid markers is a one-click fix.
	Label(c, "Marker position", 258, -112)
	widgets.enrageMarkerSide = Dropdown(c, 258, -130, 175, function()
		return ns.MARKER_SIDES
	end, function(item)
		return ns.db.enrageMarkerSide == item.key
	end, function(item)
		ns.db.enrageMarkerSide = item.key
	end)

	-- What the marker shows: only buffs you can Soothe, or any dispellable buff (the fallback if "mine" shows nothing).
	Label(c, "Marker shows", 258, -56)
	widgets.enrageMarkerFilter = Dropdown(c, 258, -74, 175, function()
		return ns.MARKER_FILTERS
	end, function(item)
		return ns.db.enrageMarkerFilter == item.key
	end, function(item)
		ns.db.enrageMarkerFilter = item.key
	end)

	widgets.enrageSay = Checkbox(c, "Say \"Soothe\" when a mob enrages", 0, -170, function()
		return ns.db.enrageSay
	end, function(v)
		ns.db.enrageSay = v
	end)
	local test = ActionButton(c, "Test", 60, function()
		SpeakOrReport("Soothe")
	end)
	test:SetPoint("TOPLEFT", 258, -172)

	-- Played by the game itself, so unlike the line above it also works in dungeon combat.
	widgets.enrageVoice = Checkbox(c, "Say \"Enrage\" (works in dungeon combat)", 0, -200, function()
		return ns.db.enrageVoice
	end, function(v)
		ns.db.enrageVoice = v
	end)
	local testEnrage = ActionButton(c, "Test", 60, function()
		ns.TestEnrageSound()
	end)
	testEnrage:SetPoint("TOPLEFT", 258, -202)

	widgets.enrageMarker = Checkbox(c, "Mark the mob's nameplate", 0, -230, function()
		return ns.db.enrageMarker
	end, function(v)
		ns.db.enrageMarker = v
	end)

	widgets.enrageStatus = Label(c, "", 0, -274, "GameFontHighlight")
	widgets.enrageStatus:SetPoint("TOPRIGHT", 0, -274)
	widgets.enrageStatus:SetJustifyH("LEFT")
	widgets.enrageStatus.Refresh = function(self)
		if ns.KnowsSoothe and ns.KnowsSoothe() then
			self:SetText("|cff33ff99Soothe known|r - the panel appears while an enemy nameplate carries an enrage")
		else
			self:SetText("|cffffaa00Soothe not found in your spellbook|r - the panel stays hidden until you have it")
		end
	end

	local hint = Label(c, "In dungeon combat the game hides enemy buffs from addons, so there the nameplate marker shows which "
		.. "mob to Soothe (with three Matriarchs, the one with the icon) and \"Enrage\" tells you when: both are drawn and played "
		.. "by the game itself. \"Enrage\" knows the Season 2 enrages by spell. Needs enemy nameplates on. The list and "
		.. "\"Soothe\" only work where the addon can read the mob: out of combat and in the open world.", 0, -302,
		"GameFontHighlightSmall")
	hint:SetPoint("TOPRIGHT", 0, -302)
	hint:SetJustifyH("LEFT")
end

-- Dispel page ----------------------------------------------------------------

local function BuildDispelPage()
	local page = Page(
		"dispel",
		"Dispel",
		"Says what to dispel when someone in your group has it and your dispel is ready. Remove Corruption (Nature's Cure) removes poison and curse."
	)
	local p = Panel(page, "Dispel callouts", function()
		return ns.db.dispelEnabled
	end, function(v)
		ns.db.dispelEnabled = v
	end)
	p:SetPoint("TOPLEFT", 0, PAGE_TOP)
	p:SetPoint("TOPRIGHT", 0, PAGE_TOP)
	p:SetHeight(350)
	widgets.dispelEnabled = p.toggle
	local c = p.content

	widgets.dispelPoison = Checkbox(c, "Say \"Dispel poison\"", 0, 0, function()
		return ns.db.dispelPoison
	end, function(v)
		ns.db.dispelPoison = v
	end)
	local poisonTest = ActionButton(c, "Test", 60, function()
		SpeakOrReport("Dispel poison")
	end)
	poisonTest:SetPoint("TOPLEFT", 300, -2)

	widgets.dispelCurse = Checkbox(c, "Say \"Dispel curse\"", 0, -32, function()
		return ns.db.dispelCurse
	end, function(v)
		ns.db.dispelCurse = v
	end)
	local curseTest = ActionButton(c, "Test", 60, function()
		SpeakOrReport("Dispel curse")
	end)
	curseTest:SetPoint("TOPLEFT", 300, -34)

	widgets.dispelSelf = Checkbox(c, "Also announce debuffs on myself", 0, -72, function()
		return ns.db.dispelSelf
	end, function(v)
		ns.db.dispelSelf = v
	end)

	widgets.dispelCombatOnly = Checkbox(c, "Only in combat", 0, -102, function()
		return ns.db.dispelCombatOnly
	end, function(v)
		ns.db.dispelCombatOnly = v
	end)

	widgets.dispelStatus = Label(c, "", 0, -146, "GameFontHighlight")
	widgets.dispelStatus:SetPoint("TOPRIGHT", 0, -146)
	widgets.dispelStatus:SetJustifyH("LEFT")
	widgets.dispelStatus.Refresh = function(self)
		if ns.KnowsDispel and ns.KnowsDispel() then
			self:SetText("|cff33ff99Dispel known|r - announced when it is off cooldown and a group member in range carries a debuff you can remove")
		else
			self:SetText("|cffffaa00Remove Corruption not found in your spellbook|r - no callouts until you have it")
		end
	end

	local hint = Label(c, "The callout repeats every few seconds while the debuff stays and your dispel is ready, and stops "
		.. "while the dispel is on cooldown. Out of combat and in the open world the addon reads each member's debuffs. "
		.. "In dungeon combat the client hides them, so the addon asks the game to filter by dispel type instead; whether "
		.. "that stays readable there is what /mtr dispeldebug shows.", 0, -196, "GameFontHighlightSmall")
	hint:SetPoint("TOPRIGHT", 0, -196)
	hint:SetJustifyH("LEFT")
end

-- Main panel -----------------------------------------------------------------

-- Builds one settings page; an error in it is reported in chat instead of leaving the whole window unregistered.
local function SafeBuild(build, name)
	local ok, err = pcall(build)
	if not ok then
		ns.Print(("settings page %s failed to build: %s"):format(name, tostring(err)))
	end
end

local function BuildMainPanel()
	panel = CreateFrame("Frame")
	panel.name = "MonroTracker"
	panel:Hide() -- the settings window shows it; left shown, opening it in an already open window would not run OnShow

	-- Sidebar: feature navigation, with the always-needed positioning buttons at the bottom
	local nav = CreateFrame("Frame", nil, panel)
	nav:SetPoint("TOPLEFT", 16, -16)
	nav:SetPoint("BOTTOMLEFT", 16, 16)
	nav:SetWidth(NAV_WIDTH)
	Label(nav, "MonroTracker", 0, 0, "GameFontNormalHuge")

	-- Druid-only features get no sidebar entry (or page) on other classes.
	local druid = ns.IsDruid()
	local navY = -44
	local function Nav(key, label, isOn)
		NavItem(nav, key, label, navY, isOn)
		navY = navY - NAV_ROW
	end

	Nav("general", "General")
	if druid then
		Nav("bear", "Bear Form text", function()
			return ns.db.textEnabled
		end)
		Nav("indicator", "Moonfire indicator", function()
			return ns.db.indicatorEnabled
		end)
	end
	Nav("trackers", "Ability trackers", function()
		return ns.db.trackersEnabled
	end)
	Nav("glow", "Ability glow", function()
		return ns.db.glowEnabled
	end)
	if druid then
		Nav("rage", "Rage panel", function()
			return ns.db.rageEnabled
		end)
		Nav("combo", "Combo point bar", function()
			return ns.db.cpEnabled
		end)
		Nav("energy", "Energy bar", function()
			return ns.db.energyEnabled
		end)
		Nav("enrage", "Enrage panel", function()
			return ns.db.enrageEnabled
		end)
		Nav("dispel", "Dispel", function()
			return ns.db.dispelEnabled
		end)
	end
	if ns.IsDeathKnight() then
		Nav("runic", "Runic power bar", function()
			return ns.db.rpEnabled
		end)
		Nav("bone", "Bone Shield", function()
			return ns.db.bsEnabled
		end)
	end
	if ns.IsDemonHunter() then
		Nav("fury", "Fury bar", function()
			return ns.db.furyEnabled
		end)
		Nav("souls", "Soul Fragments", function()
			return ns.db.sfEnabled
		end)
		Nav("voidfall", "Voidfall", function()
			return ns.db.vfEnabled
		end)
		Nav("untethered", "Untethered Rage", function()
			return ns.db.urEnabled or ns.db.glowUrEnabled
		end)
		Nav("fierybrand", "Fiery Brand", function()
			return ns.db.fbEnabled
		end)
		Nav("consume", "Consume Magic", function()
			return ns.db.cmEnabled
		end)
		Nav("felfire", "Felfire Fist", function()
			return ns.db.glowFfEnabled
		end)
		Nav("soulglow", "Fragment glows", function()
			return ns.db.glowSoulsEnabled
		end)
		Nav("metaglow", "Metamorphosis glow", function()
			return ns.db.glowMetaEnabled
		end)
		Nav("glowlook", "Glow look")
	end
	if ns.IsMonk() then
		Nav("stagger", "Stagger bar", function()
			return ns.db.stgEnabled
		end)
		Nav("purifying", "Purifying Brew", function()
			return ns.db.pbEnabled or ns.db.pbGlow
		end)
		Nav("celestial", "Celestial Brew", function()
			return ns.db.cbEnabled
		end)
		Nav("shuffle", "Shuffle", function()
			return ns.db.shEnabled
		end)
		Nav("brewenergy", "Energy bar", function()
			return ns.db.bmEnergyEnabled
		end)
		Nav("brewglow", "Button highlights", function()
			return ns.db.hlEnabled
		end)
	end
	Nav("extdef", "External defensives", function()
		return ns.db.edEnabled
	end)
	Nav("potions", "Combat potions", function()
		return ns.db.potEnabled
	end)
	Nav("potioncountdown", "Potion countdown", function()
		return ns.db.potSoonEnabled
	end)
	Nav("absorb", "Absorb shield", function()
		return ns.db.absorbEnabled
	end)
	Nav("reminders", "Voice reminders", function()
		local db = ns.db
		return db.trinketEnabled or db.trinketGlow or (druid and (db.heartEnabled or db.apexEnabled))
			or (ns.IsDeathKnight() and db.weaponEnabled)
	end)

	local reset = ActionButton(nav, "Reset all", NAV_WIDTH, function()
		ns.ResetAll()
	end)
	reset:SetPoint("BOTTOMLEFT", 0, 0)
	widgets.unlock = ActionButton(nav, "", NAV_WIDTH, function()
		ns.SetUnlocked(not ns.unlocked)
	end)
	widgets.unlock:SetPoint("BOTTOMLEFT", reset, "TOPLEFT", 0, 6)
	widgets.unlock.Refresh = function(self)
		self:SetText(ns.unlocked and "Lock" or "Unlock to move")
	end

	local sep = panel:CreateTexture(nil, "ARTWORK")
	sep:SetPoint("TOPLEFT", nav, "TOPRIGHT", 8, 0)
	sep:SetPoint("BOTTOMLEFT", nav, "BOTTOMRIGHT", 8, 0)
	sep:SetWidth(1)
	sep:SetColorTexture(1, 1, 1, 0.12)

	content = CreateFrame("Frame", nil, panel)
	content:SetPoint("TOPLEFT", nav, "TOPRIGHT", 24, 0)
	content:SetPoint("BOTTOMRIGHT", -16, 16)

	SafeBuild(BuildGeneralPage, "BuildGeneralPage")
	if druid then
		SafeBuild(BuildBearPage, "BuildBearPage")
		SafeBuild(BuildIndicatorPage, "BuildIndicatorPage")
	end
	SafeBuild(BuildTrackerPage, "BuildTrackerPage")
	SafeBuild(BuildGlowPage, "BuildGlowPage")
	if druid then
		SafeBuild(BuildRagePage, "BuildRagePage")
		SafeBuild(BuildComboPointsPage, "BuildComboPointsPage")
		SafeBuild(BuildEnergyPage, "BuildEnergyPage")
	end
	if ns.IsDeathKnight() then
		SafeBuild(BuildRunicPowerPage, "BuildRunicPowerPage")
		SafeBuild(BuildBoneShieldPage, "BuildBoneShieldPage")
	end
	if ns.IsDemonHunter() then
		SafeBuild(BuildFuryPage, "BuildFuryPage")
		SafeBuild(BuildSoulFragmentsPage, "BuildSoulFragmentsPage")
		SafeBuild(BuildVoidfallPage, "BuildVoidfallPage")
		SafeBuild(BuildUntetheredPage, "BuildUntetheredPage")
		SafeBuild(BuildFieryBrandPage, "BuildFieryBrandPage")
		SafeBuild(BuildConsumeMagicPage, "BuildConsumeMagicPage")
		SafeBuild(BuildFelfirePage, "BuildFelfirePage")
		SafeBuild(BuildSoulGlowPage, "BuildSoulGlowPage")
		SafeBuild(BuildMetaGlowPage, "BuildMetaGlowPage")
		SafeBuild(BuildGlowLookPage, "BuildGlowLookPage")
	end
	if ns.IsMonk() then
		SafeBuild(BuildStaggerPage, "BuildStaggerPage")
		SafeBuild(BuildPurifyingPage, "BuildPurifyingPage")
		SafeBuild(BuildCelestialPage, "BuildCelestialPage")
		SafeBuild(BuildShufflePage, "BuildShufflePage")
		SafeBuild(BuildBrewEnergyPage, "BuildBrewEnergyPage")
		SafeBuild(BuildBrewGlowPage, "BuildBrewGlowPage")
	end
	SafeBuild(BuildExtDefPage, "BuildExtDefPage")
	SafeBuild(BuildPotionsPage, "BuildPotionsPage")
	SafeBuild(BuildPotionCountdownPage, "BuildPotionCountdownPage")
	SafeBuild(BuildAbsorbPage, "BuildAbsorbPage")
	SafeBuild(BuildRemindersPage, "BuildRemindersPage")
	if druid then
		SafeBuild(BuildEnragePage, "BuildEnragePage")
		SafeBuild(BuildDispelPage, "BuildDispelPage")
	end
	SelectPage(currentPage)

	TrackConfigVisibility(panel)
end

-- Public ---------------------------------------------------------------------

function ns.RefreshConfig()
	if not panel then
		return
	end
	selected = math.max(1, math.min(selected, math.max(1, #ns.TrackerList())))
	for key, w in pairs(widgets) do
		-- One widget failing must not leave the rest of the window unrefreshed (blank sliders, no status dots).
		local ok, err = pcall(w.Refresh, w)
		if not ok and not refreshReported[key] then
			refreshReported[key] = true
			ns.Print(("settings widget '%s' failed to refresh: %s"):format(tostring(key), tostring(err)))
		end
	end
	RefreshNav()
	UpdateListButtons()
	local hasTracker = ns.TrackerList()[selected] ~= nil
	editorPanel:SetShown(hasTracker)
	emptyHint:SetShown(not hasTracker)
	if hasTracker then
		for _, w in pairs(trackerWidgets) do
			w:Refresh()
		end
	end
end

function ns.OpenConfig()
	if InCombatLockdown() then
		ns.Print("the game does not let addons open the settings window in combat - try again after the fight")
	elseif Settings and Settings.OpenToCategory and category then
		Settings.OpenToCategory(category:GetID())
	else
		ns.Print("the settings window was not created (see the error printed at login)")
	end
end

function ns.InitConfig()
	local ok, err = pcall(BuildMainPanel)
	if not ok then
		ns.Print("settings window failed to build: " .. tostring(err))
	end
	category = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
	Settings.RegisterAddOnCategory(category)
end
