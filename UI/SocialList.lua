--------------------------------------------------------------------------------
-- Old Friends List inside the game's Social window (O), "integrated" mode: a collapsible group
-- "Old Friends List x/y" above Blizzard's Favorites, with cards drawn like Blizzard's.
--
-- Blizzard's friends list is never touched: no adding to its data, calling or wrapping its code
-- (its cards would then run as addon code and their protected calls get blocked). We only read
-- plain fields and use frame calls.
--
-- One scroll (SINGLE_SCROLL): our scroll box takes the place of Blizzard's list and holds our group
-- and, below it, Blizzard's list itself (reparented, as tall as its content), so one scroll bar
-- scrolls both. Turning the mode off puts everything back. Otherwise: two scrolls, our group with its
-- own scroll list at the top and Blizzard's list moved down.
--------------------------------------------------------------------------------

local _, ns = ...
local Data, L, UI, Safe = ns.Data, ns.L, ns.UI, ns.Safe

local SocialList = {}
ns.SocialList = SocialList

local SINGLE_SCROLL = true
-- The layout, chosen once when the section is built: one scroll, unless the controller interface
-- is on. The controller's cursor reads the scroll boxes it moves through, and with one scroll
-- Blizzard's list sits inside ours (ours taints it). With the controller: two scrolls / NATIVE_NAV.
local single

local ROW_TEMPLATE = "OldFriendsListSocialRowTemplate"
local ROW_HEIGHT, ROW_SPACING = 58, 3
local HEADER_HEIGHT = 24
-- two scrolls: more friends than this and the group scrolls on its own; one scroll: all of them
local TWO_SCROLL_ROWS = 4
local function MaxRows()
	local one = single
	if one == nil then one = SINGLE_SCROLL end
	return one and math.huge or TWO_SCROLL_ROWS
end
local PAN_EXTENT = 36              -- one mouse wheel step in the single scroll (about Blizzard's)
local PAD_LEFT, PAD_RIGHT, PAD_TOP = 10, 7, 10
-- below our last card: nothing more (Blizzard's list starts with its own padding, ~12)
local END_GAP = 0
-- collapsed: header to header, like Blizzard's collapsed groups (measured in game: 2 less)
local COLLAPSED_END_GAP = -2
local DOT_MARGIN = 6               -- room for the status dots, centred on the cards' top-left corner
local HEADER_GAP = 8               -- header to first card, same as Blizzard's Favorites
-- our scroll bar goes where Blizzard puts its own (its template: x 5, top -7, bottom 4); read from
-- Blizzard's scroll bar anchors when they're the usual kind
local BAR_X, BAR_TOP, BAR_BOTTOM = 5, -7, 4

local list            -- SocialUIFrame.FriendsList
local section, header
local scrollBox, scrollBar, view                 -- two scrolls: our group's own scroll list
local viewport, viewportBar, content, holder     -- one scroll: our scroll box, its bar, what it scrolls
local slot                                       -- one scroll: the place Blizzard's list fills (in content)
local rows = {}                                  -- one scroll: our cards (plain frames)
local engaged         -- one scroll: Blizzard's list is inside our scroll box right now
local pending         -- one scroll: a change waits for the end of combat
local sectionHeight = 0
local original = {}   -- one scroll: Blizzard's list and scroll bar as they were (parent, level, wheel)
local saved = {}      -- [frame] = its original anchors, to shift and restore
local installed, failed

function SocialList.Enabled()
	return ns.db and ns.db.settings.socialMode == "integrated" or false
end

function SocialList.Installed()
	return installed and true or false
end

--------------------------------------------------------------------------------
-- Moving Blizzard's list down (and back)
--------------------------------------------------------------------------------

local function SaveAnchors(frame)
	if not frame or saved[frame] then return end
	local points = {}
	for i = 1, frame:GetNumPoints() do points[i] = { frame:GetPoint(i) } end
	saved[frame] = points
end

-- re-applies the original anchors, with top anchors moved down by `offset`
-- (top anchors relative to `except` move with it on their own and are left alone)
local function Shift(frame, offset, except)
	local points = saved[frame]
	if not points or #points == 0 then return end
	frame:ClearAllPoints()
	for _, p in ipairs(points) do
		local point, relativeTo, relativePoint, x, y = p[1], p[2], p[3], p[4], p[5]
		if point:find("TOP") and (not except or relativeTo ~= except) then y = (y or 0) - offset end
		frame:SetPoint(point, relativeTo, relativePoint, x, y)
	end
end

local function MoveBlizzardList(offset)
	if not list then return end
	Shift(list.ScrollBox, offset)
	Shift(list.ScrollBar, offset, list.ScrollBox)
end

--------------------------------------------------------------------------------
-- Our section
--------------------------------------------------------------------------------

--------------------------------------------------------------------------------
-- The invite button on a card, like Blizzard's (its shared action button and icons)
--------------------------------------------------------------------------------

local INVITE_ATLAS = { [true] = "friends-icon-friendsAvailable", [false] = "friends-icon-friendsAvailable-dis" }
local IN_GROUP_ATLAS = { [true] = "friends-icon-friendsInGroup", [false] = "friends-icon-friendsInGroup-dis" }

local function ShowPartyTooltip(button)
	GameTooltip:SetOwner(button, "ANCHOR_RIGHT")
	GameTooltip:AddLine(L["Invite to group"], 1, 1, 1)
	if button.why then GameTooltip:AddLine(button.why, 1, 0.25, 0.25, true) end
	GameTooltip:Show()
end

local function MakePartyButton(row)
	-- Blizzard's own action button (the square with the icon); a plain look-alike if it's not there
	local ok, button = pcall(CreateFrame, "Button", nil, row, "SocialCardActionButtonTemplate")
	if ok and button then
		button.ShowTooltip = ShowPartyTooltip   -- its OnEnter calls this; its OnLeave hides the tooltip
	else
		button = CreateFrame("Button", nil, row)
		button:SetSize(34, 34)
		pcall(button.SetNormalAtlas, button, "common-button-tertiary-square-normal")
		pcall(button.SetPushedAtlas, button, "common-button-tertiary-square-pressed")
		pcall(button.SetHighlightAtlas, button, "common-button-tertiary-square-normal", "ADD")
		button.ActionIcon = button:CreateTexture(nil, "OVERLAY")
		button.ActionIcon:SetPoint("CENTER")
		button:SetScript("OnEnter", ShowPartyTooltip)
		button:SetScript("OnLeave", function() GameTooltip:Hide() end)
	end
	button:SetPoint("RIGHT", row, "RIGHT", -4, 0)
	button:SetMotionScriptsWhileDisabled(true)   -- the tooltip says why it's disabled
	button:SetScript("OnClick", function(self)
		if self.key then ns.Actions.Invite(self.key) end
	end)
	return button
end

-- enabled only when the friend can be invited right now; the tooltip says why not
local function UpdatePartyButton(button, key)
	local ok, why, reason = ns.Actions.CanInvite(key)
	button.key, button.why = key, why
	button:SetEnabled(ok and true or false)
	local atlas = (reason == "ingroup" and IN_GROUP_ATLAS or INVITE_ATLAS)[ok and true or false]
	if button.ActionIcon then pcall(button.ActionIcon.SetAtlas, button.ActionIcon, atlas, true) end
	if GameTooltip:IsOwned(button) then ShowPartyTooltip(button) end
end

-- The status dot exactly as on Blizzard's cards (SocialCardPresenceHolderTemplate): 19x19, centred
-- on the card's top-left corner at (3, -4), grown with the game's text size, weighted 0.6.
local DOT_SIZE, DOT_X, DOT_Y, DOT_WEIGHT = 19, 3, -4, 0.6

local function TextScaleWeighted()
	local manager = _G.TextSizeManager
	local ok, scale = pcall(function() return manager and manager:GetScale() end)
	scale = ok and tonumber(scale) or 1
	return 1 + (scale - 1) * DOT_WEIGHT
end

local function LayoutPresence(row)
	-- (its own frame stays just above the card, whatever level the card gets)
	if row.PresenceHolder then row.PresenceHolder:SetFrameLevel(row:GetFrameLevel() + 1) end
	local w = TextScaleWeighted()
	if row.dotScale == w then return end
	row.dotScale = w
	row.Presence:SetSize(DOT_SIZE * w, DOT_SIZE * w)
	row.Presence:ClearAllPoints()
	row.Presence:SetPoint("CENTER", row, "TOPLEFT", DOT_X * w, DOT_Y * w)
end

local selectedKey   -- the card clicked last (like Blizzard's cards: one selected; click again to clear)

local function ShowSelection(row)
	row.SelectedTexture:SetShown(row.key ~= nil and row.key == selectedKey)
end

local function SetSelectedKey(key)
	selectedKey = key
	for _, row in ipairs(rows) do
		if row.SelectedTexture then ShowSelection(row) end
	end
end

-- Blizzard's selection is never touched from here: clearing it from addon code left its
-- `selections` tainted, and its list then read them on every refresh, so C_BattleNet.SearchFriends
-- was forbidden (Battle.net friends gone from the Social window) and its menu's Whisper tainted the
-- chat, until /reload (1.4.1; the taint log doesn't show table fields: issecurevariable did).
-- Selecting one of Blizzard's still clears ours (the post-hook on its ToggleSelect).

local function InitRow(row, elementData)
	local key = elementData and elementData.key
	row.key = key
	local f = key and Data.Get(key)
	if not f then return end
	if not row.oflSetUp then
		row.oflSetUp = true
		row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
		-- Blizzard's selected card look
		-- the status dot in a frame of its own over the card, like Blizzard's: the card's hover highlight
		-- doesn't wash it out
		row.PresenceHolder = CreateFrame("Frame", nil, row)
		row.PresenceHolder:SetAllPoints()
		row.PresenceHolder:SetFrameLevel(row:GetFrameLevel() + 1)
		row.Presence:SetParent(row.PresenceHolder)
		row.SelectedTexture = row:CreateTexture(nil, "ARTWORK", nil, -1)
		row.SelectedTexture:SetAllPoints()
		row.SelectedTexture:SetAtlas("friends-card-selected")
		row.SelectedTexture:SetBlendMode("ADD")
		-- a click selects; double-click to whisper: the first click also arms a link over the card
		-- (UI.ArmWhisper: the chat stays clean)
		row:SetScript("OnClick", function(self, button)
			if button == "RightButton" then
				UI.OpenFriendMenu(self)
				return
			end
			SetSelectedKey((selectedKey ~= self.key) and self.key or nil)
			self.armed = UI.ArmWhisper(self, UI.WhisperLinkTarget(self.key))
		end)
		row:SetScript("OnDoubleClick", function(self)
			-- (only when the link couldn't be armed: the "click the name" line in chat)
			if not self.armed then ns.Actions.Whisper(self.key) end
		end)
		-- (highlight and tooltip: UI.HoverTracker, set up with the section)
		row.PartyButton = MakePartyButton(row)
	end
	ShowSelection(row)
	UpdatePartyButton(row.PartyButton, key)
	local online = Data.status[key] == "online"
	row.Background:SetAtlas(online and "friends-card-default" or "friends-card-disabled", false)
	row.Presence:SetAtlas(online and "friends-status-online" or "friends-status-offline", false)
	LayoutPresence(row)
	row.FriendName:SetText(UI.NameText(key, f))
	local details = ns.db.settings.showDetails
	row.Info:SetShown(details)
	if details then row.Info:SetText(UI.InfoLine(key, f)) end
	row.NoteIcon:SetShown(f.note ~= nil)
end

-- what's typed in the Social window's search box (lowercase), or ""
local function SearchText()
	local bar = list and list.FilterBar and list.FilterBar.SearchBar
	local text = bar and bar.GetText and Safe.Call(bar.GetText, bar)
	return type(text) == "string" and text:lower() or ""
end

-- the friends to show (online first, filtered by the search box; minus those a Battle.net friend
-- is playing, with that option; minus offline ones, if hidden), how many are online, and how many
-- match in all (offline included: the header's "3/6")
function SocialList.Keys(search)
	local keys, online, total = {}, 0, 0
	local hideBNet = ns.db.settings.hideBNetDuplicates and ns.BattleNet
	local showOffline = ns.db.settings.showOffline ~= false
	for _, key in ipairs(Data.Sorted()) do
		if (search == "" or key:lower():find(search, 1, true)) and not (hideBNet and ns.BattleNet.Get(key)) then
			total = total + 1
			local isOnline = Data.status[key] == "online"
			if isOnline then online = online + 1 end
			if isOnline or showOffline then keys[#keys + 1] = key end
		end
	end
	return keys, online, total
end

-- the section's height for n friends (header only when collapsed); 0 with nothing to show, unless
-- keepHeader (an empty list keeps its header, for the "+")
function SocialList.SectionHeight(n, collapsed, keepHeader)
	if n == 0 and not keepHeader then return 0 end
	local rows = collapsed and 0 or math.min(n, MaxRows())
	-- header gap + the cards with the spacing between them (none after the last one)
	local body = rows > 0 and (HEADER_GAP + rows * (ROW_HEIGHT + ROW_SPACING) - ROW_SPACING) or 0
	return PAD_TOP + HEADER_HEIGHT + body + (rows > 0 and END_GAP or COLLAPSED_END_GAP)
end

-- the title's colour, like Blizzard's group headers: grey, white with the mouse on it.
-- over: nil = whether the mouse is on it now
local function ColourTitle(h, over)
	if over == nil then over = h:IsMouseOver() end
	if h.CheckHighlightTitle and pcall(h.CheckHighlightTitle, h, over and true or false) then return end
	local c = over and HIGHLIGHT_FONT_COLOR or DISABLED_FONT_COLOR
	if c and h.ButtonText then h.ButtonText:SetTextColor(c:GetRGB()) end
end

local function SetCollapseIcon(collapsed)
	local button = header.CollapseButton
	local icon = button and button.Icon
	local atlas = collapsed and "common-button-list-plus" or "common-button-list-minus"
	if icon then pcall(icon.SetAtlas, icon, atlas, true) end
	if button and button.SetHighlightAtlas then pcall(button.SetHighlightAtlas, button, atlas) end
	if header.Fallback then header.Fallback:SetText(collapsed and "+" or "-") end
end

-- two scrolls: redraws our section and moves Blizzard's list to fit
local function LayoutTwoScrolls()
	if not SocialList.Enabled() then
		section:Hide()
		MoveBlizzardList(0)
		return
	end
	local search = SearchText()
	local keys, online, total = SocialList.Keys(search)
	local collapsed = ns.db.settings.socialCollapsed and true or false
	-- (an empty list keeps its header, for the "+"; a search with no match hides it)
	local height = SocialList.SectionHeight(#keys, collapsed, search == "" or total > 0)
	if height == 0 then
		section:Hide()
		MoveBlizzardList(0)
		return
	end

	local text = L["Old Friends List %d/%d"]:format(online, total)
	if header.SetText then header:SetText(text) end
	if header.ButtonText then header.ButtonText:SetText(text) end
	ColourTitle(header)
	SetCollapseIcon(collapsed)
	UI.UpdateStale(header.Stale)

	local rows = collapsed and 0 or math.min(#keys, MaxRows())
	local scrolls = rows > 0 and #keys > MaxRows()
	scrollBox:SetShown(rows > 0)
	scrollBar:SetShown(scrolls)
	-- full width like Blizzard's cards (our scroll bar sits to their right, like Blizzard's)
	scrollBox:ClearAllPoints()
	-- (the list has an inner margin so the status dots, which sit on the cards' corner, aren't clipped)
	scrollBox:SetPoint("TOPLEFT", header, "BOTTOMLEFT", -DOT_MARGIN, DOT_MARGIN - HEADER_GAP)
	scrollBox:SetPoint("TOPRIGHT", header, "BOTTOMRIGHT", 0, DOT_MARGIN - HEADER_GAP)
	if rows > 0 then
		scrollBox:SetHeight(DOT_MARGIN + rows * (ROW_HEIGHT + ROW_SPACING))
		local items = {}
		for _, key in ipairs(keys) do items[#items + 1] = { key = key } end
		scrollBox:SetDataProvider(CreateDataProvider(items), ScrollBoxConstants and ScrollBoxConstants.RetainScrollPosition)
	end

	if section.copyWidth then
		local width = list.ScrollBox:GetWidth()
		if width and width > 0 then section:SetWidth(width) end
	end
	section:SetHeight(height)
	section:Show()
	MoveBlizzardList(height)
end

--------------------------------------------------------------------------------
-- One scroll: Blizzard's list inside our scroll box, as tall as its content
--------------------------------------------------------------------------------

-- the height of everything in Blizzard's list (its view's total extent, padding included),
-- read as a plain field: calling its methods would run its code as ours
local function BlizzardExtent()
	local v = list.ScrollBox.view
	local extent = type(v) == "table" and Safe.Value(v.extent)
	if type(extent) ~= "number" or extent <= 1 then return nil end
	return math.ceil(extent)
end

-- Can't move or resize Blizzard's list right now? Only in combat, and only if the game protects it
-- (its friends list isn't, so it normally follows at once, even in combat).
local function Locked()
	if not Safe.InCombat() then return false end
	for _, frame in ipairs({ list.ScrollBox, list.ScrollBar }) do
		if frame then
			local ok, protected = pcall(frame.IsProtected, frame)
			if not ok or protected then return true end
		end
	end
	return false
end

local lastTop, lastExtent
-- Blizzard's list right under our group, as tall as its content; our scroll box follows
local function SyncHeights()
	if not engaged then return end
	if Locked() then pending = true return end
	local extent = BlizzardExtent() or math.ceil(viewport:GetHeight())
	-- Only our slot is moved and sized; Blizzard's list fills it (anchored once, in Engage).
	-- Sizing Blizzard's list directly made it rebuild its cards inside this (addon) code, so
	-- their data was tainted and its Whisper tainted the chat; following the slot, it resizes
	-- in the game's own layout pass instead (1.4.1).
	if lastTop ~= sectionHeight then
		slot:ClearAllPoints()
		slot:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -sectionHeight)
		slot:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, -sectionHeight)
		lastTop = sectionHeight
	end
	if lastExtent ~= extent then
		slot:SetHeight(extent)
		lastExtent = extent
	end
	content:SetHeight(sectionHeight + extent)
	viewport:FullUpdate(ScrollBoxConstants and ScrollBoxConstants.UpdateImmediately)
end

-- Blizzard's list changed (friends, a group collapsed, search): its height follows, a moment later
local syncQueued
local function SyncSoon()
	if not engaged or syncQueued then return end
	syncQueued = true
	C_Timer.After(0, function()
		syncQueued = nil
		local ok, err = pcall(SyncHeights)
		if not ok then ns.QuietError("social section", err) end
	end)
end

-- moves Blizzard's list into our scroll box (and its scroll bar out of sight)
local function Engage()
	if engaged then return true end
	if Locked() then pending = true return false end
	local box, bar = list.ScrollBox, list.ScrollBar
	original.boxParent, original.boxLevel = box:GetParent(), box:GetFrameLevel()
	original.boxWheel = box:IsMouseWheelEnabled()
	if bar then original.barParent, original.barLevel = bar:GetParent(), bar:GetFrameLevel() end
	box:SetParent(content)
	box:EnableMouseWheel(false)   -- the wheel goes to our scroll box, which scrolls both
	box:ClearAllPoints()
	box:SetPoint("TOPLEFT", slot, "TOPLEFT")
	box:SetPoint("BOTTOMRIGHT", slot, "BOTTOMRIGHT")
	if bar then bar:SetParent(holder) end
	lastTop, lastExtent = nil, nil
	viewport:Show()
	viewportBar:Show()
	engaged = true
	return true
end

-- puts Blizzard's list and scroll bar back exactly as they were
local function Disengage()
	if not engaged then
		if viewport then viewport:Hide() viewportBar:Hide() end
		return
	end
	if Locked() then pending = true return end
	local box, bar = list.ScrollBox, list.ScrollBar
	box:SetParent(original.boxParent or list)
	if original.boxLevel then box:SetFrameLevel(original.boxLevel) end
	box:EnableMouseWheel(original.boxWheel ~= false)
	Shift(box, 0)
	if bar then
		bar:SetParent(original.barParent or list)
		if original.barLevel then bar:SetFrameLevel(original.barLevel) end
		Shift(bar, 0, box)
	end
	viewport:Hide()
	viewportBar:Hide()
	engaged = false
end

-- our cards, one under the other below the header (the same places the scroll list gave them)
local function LayoutRows(keys, collapsed)
	local shown = collapsed and 0 or #keys
	for i = 1, shown do
		local row = rows[i]
		if not row then
			row = CreateFrame("Button", nil, section, ROW_TEMPLATE)
			rows[i] = row
		end
		local y = -(HEADER_GAP + (i - 1) * (ROW_HEIGHT + ROW_SPACING))
		row:ClearAllPoints()
		row:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, y)
		row:SetPoint("TOPRIGHT", header, "BOTTOMRIGHT", 0, y)
		row:SetHeight(ROW_HEIGHT)
		InitRow(row, { key = keys[i] })
		row:Show()
	end
	for i = shown + 1, #rows do rows[i]:Hide() end
end

local function LayoutSingleScroll()
	if not SocialList.Enabled() then
		Disengage()
		return
	end
	local search = SearchText()
	local keys, online, total = SocialList.Keys(search)
	local collapsed = ns.db.settings.socialCollapsed and true or false
	-- (an empty list keeps its header, for the "+"; a search with no match hides it)
	sectionHeight = SocialList.SectionHeight(#keys, collapsed, search == "" or total > 0)
	if not Engage() then return end
	if sectionHeight > 0 then
		local text = L["Old Friends List %d/%d"]:format(online, total)
		if header.SetText then header:SetText(text) end
		if header.ButtonText then header.ButtonText:SetText(text) end
		ColourTitle(header)
		SetCollapseIcon(collapsed)
		UI.UpdateStale(header.Stale)
		LayoutRows(keys, collapsed)
		section:SetHeight(sectionHeight)
		section:Show()
	else
		section:Hide()
	end
	SyncHeights()
end

--------------------------------------------------------------------------------
-- Controller layout (NATIVE_NAV): two scrolls, but our cards are plain buttons in a native
-- ScrollFrame. The controller's cursor moves through it with engine calls only, reading nothing we
-- wrote, so it stays clean and reaches our cards (through a ScrollBox it read our Lua state).
--------------------------------------------------------------------------------

local NATIVE_NAV = true
local navScroll, navContent    -- controller layout: the native scroll frame and what it scrolls

local function LayoutControllerList()
	if not SocialList.Enabled() then
		section:Hide()
		MoveBlizzardList(0)
		return
	end
	local search = SearchText()
	local keys, online, total = SocialList.Keys(search)
	local collapsed = ns.db.settings.socialCollapsed and true or false
	local height = SocialList.SectionHeight(#keys, collapsed, search == "" or total > 0)
	if height == 0 then
		section:Hide()
		MoveBlizzardList(0)
		return
	end

	local text = L["Old Friends List %d/%d"]:format(online, total)
	if header.SetText then header:SetText(text) end
	if header.ButtonText then header.ButtonText:SetText(text) end
	ColourTitle(header)
	SetCollapseIcon(collapsed)
	UI.UpdateStale(header.Stale)

	local shown = collapsed and 0 or #keys
	local visible = math.min(shown, TWO_SCROLL_ROWS)
	local step = ROW_HEIGHT + ROW_SPACING
	navScroll:SetShown(visible > 0)
	if visible > 0 then
		navScroll:SetHeight(DOT_MARGIN + visible * step)
		local width = navScroll:GetWidth()
		if width and width > 0 then navContent:SetWidth(width) end
		navContent:SetHeight(DOT_MARGIN + shown * step)
	end
	for i = 1, shown do
		local row = rows[i]
		if not row then
			row = CreateFrame("Button", nil, navContent, ROW_TEMPLATE)
			rows[i] = row
		end
		local y = -(DOT_MARGIN + (i - 1) * step)
		row:ClearAllPoints()
		row:SetPoint("TOPLEFT", navContent, "TOPLEFT", DOT_MARGIN, y)
		row:SetPoint("TOPRIGHT", navContent, "TOPRIGHT", 0, y)
		row:SetHeight(ROW_HEIGHT)
		InitRow(row, { key = keys[i] })
		row:Show()
	end
	for i = shown + 1, #rows do rows[i]:Hide() end
	-- (fewer friends than before: don't stay scrolled past the end)
	local range = navScroll:GetVerticalScrollRange() or 0
	if navScroll:GetVerticalScroll() > range then navScroll:SetVerticalScroll(range) end

	if section.copyWidth then
		local width = list.ScrollBox:GetWidth()
		if width and width > 0 then section:SetWidth(width) end
	end
	section:SetHeight(height)
	section:Show()
	MoveBlizzardList(height)
end

-- The controller interface was turned on after the one-scroll layout was built: Blizzard's list
-- goes back where it was, and our group hides until a /reload builds the controller's layout.
local controllerSaid
local function ControllerWaits()
	return single and ns.GamepadUI() or false
end

-- redraws our group and fits Blizzard's list around it
function SocialList.Layout()
	if not (installed and section) then return end
	ns.ApplyControllerHiding()
	if ControllerWaits() then
		Disengage()   -- (nothing if it's already out; in a fight, again when it ends)
		section:Hide()
		if SocialList.Enabled() and not controllerSaid then
			controllerSaid = true
			ns.Print(L["Controller mode: type /reload to see Old Friends List in the Social window."])
		end
		return
	end
	if single then LayoutSingleScroll()
	elseif navScroll then LayoutControllerList()
	else LayoutTwoScrolls() end
end
ns.Listen("CONTROLLER_CHANGED", function() SocialList.Refresh() end)

-- our data changed, or the mode was flipped
local layoutQueued
function SocialList.Refresh()
	if not installed or layoutQueued then return end
	layoutQueued = true
	C_Timer.After(0.1, function()
		layoutQueued = nil
		local ok, err = pcall(SocialList.Layout)
		if not ok then ns.QuietError("social section", err) end
	end)
end

local function BuildHeader()
	-- Blizzard's list header look (visual template only), or a plain one if it's not there
	local ok, h = pcall(CreateFrame, "Button", nil, section, "ListHeaderVisualTemplate")
	if not ok or not h then
		h = CreateFrame("Button", nil, section)
		local bg = h:CreateTexture(nil, "BACKGROUND")
		bg:SetAllPoints()
		bg:SetColorTexture(0.25, 0.18, 0.08, 0.9)
		local label = h:CreateFontString(nil, "ARTWORK", "GameFontNormal")
		label:SetPoint("LEFT", 8, 0)
		h.ButtonText = label
		local sign = h:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
		sign:SetPoint("RIGHT", -10, 0)
		h.Fallback = sign
	end
	h:SetHeight(HEADER_HEIGHT)
	h:SetPoint("TOPLEFT", section, "TOPLEFT", PAD_LEFT, -PAD_TOP)
	h:SetPoint("TOPRIGHT", section, "TOPRIGHT", -PAD_RIGHT, -PAD_TOP)

	-- "+": add a character. Quiet until the mouse is on it; its own button, so it doesn't collapse the group.
	local add = CreateFrame("Button", nil, h)
	add:SetSize(18, 18)
	if h.CollapseButton then
		add:SetPoint("RIGHT", h.CollapseButton, "LEFT", -6, 0)
	elseif h.Fallback then
		add:SetPoint("RIGHT", h.Fallback, "LEFT", -6, 0)
	else
		add:SetPoint("RIGHT", h, "RIGHT", -30, 0)
	end
	local icon = add:CreateTexture(nil, "ARTWORK")
	icon:SetAllPoints()
	icon:SetTexture(ns.ICON)   -- our own round icon (the minimap's): same art as the window's portrait, cut for small sizes
	icon:SetDesaturated(true)
	add:SetAlpha(0.5)
	add:SetScript("OnEnter", function(self)
		self:SetAlpha(1)
		icon:SetDesaturated(false)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:AddLine(L["Add a character"])
		GameTooltip:AddLine(L["Add a character to Old Friends List"], 1, 1, 1, true)
		GameTooltip:Show()
	end)
	add:SetScript("OnLeave", function(self)
		self:SetAlpha(0.5)
		icon:SetDesaturated(true)
		GameTooltip:Hide()
	end)
	add:SetScript("OnClick", function() ns.Actions.AddPrompt() end)
	h.AddButton = add
	-- statuses may be out of date (in a dungeon...): the separate window's clock, left of the "+"
	h.Stale = UI.CreateStaleIcon(h, 16)
	h.Stale:SetPoint("RIGHT", add, "LEFT", -6, 0)
	-- right-click: a small menu to the options; left-click collapses or opens the group
	h:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	h:SetScript("OnClick", function(self, mouse)
		if mouse == "RightButton" then
			local function Open()
				if not (ns.Options and ns.Options.Open()) then ns.Print(L["The options panel isn't available; type /ofl help."]) end
			end
			if MenuUtil and MenuUtil.CreateContextMenu then
				MenuUtil.CreateContextMenu(self, function(_, root)
					root:CreateTitle(ns.NAME)
					root:CreateButton(ns.G("SETTINGS", "Settings"), Open)
				end)
			else
				Open()
			end
			return
		end
		ns.db.settings.socialCollapsed = not ns.db.settings.socialCollapsed
		if PlaySound and SOUNDKIT and SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON then
			PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		end
		SocialList.Layout()
	end)
	h:HookScript("OnEnter", function(self) ColourTitle(self, true) end)
	h:HookScript("OnLeave", function(self) ColourTitle(self, false) end)
	ColourTitle(h, false)
	return h
end

-- where Blizzard puts its scroll bar next to its list (BAR_X, BAR_TOP, BAR_BOTTOM), from its anchors
local function ReadBlizzardBar()
	for _, p in ipairs(saved[list.ScrollBar] or {}) do
		local point, relativeTo, relativePoint, x, y = p[1], p[2], p[3], p[4], p[5]
		if relativeTo == list.ScrollBox and point == "TOPLEFT" and relativePoint == "TOPRIGHT" then
			BAR_X, BAR_TOP = x or 0, y or 0
		elseif relativeTo == list.ScrollBox and point == "BOTTOMLEFT" and relativePoint == "BOTTOMRIGHT" then
			BAR_BOTTOM = y or 0
		end
	end
end

-- one scroll: our scroll box where Blizzard's list was, with our group at the top of what it scrolls
local function BuildSingleScroll()
	viewport = CreateFrame("Frame", nil, list, "WowScrollBox")
	for _, p in ipairs(saved[list.ScrollBox]) do viewport:SetPoint(p[1], p[2], p[3], p[4], p[5]) end
	viewport:SetFrameLevel(list.ScrollBox:GetFrameLevel())
	viewport:EnableMouseWheel(true)

	-- the one thing it scrolls: our group, then Blizzard's list (moved in by Engage)
	content = CreateFrame("Frame", nil, viewport)
	content.scrollable = true
	content:SetHeight(1)
	-- where Blizzard's list sits, under our group (SyncHeights moves and sizes it)
	slot = CreateFrame("Frame", nil, content)
	slot:SetPoint("TOPLEFT", content, "TOPLEFT")
	slot:SetPoint("TOPRIGHT", content, "TOPRIGHT")
	slot:SetHeight(1)

	section = CreateFrame("Frame", nil, content)
	section:SetPoint("TOPLEFT")
	section:SetPoint("TOPRIGHT")
	header = BuildHeader()
	-- one lit card at a time (UI.HoverTracker), checked 20 times a second while the section shows
	UI.PollWhileShown(section, UI.HOVER_EVERY, UI.HoverTracker(viewport, function(fn) for _, row in ipairs(rows) do fn(row) end end,
		UI.ShowFriendTooltip))

	-- the one scroll bar, exactly where Blizzard's own is (same offsets from the same place)
	viewportBar = CreateFrame("EventFrame", nil, list, "MinimalScrollBar")
	viewportBar:SetPoint("TOPLEFT", viewport, "TOPRIGHT", BAR_X, BAR_TOP)
	viewportBar:SetPoint("BOTTOMLEFT", viewport, "BOTTOMRIGHT", BAR_X, BAR_BOTTOM)

	local linear = CreateScrollBoxLinearView()
	if linear.SetPanExtent then linear:SetPanExtent(PAN_EXTENT) end
	ScrollUtil.InitScrollBoxWithScrollBar(viewport, viewportBar, linear)

	-- Blizzard's own scroll bar waits here, out of sight, while its list is in ours
	holder = CreateFrame("Frame", nil, list)
	holder:Hide()

	viewport:Hide()
	viewportBar:Hide()
	section:Hide()

	-- Blizzard's list changed (friends, a group collapsed, search): its height follows.
	-- (secure post-hooks: they run after Blizzard's code and don't change it)
	if type(list.ScrollBox.FullUpdateInternal) == "function" then
		hooksecurefunc(list.ScrollBox, "FullUpdateInternal", SyncSoon)
	end
	if type(list.Refresh) == "function" then hooksecurefunc(list, "Refresh", SyncSoon) end
end

-- two scrolls: our group (with its own scroll list) at the top, Blizzard's list moved down
local function BuildTwoScrolls()
	section = CreateFrame("Frame", nil, list)
	section:SetFrameLevel(list.ScrollBox:GetFrameLevel() + 1)

	-- the section takes the place where Blizzard's list starts (its top anchors)
	local topAnchors = 0
	for _, p in ipairs(saved[list.ScrollBox]) do
		if p[1]:find("TOP") then
			section:SetPoint(p[1], p[2], p[3], p[4], p[5])
			topAnchors = topAnchors + 1
		end
	end
	section.copyWidth = topAnchors < 2

	header = BuildHeader()

	scrollBox = CreateFrame("Frame", nil, section, "WowScrollBoxList")
	scrollBox:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -2)
	scrollBox:SetPoint("TOPRIGHT", header, "BOTTOMRIGHT", 0, -2)

	-- the scroll bar in Blizzard's scroll bar column: the section has the width and top of Blizzard's
	-- list, so the same offsets put it where Blizzard's own would be
	scrollBar = CreateFrame("EventFrame", nil, section, "MinimalScrollBar")
	scrollBar:SetPoint("TOPLEFT", section, "TOPRIGHT", BAR_X, BAR_TOP)
	scrollBar:SetPoint("BOTTOMLEFT", scrollBox, "BOTTOMRIGHT", BAR_X + PAD_RIGHT, BAR_BOTTOM)

	view = CreateScrollBoxListLinearView()
	view:SetElementExtent(ROW_HEIGHT)
	if view.SetPadding then view:SetPadding(DOT_MARGIN, 0, DOT_MARGIN, 0, ROW_SPACING) end
	view:SetElementInitializer(ROW_TEMPLATE, InitRow)
	ScrollUtil.InitScrollBoxListWithScrollBar(scrollBox, scrollBar, view)
	UI.PollWhileShown(section, UI.HOVER_EVERY, UI.HoverTracker(scrollBox, function(fn) scrollBox:ForEachFrame(fn) end,
		UI.ShowFriendTooltip))

	section:Hide()
end

-- the controller layout (NATIVE_NAV): like two scrolls, our cards in a native scroll frame
local function BuildControllerList()
	section = CreateFrame("Frame", nil, list)
	section:SetFrameLevel(list.ScrollBox:GetFrameLevel() + 1)
	local topAnchors = 0
	for _, p in ipairs(saved[list.ScrollBox]) do
		if p[1]:find("TOP") then
			section:SetPoint(p[1], p[2], p[3], p[4], p[5])
			topAnchors = topAnchors + 1
		end
	end
	section.copyWidth = topAnchors < 2

	header = BuildHeader()

	-- (an inner margin so the status dots, which sit on the cards' corner, aren't clipped)
	navScroll = CreateFrame("ScrollFrame", nil, section)
	navScroll:SetPoint("TOPLEFT", header, "BOTTOMLEFT", -DOT_MARGIN, DOT_MARGIN - HEADER_GAP)
	navScroll:SetPoint("TOPRIGHT", header, "BOTTOMRIGHT", 0, DOT_MARGIN - HEADER_GAP)
	navScroll:SetHeight(1)
	navContent = CreateFrame("Frame", nil, navScroll)
	navContent:SetSize(1, 1)
	navScroll:SetScrollChild(navContent)
	-- (the cards take the scroll frame's width, also when it only gets one after the first layout)
	navScroll:SetScript("OnSizeChanged", function(_, width)
		if width and width > 0 then navContent:SetWidth(width) end
	end)
	-- the mouse wheel, one card at a time
	navScroll:EnableMouseWheel(true)
	navScroll:SetScript("OnMouseWheel", function(self, delta)
		local range = self:GetVerticalScrollRange() or 0
		local y = math.max(0, math.min(range, self:GetVerticalScroll() - delta * (ROW_HEIGHT + ROW_SPACING)))
		self:SetVerticalScroll(y)
	end)
	UI.PollWhileShown(section, UI.HOVER_EVERY, UI.HoverTracker(navScroll, function(fn) for _, row in ipairs(rows) do fn(row) end end,
		UI.ShowFriendTooltip))

	section:Hide()
end

-- is `frame` in the friends list (Blizzard's cards, ours)?
local function InFriendsList(frame)
	for _ = 1, 12 do
		if not frame then return false end
		if frame == list then return true end
		frame = frame.GetParent and frame:GetParent()
	end
	return false
end

-- The game sometimes keeps giving the mouse to a card of the friends list after the window closed
-- (seen with Blizzard's cards inside our scroll box): its tooltip then shows over the world, at the
-- spot where the card was. A tooltip whose owner there is out of sight goes at once.
local function DropHiddenOwnerTooltip(tip)
	local owner = tip:GetOwner()
	if not owner or (owner.IsForbidden and owner:IsForbidden()) or not owner.IsVisible then return end
	if not owner:IsVisible() and InFriendsList(owner) then tip:Hide() end
end

local function Install()
	if installed or failed then return end
	local social = _G["SocialUIFrame"]
	local friendsList = social and social.FriendsList
	if not (friendsList and friendsList.ScrollBox) then return end

	local ok, err = pcall(function()
		list = friendsList
		SaveAnchors(list.ScrollBox)
		SaveAnchors(list.ScrollBar)
		assert(#saved[list.ScrollBox] > 0, "the friends list has no anchors")
		ReadBlizzardBar()
		single = SINGLE_SCROLL and not ns.GamepadUI()
		if single then
			BuildSingleScroll()
		elseif NATIVE_NAV and ns.GamepadUI() then
			-- (the controller's cursor can reach our cards: see LayoutControllerList)
			BuildControllerList()
		else
			BuildTwoScrolls()
			-- (the controller's cursor skips our group: see `single`)
			ns.HideFromController(section)
		end
		-- redraw when the friends tab shows, and when the search text changes
		-- the window opening: our group is drawn at once (through Refresh it showed last time's state
		-- for 0.1 s). Changes while it's open go through Refresh, gathered.
		list:HookScript("OnShow", function()
			local ok, err = pcall(SocialList.Layout)
			if not ok then ns.QuietError("social section", err) end
		end)
		-- closing the window (or leaving the friends tab) clears our selection
		list:HookScript("OnHide", function()
			SetSelectedKey(nil)
			-- (closed with the mouse on a card: its tooltip goes too)
			if GameTooltip:IsShown() then DropHiddenOwnerTooltip(GameTooltip) end
		end)
		-- (secure post-hook on the tooltip's Show: one owner check, and only a hidden one is looked into)
		hooksecurefunc(GameTooltip, "Show", DropHiddenOwnerTooltip)
		-- a card of Blizzard's selected: ours isn't anymore (secure post-hook)
		local behavior = list.selectionBehavior
		if behavior and type(behavior.ToggleSelect) == "function" then
			hooksecurefunc(behavior, "ToggleSelect", function()
				if selectedKey and behavior:HasSelection() then SetSelectedKey(nil) end
			end)
		end
		local bar = list.FilterBar and list.FilterBar.SearchBar
		if bar and bar.HookScript then bar:HookScript("OnTextChanged", function() SocialList.Refresh() end) end
	end)

	if ok then
		installed = true
		ns.Debug("social section: installed")
		SocialList.Refresh()
	else
		failed = true
		ns.Debug("social section: not installed (%s)", tostring(err))
		if section then section:Hide() end
		if list then
			if engaged then pcall(Disengage) end
			pcall(MoveBlizzardList, 0)
		end
		if SocialList.Enabled() then
			ns.Print(L["Couldn't add your friends to the Social window; using the separate window."])
		end
	end
end
SocialList.Install = Install

-- our data changed: keep the open Social window in step
local function OnDataChanged()
	if SocialList.Enabled() and section and list and list:IsVisible() then SocialList.Refresh() end
end
ns.Listen("STATUS_CHANGED", OnDataChanged)
ns.Listen("FRIENDS_CHANGED", OnDataChanged)
-- Battle.net friends came, went or changed character (the "hide duplicates" option)
ns.Listen("BNET_CHANGED", OnDataChanged)
-- checks paused or back (a dungeon...): the clock on the header
ns.Listen("PAUSE_CHANGED", OnDataChanged)
-- the invite buttons depend on your group (who's in it, who leads it)
ns.On("GROUP_ROSTER_UPDATE", OnDataChanged)
ns.On("PARTY_LEADER_CHANGED", OnDataChanged)
-- the game's text size changed (Options, Accessibility): the status dots follow, like Blizzard's
if EventRegistry and EventRegistry.RegisterCallback then
	pcall(EventRegistry.RegisterCallback, EventRegistry, "TextSizeManager.OnTextScaleUpdated", OnDataChanged, SocialList)
end

-- one scroll: what had to wait for the end of combat (moving or resizing Blizzard's list)
ns.On("PLAYER_REGEN_ENABLED", function()
	if pending then
		pending = nil
		SocialList.Refresh()
	end
end)

ns.Listen("LOGIN", function()
	Install()
	-- the Social window may only be created the first time it opens
	if ToggleFriendsFrame then hooksecurefunc("ToggleFriendsFrame", Install) end
end)
ns.On("ADDON_LOADED", function() Install() end)

-- for /ofl diag
function SocialList.Info()
	local state = installed and "installed" or failed and "failed" or "waiting for the Social window"
	local layout
	if single == nil then
		layout = "layout not chosen yet"
	elseif single then
		layout = ("one scroll (Blizzard's list inside: %s, its height %s)"):format(
			tostring(engaged and true or false), tostring(list and list.ScrollBox and BlizzardExtent()))
		if ControllerWaits() then layout = layout .. ", hidden until /reload (controller)" end
	elseif navScroll then
		layout = "controller layout (native scroll, cards reachable by the controller)"
	else
		layout = "two scrolls" .. (SINGLE_SCROLL and " (built for the controller, kept out of its cursor)" or "")
	end
	return ("section %s, shown %s, %s"):format(state, tostring(section and section:IsShown() or false), layout)
end
