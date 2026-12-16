--------------------------------------------------------------------------------
-- Presence: who's online
--  1. Silent ping: an addon whisper to each friend in turn. Offline -> the server
--     answers "No player named '%s' is currently playing." (hidden from chat);
--     no answer within a few seconds -> online.
--  2. Handshake (Comm.lua): friends running this addon answer at once.
--  3. Passive: anything they say, being in your group, targeting them.
--  4. Who: a /who for one friend, on a click (the game only allows it then).
-- Pings pause in combat and instances (the game blocks addon messages there).
--------------------------------------------------------------------------------

local _, ns = ...
local Safe, Data, Comm, Notify = ns.Safe, ns.Data, ns.Comm, ns.Notify

local Presence = {}
ns.Presence = Presence
Presence.probe = {}         -- keys pinged by hand (/ofl ping): report the outcome

local TICK = 1.5            -- seconds between pings (keeps well under the addon message throttle)
local TIMEOUT = 4           -- no "No player named" by then -> online
local CONFIRM_TIMEOUT = 8   -- the same, for the second ping that confirms an offline friend came online
local LATE_WINDOW = 30      -- a "No player named" this long after our ping still answers it (server lag; seen ~6 s late)
local SUMMARY_MAX_WAIT = 90 -- the first check counts as done by then, even if some friends are still pending
local GROUP_SCAN = 15       -- seconds between re-reads of the group (members' zones)
local lastGroupScan = 0

local pending = {}          -- key -> GetTime() of a ping awaiting an answer
local unanswered = {}       -- key -> { n = pings with no "No player named" yet, at = GetTime() of the last one }
local confirming = {}       -- key -> true: an offline friend's ping got no answer; ping once more before "online"
local lastCheck = {}        -- key -> GetTime() of the last ping
local decided = {}          -- system message id -> hidden? (filters run once per chat frame)
local decidedCount = 0
local readyAt               -- GetTime() after which pinging may start (after loading screens)
local loginAt
local pausedReason

--------------------------------------------------------------------------------
-- "No player named '%s' is currently playing."
--------------------------------------------------------------------------------

local NOT_FOUND_PATTERN
do
	local s = ERR_CHAT_PLAYER_NOT_FOUND_S or "No player named '%s' is currently playing."
	s = s:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
	s = s:gsub("%%%%s", "(.+)")
	NOT_FOUND_PATTERN = "^" .. s .. "$"
end

-- a ping went out: the server answers it once, if they're offline (maybe late, when it lags)
local function Sent(key, now)
	local u = unanswered[key]
	if u and now - u.at > LATE_WINDOW then u = nil end
	unanswered[key] = { n = (u and u.n or 0) + 1, at = now }
end

-- does this "No player named" answer one of our pings? (counts it as answered)
local function TakeAnswer(key)
	local u = key and unanswered[key]
	if not u then return false end
	if GetTime() - u.at > LATE_WINDOW then unanswered[key] = nil return false end
	u.n = u.n - 1
	if u.n <= 0 then unanswered[key] = nil end
	return true
end

-- true when this message answers one of our pings (and should be hidden)
local function HandleNotFound(msg, lineID)
	msg = Safe.Value(msg)
	if type(msg) ~= "string" then return false end
	local name = msg:match(NOT_FOUND_PATTERN)
	if not name then return false end
	local id = Safe.Value(lineID) or (msg .. math.floor(GetTime()))
	if decided[id] ~= nil then return decided[id] end

	local key = Data.Normalize(name)
	local late = key ~= nil and pending[key] == nil
	local ours = TakeAnswer(key)
	if key then confirming[key] = nil end
	decided[id] = ours
	decidedCount = decidedCount + 1
	if decidedCount > 200 then wipe(decided) decidedCount = 0 decided[id] = ours end

	if key and Presence.probe[key] then
		Presence.probe[key] = nil
		ns.Print("%s: offline (the server said 'No player named ...', hidden from chat: %s).", key, ours and "yes" or "no")
	end
	if key and Data.Has(key) then
		pending[key] = nil
		Data.SetStatus(key, "offline")
		ns.Debug("%s is offline%s", key, not ours and " (from your own whisper)" or late and " (late answer)" or "")
	elseif key then
		pending[key] = nil
		-- (one of a friend's shared characters: they left it)
		if ns.Alts then ns.Alts.NotFound(key) end
	end
	return ours
end

local function SystemFilter(_, _, msg, ...)
	local lineID = select(10, ...)
	if HandleNotFound(msg, lineID) then return true end
	return false
end

ns.On("CHAT_MSG_SYSTEM", function(msg, ...)
	HandleNotFound(msg, (select(10, ...)))
end)

do
	local add = (ChatFrameUtil and ChatFrameUtil.AddMessageEventFilter) or ChatFrame_AddMessageEventFilter
	if add then
		add("CHAT_MSG_SYSTEM", SystemFilter)
	else
		ns.Debug("no chat filter API: ping errors will show in chat")
	end
end

--------------------------------------------------------------------------------
-- The scheduler
--------------------------------------------------------------------------------

-- an answer came some other way (handshake): stop waiting for this ping
function Presence.Resolve(key)
	pending[key] = nil
	confirming[key] = nil
end

-- ask about this friend as soon as possible
function Presence.CheckSoon(key)
	lastCheck[key] = nil
end

function Presence.PausedReason()
	return pausedReason
end

local function Pause(reason)
	local changed = pausedReason ~= reason
	if changed then ns.Debug("pings paused: %s", reason) end
	pausedReason = reason
	if changed then ns.Fire("PAUSE_CHANGED") end
	-- an answer can't be trusted now: forget the open pings
	wipe(pending)
end

-- Who to check next (one ping every TICK seconds): never checked first; then online friends whose
-- check is due (they're the ones who can log out); then offline ones. Oldest check first in each.
local function NextFriend(now)
	local interval = ns.db.settings.pingInterval
	local online, onlineAt, offline, offlineAt
	local BattleNet = ns.BattleNet
	for _, key in ipairs(Data.Visible()) do
		-- (a Battle.net friend on this character already says they're online: no ping needed)
		if not pending[key] and not (BattleNet and BattleNet.Get(key)) then
			local at = lastCheck[key]
			if not at then return key end
			if now - at >= interval then
				if Data.status[key] == "online" then
					if not onlineAt or at < onlineAt then online, onlineAt = key, at end
				elseif not offlineAt or at < offlineAt then
					offline, offlineAt = key, at
				end
			end
		end
	end
	if online or offline then return online or offline end
	-- nobody due: the shared characters of offline friends (Alts.lua), oldest check first, so
	-- someone who logs in on one after the friend went offline is found too
	local alt, altAt
	for _, key in ipairs(ns.Alts and ns.Alts.ToCheck(Data.Visible()) or {}) do
		if not pending[key] then
			local at = lastCheck[key]
			if not at then return key end
			if now - at >= interval and (not altAt or at < altAt) then alt, altAt = key, at end
		end
	end
	return alt
end
Presence.NextFriend = NextFriend   -- (for tests)
Presence.lastCheck = lastCheck

-- the first check after login is done (everyone has a status, or enough time passed): from then
-- on, logins and logouts are announced
local function MaybeFirstCheckDone(now)
	if Notify.ready or not loginAt then return end
	local done = true
	for _, key in ipairs(Data.Visible()) do
		if Data.status[key] == nil then done = false break end
	end
	if done or now - loginAt >= SUMMARY_MAX_WAIT then Notify.FirstCheckDone() end
end

local function Tick()
	if not ns.db then return end
	local now = GetTime()

	-- unanswered pings: they're online. An offline friend gets a second ping first, with more time
	-- (with server lag, the "No player named" can come after the first timeout).
	for key, at in pairs(pending) do
		local limit = confirming[key] and CONFIRM_TIMEOUT or TIMEOUT
		if now - at >= limit then
			pending[key] = nil
			-- (or one of a friend's shared characters: Alts.lua)
			local owner = not Data.Has(key) and ns.Alts and ns.Alts.FriendOf(key)
			local friend = Data.Has(key) and key or owner
			if friend and Data.status[friend] == "offline" and not confirming[key] then
				confirming[key] = true
				lastCheck[key] = nil   -- (pinged again on the next tick)
				ns.Debug("%s: no error within %ds, pinging again to be sure", key, limit)
			else
				confirming[key] = nil
				if Presence.probe[key] then
					Presence.probe[key] = nil
					ns.Print("%s: online (no error within %ds).", key, limit)
				end
				if Data.Has(key) then
					ns.Debug("%s is online (no error)", key)
					Data.SetStatus(key, "online")
				elseif owner then
					ns.Debug("%s is online as %s (no error)", owner, key)
					ns.Alts.OnlineAs(owner, key)
				end
			end
		end
	end

	MaybeFirstCheckDone(now)

	-- group members' zones (they move around); cheap, and fine in combat or instances
	if now - lastGroupScan >= GROUP_SCAN and Presence.ScanGroup then
		lastGroupScan = now
		Presence.ScanGroup()
	end

	if not readyAt or now < readyAt then return end
	local can, why = Comm.CanSend()
	if not can then Pause(why) return end
	if pausedReason then
		ns.Debug("pings resumed")
		pausedReason = nil
		ns.Fire("PAUSE_CHANGED")
	end

	local key = NextFriend(now)
	if not key then return end
	lastCheck[key] = now
	-- (a friend on one of their shared characters: that one)
	local target = ns.Alts and ns.Alts.PingTarget(key) or key
	if Comm.Ping(target) then
		pending[target] = now
		Sent(target, now)
		ns.Debug("ping %s", target)
	else
		confirming[target] = nil
	end
end

ns.Listen("LOGIN", function()
	loginAt = GetTime()
	C_Timer.NewTicker(TICK, Tick)
end)

-- wait a moment after every loading screen
ns.On("PLAYER_ENTERING_WORLD", function()
	readyAt = GetTime() + 3
	wipe(pending)
end)

ns.Listen("FRIENDS_CHANGED", function(key, what)
	if what == "added" then lastCheck[key] = nil end
	if what == "removed" then pending[key] = nil lastCheck[key] = nil confirming[key] = nil end
end)

--------------------------------------------------------------------------------
-- Passive signals
--------------------------------------------------------------------------------

local function SeenName(name)
	local key = Data.Normalize(Safe.Value(name))
	if key and Data.Has(key) then
		pending[key] = nil
		confirming[key] = nil
		Data.Seen(key)
	end
end

for _, event in ipairs({
	"CHAT_MSG_WHISPER", "CHAT_MSG_WHISPER_INFORM", "CHAT_MSG_SAY", "CHAT_MSG_YELL", "CHAT_MSG_EMOTE",
	"CHAT_MSG_TEXT_EMOTE", "CHAT_MSG_PARTY", "CHAT_MSG_PARTY_LEADER", "CHAT_MSG_RAID",
	"CHAT_MSG_RAID_LEADER", "CHAT_MSG_GUILD", "CHAT_MSG_OFFICER", "CHAT_MSG_CHANNEL",
}) do
	ns.On(event, function(_, sender) SeenName(sender) end)
end

-- zone of a group member from the group roster (GetRaidRosterInfo works for parties too)
local function RosterZone(key)
	local n = Safe.Call(GetNumGroupMembers) or 0
	for i = 1, n do
		local name, _, _, _, _, _, zone, online = Safe.CallAll(GetRaidRosterInfo, i)
		if name and Data.Normalize(name) == key then
			if online == false then return nil end
			return zone
		end
	end
end

-- is this friend in your group (party or raid) right now? (from the group roster)
function Presence.InGroup(key)
	local n = Safe.Call(GetNumGroupMembers) or 0
	for i = 1, n do
		local name = Safe.CallAll(GetRaidRosterInfo, i)
		if name and Data.Normalize(name) == key then return true end
	end
	return false
end

-- zone of a unit from the map it's on
local function MapZone(unit)
	if not (C_Map and C_Map.GetBestMapForUnit and C_Map.GetMapInfo) then return nil end
	local mapID = Safe.Call(C_Map.GetBestMapForUnit, unit)
	if type(mapID) ~= "number" then return nil end
	local info = Safe.Call(C_Map.GetMapInfo, mapID)
	return type(info) == "table" and Safe.Value(info.name) or nil
end

-- where a unit is: someone you target or mouse over is near you, so in your zone;
-- a group member can be anywhere: ask the group roster, then the map
local function ZoneOfUnit(unit, key)
	local zone
	if unit == "target" or unit == "mouseover" then
		zone = Safe.Call(GetRealZoneText) or Safe.Call(GetZoneText)
	elseif unit:find("^party%d") or unit:find("^raid%d") then
		zone = RosterZone(key) or MapZone(unit)
	end
	if type(zone) == "string" and zone ~= "" then return zone end
	return nil
end
Presence.ZoneOfUnit, Presence.RosterZone, Presence.MapZone = ZoneOfUnit, RosterZone, MapZone

local function SeenUnit(unit)
	local key = Data.KeyFromUnit(unit)
	if not (key and Data.Has(key)) then
		if unit ~= "mouseover" and Safe.Call(UnitIsPlayer, unit) then
			ns.Debug("%s is %s: not on the list (UnitName %q)", unit, tostring(key), tostring(Safe.Call(UnitName, unit)))
		end
		return
	end
	if Safe.Call(UnitIsConnected, unit) == false then return end
	local info = Data.InfoFromUnit(unit)
	local zone = ZoneOfUnit(unit, key)
	ns.Debug("%s is %s: level %s, class %s, zone %s", unit, key, tostring(info and info.level),
		tostring(info and info.class), tostring(zone))
	Data.UpdateInfo(key, info and info.class, info and info.level, zone, info and info.realmType)
	pending[key] = nil
	Data.Seen(key)
end

-- everyone in your group (on join/leave, and every few seconds: people change zones)
local function ScanGroup()
	if Safe.Call(IsInRaid) then
		for i = 1, 40 do SeenUnit("raid" .. i) end
	elseif Safe.Call(IsInGroup) then
		for i = 1, 4 do SeenUnit("party" .. i) end
	end
end
Presence.ScanGroup = ScanGroup

ns.On("PLAYER_TARGET_CHANGED", function() SeenUnit("target") end)
ns.On("UNIT_LEVEL", function(unit)
	unit = Safe.Value(unit)
	if type(unit) == "string" and (unit == "target" or unit == "focus" or unit:find("^party%d") or unit:find("^raid%d")) then
		SeenUnit(unit)
	end
end)
ns.On("UPDATE_MOUSEOVER_UNIT", function() SeenUnit("mouseover") end)
ns.On("GROUP_ROSTER_UPDATE", ScanGroup)

--------------------------------------------------------------------------------
-- Who (only from a click: the game requires a hardware event)
--------------------------------------------------------------------------------

local whoKey, whoAt

function Presence.Who(key)
	if not (C_FriendList and C_FriendList.SendWho) then
		ns.Print(ns.L["/who isn't available."])
		return
	end
	whoKey, whoAt = key, GetTime()
	local filter = ('n-"%s"'):format(Data.ShortName(key))
	local origin = Enum and Enum.SocialWhoOrigin and Enum.SocialWhoOrigin.Social
	local ok, err = pcall(C_FriendList.SendWho, filter, origin)
	if not ok then
		whoKey = nil
		ns.Print(ns.L["Couldn't send /who: %s"], tostring(err))
	end
end

-- A few /who results come as chat lines instead of WHO_LIST_UPDATE ("[Valkur Maul]: Level 29
-- Tauren Warrior <Guild> - Zone"), matched with the game's own WHO_LIST_FORMAT / WHO_LIST_GUILD_FORMAT.

-- "|Hplayer:%s|h[%s]|h: Level %d %s %s - %s" -> Lua pattern + which argument each capture is
local function FormatToPattern(fmt)
	if type(fmt) ~= "string" or fmt == "" then return nil end
	local out, order, i, n = { "^" }, {}, 1, 0
	while i <= #fmt do
		local spec = fmt:match("^%%%d*%$?[sd]", i)
		if spec then
			n = n + 1
			local position = spec:match("^%%(%d+)%$")
			order[#order + 1] = position and tonumber(position) or n
			out[#out + 1] = spec:sub(-1) == "d" and "(%d+)" or "(.-)"
			i = i + #spec
		elseif fmt:sub(i, i + 1) == "%%" then
			out[#out + 1] = "%%"
			i = i + 2
		else
			local c = fmt:sub(i, i)
			out[#out + 1] = c:find("[%(%)%.%+%-%*%?%[%]%^%$%%]") and ("%" .. c) or c
			i = i + 1
		end
	end
	out[#out + 1] = "$"
	return table.concat(out), order
end

local whoPatterns
local function WhoPatterns()
	if whoPatterns then return whoPatterns end
	whoPatterns = {}
	for _, name in ipairs({ "WHO_LIST_GUILD_FORMAT", "WHO_LIST_FORMAT" }) do
		local pattern, order = FormatToPattern(_G[name])
		if pattern then
			whoPatterns[#whoPatterns + 1] = { pattern = pattern, order = order, guild = name == "WHO_LIST_GUILD_FORMAT" }
		end
	end
	return whoPatterns
end

-- "Tauren Guerreiro" -> "WARRIOR" (the longest localized class name at the end of the text)
local function ClassFromText(text)
	local best, bestLen
	for _, names in ipairs({ LOCALIZED_CLASS_NAMES_MALE or {}, LOCALIZED_CLASS_NAMES_FEMALE or {} }) do
		for token, name in pairs(names) do
			if #name > 0 and (text == name or text:sub(-(#name + 1)) == " " .. name) and (not bestLen or #name > bestLen) then
				best, bestLen = token, #name
			end
		end
	end
	return best
end

-- name, level, class token, zone from a /who chat line, or nil
function Presence.ParseWhoLine(msg)
	for _, p in ipairs(WhoPatterns()) do
		local caps = { msg:match(p.pattern) }
		if #caps > 0 then
			local args = {}
			for j, index in ipairs(p.order) do args[index] = caps[j] end
			local raceClass = ((args[4] or "") .. " " .. (args[5] or "")):gsub("^%s+", "")
			return args[1] or args[2], tonumber(args[3]), ClassFromText(raceClass), p.guild and args[7] or args[6]
		end
	end
end

ns.On("CHAT_MSG_SYSTEM", function(msg)
	if not whoKey or GetTime() - whoAt > 15 then return end
	msg = Safe.Value(msg)
	if type(msg) ~= "string" then return end
	local name, level, class, zone = Presence.ParseWhoLine(msg)
	if not name or Data.Normalize(name) ~= whoKey then return end
	local key = whoKey
	whoKey = nil
	ns.Debug("who (chat): %s level %s class %s zone %s", key, tostring(level), tostring(class), tostring(zone))
	Data.UpdateInfo(key, class, level, zone)
	pending[key] = nil
	Data.SetStatus(key, "online")
end)

ns.On("WHO_LIST_UPDATE", function()
	if not whoKey or GetTime() - whoAt > 15 then whoKey = nil return end
	local key = whoKey
	local n = Safe.Call(C_FriendList.GetNumWhoResults) or 0
	ns.Debug("who (list): %d results for %s", n, key)
	for i = 1, n do
		local info = Safe.Call(C_FriendList.GetWhoInfo, i)
		if type(info) == "table" and Data.Normalize(Safe.Value(info.fullName)) == key then
			whoKey = nil
			Data.UpdateInfo(key, Safe.Value(info.filename), Safe.Value(info.level), Safe.Value(info.area))
			pending[key] = nil
			Data.SetStatus(key, "online")
			return
		end
	end
	-- not in the list: nobody found (offline), or the answer went to chat (handled above)
	if n == 0 then
		whoKey = nil
		Data.SetStatus(key, "offline")
	end
end)

--------------------------------------------------------------------------------
-- Debug: /ofl ping <name>
--------------------------------------------------------------------------------

function Presence.PingNow(key)
	local can, why = Comm.CanSend()
	if not can then ns.Print("Can't ping now (%s).", why) return end
	lastCheck[key] = GetTime()
	if Comm.Ping(key) then
		pending[key] = GetTime()
		Sent(key, GetTime())
		Presence.probe[key] = true
		ns.Print("Pinged %s; result in a few seconds.", key)
	else
		ns.Print("The ping to %s didn't go out.", key)
	end
end
