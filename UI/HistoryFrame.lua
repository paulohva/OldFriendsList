--------------------------------------------------------------------------------
-- Chat history window (1.4.0): one friend's whispers with this character (History.lua), in the
-- chat's own words (CHAT_WHISPER_GET / CHAT_WHISPER_INFORM_GET) and colours, oldest at the top.
-- Links are off: a link clicked in an addon's frame runs as addon code (a player link would
-- open the whisper from our code and taint the chat, see Actions.Whisper).
--------------------------------------------------------------------------------

local _, ns = ...
local L, G, UI = ns.L, ns.G, ns.UI

local frame, messages, emptyText, clearButton
local shownKey

local GREY = "|cff808080"

local function Colour(chatType, fallback)
	local info = ChatTypeInfo and ChatTypeInfo[chatType]
	if info and info.r then return info.r, info.g, info.b end
	return unpack(fallback)
end

-- "%s whispers: " / "To %s: " with the name in brackets, as the chat shows it (not a link)
local function Prefix(out, name)
	local fmt = out and G("CHAT_WHISPER_INFORM_GET", "To %s: ") or G("CHAT_WHISPER_GET", "%s whispers: ")
	local text = fmt:format("[" .. name .. "]")
	if not text:find("%s$") then text = text .. " " end
	return text
end

-- the window's lines for `list` (History.Get): { text, r, g, b }, with a date line when the day changes
function UI.HistoryLines(name, list)
	local lines, day = {}, nil
	for _, e in ipairs(list) do
		local d = date("%d/%m/%Y", e.t)
		if d ~= day then
			day = d
			lines[#lines + 1] = { GREY .. "-- " .. d .. " --|r", 1, 1, 1 }
		end
		local r, g, b
		if e.o then
			r, g, b = Colour("WHISPER_INFORM", { 1, 0.5, 1 })
		else
			r, g, b = Colour("WHISPER", { 1, 0.5, 1 })
		end
		lines[#lines + 1] = { GREY .. date("[%H:%M]", e.t) .. "|r " .. Prefix(e.o, name) .. e.m, r, g, b }
	end
	return lines
end

local function Fill()
	if not (frame and shownKey) then return end
	local name = ns.Data.Display(shownKey)
	local list = ns.History.Get(shownKey)
	messages:Clear()
	for _, line in ipairs(UI.HistoryLines(name, list)) do
		messages:AddMessage(line[1], line[2], line[3], line[4])
	end
	messages:ScrollToBottom()
	local empty = #list == 0
	emptyText:SetText(empty and L["No whispers with %s yet."]:format(name) or "")
	emptyText:SetShown(empty)
	clearButton:SetEnabled(not empty)
end

local function SavePosition()
	local point, _, relPoint, x, y = frame:GetPoint(1)
	ns.db.settings.historyPosition = { point, relPoint, x, y }
end

local function Build()
	frame = CreateFrame("Frame", "OldFriendsListHistoryFrame", UIParent, "ButtonFrameTemplate")
	frame:SetSize(380, 420)
	frame:SetFrameStrata("MEDIUM")
	frame:SetToplevel(true)
	frame:SetClampedToScreen(true)
	frame:SetMovable(true)
	frame:EnableMouse(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", frame.StartMoving)
	frame:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() SavePosition() end)
	local pos = ns.db.settings.historyPosition
	if pos then
		frame:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4])
	else
		frame:SetPoint("CENTER", UIParent, "CENTER", 0, 40)
	end
	if frame.SetPortraitToAsset then pcall(frame.SetPortraitToAsset, frame, ns.PORTRAIT) end

	local inset = frame.Inset or frame
	messages = CreateFrame("ScrollingMessageFrame", nil, inset)
	messages:SetPoint("TOPLEFT", inset, "TOPLEFT", 8, -6)
	messages:SetPoint("BOTTOMRIGHT", inset, "BOTTOMRIGHT", -22, 6)
	messages:SetFontObject(ChatFontNormal or GameFontHighlight)
	messages:SetJustifyH("LEFT")
	messages:SetFading(false)
	messages:SetMaxLines(ns.History.MAX * 2 + 10)   -- (each whisper, and a date line per day)
	messages:SetHyperlinksEnabled(false)
	messages:SetIndentedWordWrap(true)
	messages:EnableMouseWheel(true)
	messages:SetScript("OnMouseWheel", function(self, delta)
		if IsShiftKeyDown() then
			if delta > 0 then self:ScrollToTop() else self:ScrollToBottom() end
		elseif delta > 0 then
			self:ScrollUp()
		else
			self:ScrollDown()
		end
	end)
	-- the scroll bar, as in the game's chat (when this client has the helper)
	if ScrollUtil and ScrollUtil.InitScrollingMessageFrameWithScrollBar then
		local ok, bar = pcall(CreateFrame, "EventFrame", nil, inset, "MinimalScrollBar")
		if ok and bar then
			bar:SetPoint("TOPLEFT", messages, "TOPRIGHT", 6, 0)
			bar:SetPoint("BOTTOMLEFT", messages, "BOTTOMRIGHT", 6, 0)
			if pcall(ScrollUtil.InitScrollingMessageFrameWithScrollBar, messages, bar) then
				ns.HideFromController(bar)
			else
				bar:Hide()
			end
		end
	end
	ns.HideFromController(messages)

	emptyText = inset:CreateFontString(nil, "ARTWORK", "GameFontDisable")
	emptyText:SetPoint("CENTER", inset, "CENTER", 0, 0)
	emptyText:SetWidth(300)

	clearButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	clearButton:SetSize(96, 22)
	clearButton:SetText(L["Clear"])
	clearButton:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -6, 4)
	clearButton:SetScript("OnClick", function()
		local key = shownKey
		if not key then return end
		UI.ShowDialog({
			text = L["Clear your chat history with %s?"]:format(ns.Data.Display(key)),
			accept = G("YES", "Yes"), cancel = G("NO", "No"),
			onAccept = function() ns.History.Clear(key) end,
		})
	end)

	tinsert(UISpecialFrames, "OldFriendsListHistoryFrame")
	frame:HookScript("OnHide", function() shownKey = nil end)
	frame:Hide()
end

-- opens the window on `key` (or switches to them when it's already open)
function UI.ShowHistory(key)
	if not (key and ns.db) then return end
	if not frame then Build() end
	shownKey = key
	local title = L["Chat with %s"]:format(ns.Data.Display(key))
	if frame.SetTitle then frame:SetTitle(title) elseif frame.TitleText then frame.TitleText:SetText(title) end
	frame:Show()
	frame:Raise()
	Fill()
end

function UI.HideHistory()
	if frame then frame:Hide() end
end

ns.Listen("HISTORY_CHANGED", function(key)
	if frame and frame:IsShown() and key == shownKey then Fill() end
end)
