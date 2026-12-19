--------------------------------------------------------------------------------
-- Notifications: the classic yellow "X has come online." line, plus a sound
--------------------------------------------------------------------------------

local _, ns = ...
local Data = ns.Data

local Notify = {}
ns.Notify = Notify

-- quiet until the first full check after login is done (that one prints a summary)
Notify.ready = false

local function SystemColor()
	local info = ChatTypeInfo and ChatTypeInfo.SYSTEM
	if info then return info.r, info.g, info.b end
	return 1, 1, 0
end

-- clickable [Name] like the game's own player links; `alt`: [Name (Alt)], to the alt
local function PlayerLink(key, alt)
	local display = Data.Display(key)
	local f = Data.Get(key)
	local c = f and Data.ClassColor(f.class)
	local text = display
	if c and c.WrapTextInColorCode then text = c:WrapTextInColorCode(display) end
	if alt then text = text .. " (" .. alt .. ")" end
	return ("|Hplayer:%s|h[%s]|h"):format(alt or key, text)
end
Notify.PlayerLink = PlayerLink

local function SystemLine(text)
	DEFAULT_CHAT_FRAME:AddMessage(text, SystemColor())
end

local function PlayOnlineSound()
	if not ns.db.settings.sound then return end
	local id = SOUNDKIT and (SOUNDKIT.UI_BNET_TOAST or SOUNDKIT.FRIEND_JOIN_GAME)
	if id then pcall(PlaySound, id, "Master") end
end

-- Blizzard's own string when it exists and takes exactly `count` %s, else nil
local function Blizzard(name, count)
	local s = _G[name]
	if type(s) ~= "string" then return nil end
	local _, n = s:gsub("%%s", "")
	local _, other = s:gsub("%%[^s%%]", "")
	if n == count and other == 0 then return s end
	return nil
end

--------------------------------------------------------------------------------
-- The game's own Battle.net lines (1.5.1). For a Battle.net friend logging in or out of their
-- account, the game prints "[Account] (Character) has come online." / "[Account] has gone offline."
-- (CHAT_MSG_BN_INLINE_TOAST_ALERT), in the chat windows that show Battle.net alerts. Then our line
-- would be a duplicate: it's left out. A character switch (the account stays online), a friend
-- offline on Battle.net, or those alerts off in the chat settings: the game says nothing, ours shows.
--------------------------------------------------------------------------------

local ANNOUNCE_WINDOW = 15   -- seconds: the game's line counts for ours this long
local WAIT = 1               -- seconds a line about a Battle.net friend waits for the game's line
local announced = {}         -- bnetAccountID -> { kind = "online" | "offline", at = GetTime() }
Notify.skipped = 0           -- our lines left out this session (for /ofl diag)

ns.On("CHAT_MSG_BN_INLINE_TOAST_ALERT", function(kind, ...)
	kind = ns.Safe.Value(kind)
	local id = ns.Safe.Value((select(12, ...)))   -- (the event's 13th argument)
	if id == nil or (kind ~= "FRIEND_ONLINE" and kind ~= "FRIEND_OFFLINE") then return end
	announced[id] = { kind = kind == "FRIEND_ONLINE" and "online" or "offline", at = GetTime() }
end)

-- does any chat window show the game's Battle.net alerts? (only reads its message groups)
function Notify.GameShowsBNetLines()
	for i = 1, NUM_CHAT_WINDOWS or 10 do
		local frame = _G["ChatFrame" .. i]
		if frame then
			local ok, has
			if frame.ContainsMessageGroup then
				ok, has = pcall(frame.ContainsMessageGroup, frame, "BN_INLINE_TOAST_ALERT")
			elseif ChatFrame_ContainsMessageGroup then
				ok, has = pcall(ChatFrame_ContainsMessageGroup, frame, "BN_INLINE_TOAST_ALERT")
			end
			if ok and has then return true end
		end
	end
	return false
end

-- did the game just print its own line for this Battle.net account?
function Notify.GameAnnounced(id, kind)
	local a = id ~= nil and announced[id]
	return a and a.kind == kind and GetTime() - a.at <= ANNOUNCE_WINDOW and Notify.GameShowsBNetLines() or false
end

-- `show()` our line, unless the game prints its own for that Battle.net account (`id`): its line
-- may come a moment after ours would, so ours waits for it
local function UnlessGameSaid(id, kind, show)
	if id == nil or not Notify.GameShowsBNetLines() then show() return end
	local function Decide()
		if Notify.GameAnnounced(id, kind) then
			Notify.skipped = Notify.skipped + 1
			ns.Debug("%s line left to the game's Battle.net alert", kind)
			return
		end
		show()
	end
	if Notify.GameAnnounced(id, kind) then Decide() return end
	C_Timer.After(WAIT, Decide)
end
Notify.UnlessGameSaid = UnlessGameSaid   -- (for tests)

-- the Battle.net account of the character a friend on the list is on (Alts.lua), or nil
local function AccountOf(key)
	local BattleNet = ns.BattleNet
	return BattleNet and BattleNet.AccountOf and BattleNet.AccountOf(ns.Alts and ns.Alts.onAlt[key] or key) or nil
end

-- the game's own "|Hplayer:%s|h[%s]|h has come online." (already in the client's language).
-- A friend in your guild, with the game's guild member alert on, already gets that line
-- and the game's sound: nothing from us then (there's no separate option for that sound).
-- On one of their shared characters (Alts.lua): [Friend (Alt)], the link to the alt (like the
-- game's Battle.net lines, with the character after the name).
local function OnAlt(key)
	return ns.Alts and ns.Alts.onAlt[key]
end

-- the character the line is about (the guild alert, if any, is about that one)
local function GuildAnnounces(key)
	local alt = OnAlt(key)
	return ns.Guild.Announces(key) or (alt and ns.Guild.Announces(alt)) or false
end

function Notify.Online(key)
	if not ns.db.settings.notifyOnline then return end
	if GuildAnnounces(key) then
		ns.Debug("%s: login left to the guild alert", key)
		return
	end
	local alt = OnAlt(key)
	local line
	local blizzard = Blizzard("ERR_FRIEND_ONLINE_SS", 2)
	if blizzard then
		local f = Data.Get(key)
		local c = f and Data.ClassColor(f.class)
		local display = Data.Display(key)
		if c and c.WrapTextInColorCode then display = c:WrapTextInColorCode(display) end
		if alt then display = display .. " (" .. alt .. ")" end
		line = blizzard:format(alt or key, display)
	else
		line = ns.L["%s has come online."]:format(PlayerLink(key, alt))
	end
	UnlessGameSaid(AccountOf(key), "online", function()
		SystemLine(line)
		PlayOnlineSound()
	end)
end

-- the game's own "%s has gone offline."
function Notify.Offline(key)
	if not ns.db.settings.notifyOffline then return end
	if GuildAnnounces(key) then
		ns.Debug("%s: offline line left to the guild alert", key)
		return
	end
	local blizzard = Blizzard("ERR_FRIEND_OFFLINE_S", 1)
	local line = (blizzard or ns.L["%s has gone offline."]):format(PlayerLink(key, OnAlt(key)))
	UnlessGameSaid(AccountOf(key), "offline", function() SystemLine(line) end)
end

--------------------------------------------------------------------------------
-- Battle.net friends not on the list: the same lines, with the BattleTag (no number) in
-- Battle.net blue after [Character]; only when BattleNet.ShouldNotify() says so
--------------------------------------------------------------------------------

local BNET_COLOR = "|cff82c5ff"

-- [Character] clickable, in class colour when that option is on
local function BNetLink(entry)
	local c = Data.ClassColor(entry.class)
	local text = entry.key
	if c and c.WrapTextInColorCode then text = c:WrapTextInColorCode(text) end
	return ("|Hplayer:%s|h[%s]|h"):format(entry.key, text)
end

local function BNetTag(entry)
	local tag = ns.BattleNet.ShortTag(entry)
	return tag and (BNET_COLOR .. tag .. "|r") or nil
end

local function BNetAllowed(entry, setting)
	if not (entry and ns.BattleNet.ShouldNotify() and ns.db.settings[setting]) then return false end
	if ns.Guild.Announces(entry.key) then
		ns.Debug("%s: left to the guild alert", entry.key)
		return false
	end
	return true
end

function Notify.BNetOnline(entry)
	if not BNetAllowed(entry, "notifyOnline") then return end
	local tag = BNetTag(entry)
	local line
	local blizzard = Blizzard("ERR_FRIEND_ONLINE_SS", 2)
	if blizzard then
		local c = Data.ClassColor(entry.class)
		local display = (c and c.WrapTextInColorCode) and c:WrapTextInColorCode(entry.key) or entry.key
		line = blizzard:format(entry.key, display)
		-- the tag goes right after the game's [Character] link, whatever the language
		if tag then line = line:gsub("(|h%[.-%]|h)", function(link) return link .. " " .. tag end, 1) end
	else
		line = ns.L["%s has come online."]:format(BNetLink(entry) .. (tag and (" " .. tag) or ""))
	end
	UnlessGameSaid(entry.bnetAccountID, "online", function()
		SystemLine(line)
		PlayOnlineSound()
	end)
end

function Notify.BNetOffline(entry)
	if not BNetAllowed(entry, "notifyOffline") then return end
	local tag = BNetTag(entry)
	local blizzard = Blizzard("ERR_FRIEND_OFFLINE_S", 1)
	local line = (blizzard or ns.L["%s has gone offline."]):format(BNetLink(entry) .. (tag and (" " .. tag) or ""))
	UnlessGameSaid(entry.bnetAccountID, "offline", function() SystemLine(line) end)
end

-- after the first full check: from now on, logins and logouts are announced one by one
function Notify.FirstCheckDone()
	Notify.ready = true
end

-- one line with everyone online (not shown on login anymore; kept for the demo screenshots)
function Notify.Summary()
	Notify.ready = true
	local names = {}
	for _, key in ipairs(Data.Sorted()) do
		if Data.status[key] == "online" then names[#names + 1] = PlayerLink(key) end
	end
	if #names > 0 and ns.db.settings.notifyOnline then
		ns.Print(#names == 1 and ns.L["%d friend online: %s"] or ns.L["%d friends online: %s"], #names, table.concat(names, ", "))
	end
end

ns.Listen("STATUS_CHANGED", function(key, new, old)
	if not Notify.ready then return end
	if new == "online" and old == "offline" then
		Notify.Online(key)
	elseif new == "offline" and old == "online" then
		Notify.Offline(key)
	end
end)
