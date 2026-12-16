--------------------------------------------------------------------------------
-- Shared alts (1.5.0, off by default). Two friends who are on each other's lists and both turn
-- on "Share my alts" tell each other their account's other characters. A friend then shows
-- online when they play one of them, and whispers and invites go to that character.
--  * "PING\tA", "PONG\tclass\tlevel\tzone\tA": the last field says "I share mine" (only to
--    friends on the list; older versions read the first fields and ignore it)
--  * "ALTS\tName One,Name Two": my other characters on this faction and realm type;
--    "ALTS+\t..." adds more (an addon message is at most 255 bytes)
-- Sent only to someone who said they share theirs; read only with the option on. A PING or
-- PONG without the flag means they stopped sharing (or have an older version): theirs are
-- forgotten. A character that's on the list is a friend of its own, never "an alt".
--------------------------------------------------------------------------------

local _, ns = ...
local Data = ns.Data

local Alts = {}
ns.Alts = Alts

Alts.FLAG = "A"
local SEP = "\t"
local MAX_BYTES = 255

-- runtime only
Alts.onAlt = {}     -- friend key -> the character of theirs they're playing now
Alts.altInfo = {}   -- friend key -> { class, level, zone } of that character
Alts.shares = {}    -- key (a friend or one of their characters) -> true: they said they share theirs
local sent = {}     -- key -> the names we sent them this session (one text)

local function On()
	return ns.db ~= nil and ns.db.settings.shareAlts == true
end
Alts.On = On

--------------------------------------------------------------------------------
-- Whose character is this
--------------------------------------------------------------------------------

local index   -- character -> friend key, from the friends' `alts`
function Alts.Invalidate() index = nil end

local function Index()
	if index then return index end
	index = {}
	for key, f in pairs(ns.db.friends) do
		if type(f.alts) == "table" then
			for _, alt in ipairs(f.alts) do
				if index[alt] == nil then index[alt] = key end
			end
		end
	end
	return index
end

-- the friend on the list this character belongs to, or nil (not shared, or on the list itself)
function Alts.FriendOf(key)
	if not key or not On() or Data.Has(key) then return nil end
	local friend = Index()[key]
	return (friend and Data.Has(friend)) and friend or nil
end

-- the character a friend is on right now: whispers and invites go there
function Alts.Active(key)
	return key and Alts.onAlt[key] or key
end

-- should a message to this character say "I share mine"?
function Alts.Flag(key)
	return On() and key ~= nil and (Data.Has(key) or Alts.FriendOf(key) ~= nil)
end

--------------------------------------------------------------------------------
-- Mine
--------------------------------------------------------------------------------

-- this character, kept at every login (what's sent is only the names)
local function Remember()
	local me = Data.MyKey()
	if not (me and ns.db) then return end
	local info = Data.InfoFromUnit("player") or {}
	ns.db.myChars[me] = { class = info.class, level = info.level, faction = Data.MyFaction(),
		realmType = Data.MyRealmType() }
end

-- my other characters a friend can reach from here: same faction and realm type (sorted)
function Alts.Mine()
	local me, faction = Data.MyKey(), Data.MyFaction()
	local out = {}
	if not faction then return out end
	for key, c in pairs(ns.db.myChars) do
		if key ~= me and type(c) == "table" and c.faction == faction and Data.SameRealmType(c.realmType) then
			out[#out + 1] = key
		end
	end
	table.sort(out)
	return out
end

-- "ALTS\ta,b", then "ALTS+\tc,d" ..., each within the addon message limit (pure, for tests)
function Alts.Messages(names)
	local out, part, cmd = {}, {}, "ALTS"
	local length = #cmd + #SEP
	for _, name in ipairs(names) do
		local add = #name + (#part > 0 and 1 or 0)
		if #part > 0 and length + add > MAX_BYTES then
			out[#out + 1] = cmd .. SEP .. table.concat(part, ",")
			cmd, part = "ALTS+", {}
			length, add = #cmd + #SEP, #name
		end
		part[#part + 1] = name
		length = length + add
	end
	out[#out + 1] = cmd .. SEP .. table.concat(part, ",")
	return out
end

-- my list to someone who shares theirs: once a session, again when it changed
function Alts.SendTo(key)
	if not (On() and Alts.shares[key] and Alts.Flag(key)) then return end
	if not ns.Comm.CanSend() then return end
	local names = Alts.Mine()
	local text = table.concat(names, ",")
	if sent[key] == text then return end
	for _, message in ipairs(Alts.Messages(names)) do
		if not ns.Comm.Whisper(key, message) then return end
	end
	sent[key] = text
	ns.Debug("alts sent to %s (%d)", key, #names)
end

--------------------------------------------------------------------------------
-- Theirs
--------------------------------------------------------------------------------

-- a friend's characters forgotten (they stopped sharing, or we did)
local function Forget(friend)
	local f = Data.Get(friend)
	local had = f and f.alts ~= nil
	if f then f.alts = nil end
	Alts.Invalidate()
	if Alts.onAlt[friend] then
		-- (where they really are: the next check says)
		Alts.onAlt[friend], Alts.altInfo[friend] = nil, nil
		Data.status[friend] = nil
		if ns.Presence then ns.Presence.CheckSoon(friend) end
		had = true
	end
	if had then ns.Fire("FRIENDS_CHANGED", friend, "alts") end
end
Alts.Forget = Forget

-- a PING or PONG from `key`, with its last field (`flag`)
function Alts.Heard(key, flag)
	if not On() then return end
	local friend = Data.Has(key) and key or Alts.FriendOf(key)
	if not friend then return end
	if flag == Alts.FLAG then
		Alts.shares[key] = true
		Alts.SendTo(key)
	else
		Alts.shares[key] = nil
		sent[key] = nil   -- (if they turn it on again, they get ours again)
		Forget(friend)
	end
end

-- an ALTS or ALTS+ from `key`: a friend's characters (from the friend, or from one of them)
function Alts.Received(key, cmd, list)
	if not On() then return end
	local friend = Data.Has(key) and key or Alts.FriendOf(key)
	if not friend then return end
	local f = Data.Get(friend)
	local names, seen = {}, {}
	local function Keep(name)
		local n = Data.Normalize(name)
		if n and n:find(" ") and n ~= friend and n ~= Data.MyKey() and not seen[n] then
			seen[n] = true
			names[#names + 1] = n
		end
	end
	if cmd == "ALTS+" then
		for _, n in ipairs(f.alts or {}) do Keep(n) end
	elseif key ~= friend and list ~= nil and list ~= "" then
		Keep(key)   -- (sent from one of them: the list has the others, the friend among them)
	end
	for name in tostring(list or ""):gmatch("[^,]+") do Keep(name) end
	f.alts = #names > 0 and names or nil
	Alts.Invalidate()
	ns.Debug("alts of %s: %s", friend, #names > 0 and table.concat(names, ", ") or "none")
	-- the character they're on isn't theirs anymore
	local current = Alts.onAlt[friend]
	if current and not seen[current] then
		Alts.onAlt[friend], Alts.altInfo[friend] = nil, nil
		Data.status[friend] = nil
		if ns.Presence then ns.Presence.CheckSoon(friend) end
	end
	ns.Fire("FRIENDS_CHANGED", friend, "alts")
end

--------------------------------------------------------------------------------
-- Online on one of them
--------------------------------------------------------------------------------

-- `alt` (one of friend's characters) answered: the friend is online there
function Alts.OnlineAs(friend, alt, class, level, zone)
	local moved = Alts.onAlt[friend] ~= alt
	local info = (not moved and Alts.altInfo[friend]) or {}
	if type(class) == "string" and class ~= "" then info.class = class end
	level = tonumber(level)
	if level and level > 0 then info.level = level end
	if type(zone) == "string" and zone ~= "" then info.zone = zone end
	Alts.onAlt[friend], Alts.altInfo[friend] = alt, info
	-- (a ping to their own character still waiting would say "online" for it)
	if ns.Presence then ns.Presence.Resolve(friend) ns.Presence.Resolve(alt) end
	local was = Data.status[friend]
	Data.SetStatus(friend, "online", alt)
	-- (already online: the card changes all the same)
	if moved or was == "online" then ns.Fire("FRIENDS_CHANGED", friend, "alts") end
end

-- the friend's own character showed up: not on an alt anymore (quietly; Data.SetStatus)
function Alts.Back(friend)
	if not Alts.onAlt[friend] then return end
	Alts.onAlt[friend], Alts.altInfo[friend] = nil, nil
	ns.Fire("FRIENDS_CHANGED", friend, "alts")
end

-- "No player named" for one of them
function Alts.NotFound(alt)
	local friend = Alts.FriendOf(alt)
	if not (friend and Alts.onAlt[friend] == alt) then return end
	-- (offline while still "on the alt": the chat line says which character left)
	Data.SetStatus(friend, "offline", alt)
	Alts.onAlt[friend], Alts.altInfo[friend] = nil, nil
	ns.Fire("FRIENDS_CHANGED", friend, "alts")
end

-- what to ping for a friend: the character they're on
function Alts.PingTarget(key)
	return Alts.onAlt[key] or key
end

-- shared characters of offline friends, for the checks' rotation (see Presence.NextFriend)
function Alts.ToCheck(visible)
	local out = {}
	if not On() then return out end
	for _, key in ipairs(visible) do
		local f = Data.Get(key)
		if f and f.alts and Data.status[key] ~= "online" then
			for _, alt in ipairs(f.alts) do
				if not Data.Has(alt) then out[#out + 1] = alt end
			end
		end
	end
	return out
end

--------------------------------------------------------------------------------
-- The option
--------------------------------------------------------------------------------

function Alts.SettingChanged()
	Alts.Invalidate()
	wipe(sent)
	wipe(Alts.shares)
	if On() then
		-- the friends online now hear it on their next check: sooner
		for _, key in ipairs(Data.Visible()) do
			if Data.status[key] == "online" then ns.Presence.CheckSoon(key) end
		end
	else
		-- off: nothing of theirs kept (they forget ours when our messages stop saying we share)
		for key in pairs(ns.db.friends) do Forget(key) end
		wipe(Alts.onAlt)
		wipe(Alts.altInfo)
	end
	ns.Fire("FRIENDS_CHANGED", nil, "alts")
end

-- for /ofl diag: my characters known, friends sharing theirs
function Alts.Counts()
	local mine, friends = 0, 0
	for _ in pairs(ns.db.myChars) do mine = mine + 1 end
	for _, f in pairs(ns.db.friends) do if f.alts then friends = friends + 1 end end
	return mine, friends
end

--------------------------------------------------------------------------------
-- Events
--------------------------------------------------------------------------------

ns.Listen("LOGIN", Remember)
ns.On("PLAYER_LEVEL_UP", function() C_Timer.After(1, Remember) end)

ns.Listen("FRIENDS_CHANGED", function(key, what)
	if what == "removed" and key then
		Alts.onAlt[key], Alts.altInfo[key] = nil, nil
		Alts.Invalidate()
	elseif what == "added" and key then
		Alts.Invalidate()
		-- one of a friend's characters, added on its own: its own card from now on
		for friend, alt in pairs(Alts.onAlt) do
			if alt == key then
				Alts.onAlt[friend], Alts.altInfo[friend] = nil, nil
				-- (the friend is on that character: their own is offline; quietly, no chat lines)
				Data.status[friend] = "offline"
				Data.status[key] = "online"
				local f = Data.Get(key)
				if f then f.lastSeen = time() end
				ns.Fire("FRIENDS_CHANGED", friend, "alts")
			end
		end
	end
end)

-- after a /reload or a quick relog, the friend is still on the same character (like Data's
-- restored statuses, and only when those are restored)
ns.On("PLAYER_LOGOUT", function()
	if not ns.db then return end
	local saved = {}
	for friend, alt in pairs(Alts.onAlt) do
		local info = Alts.altInfo[friend] or {}
		saved[friend] = { alt = alt, class = info.class, level = info.level, zone = info.zone }
	end
	ns.db.altsOnline = next(saved) and saved or nil
end)

ns.Listen("DB_READY", function()
	ns.db.myChars = ns.db.myChars or {}
	local saved = ns.db.altsOnline
	ns.db.altsOnline = nil
	local savedAt = ns.db.statusSavedAt
	local age = type(savedAt) == "number" and (time() - savedAt) or nil
	if not (On() and type(saved) == "table" and age and age >= 0 and age <= Data.RESTORE_MAX) then return end
	for friend, s in pairs(saved) do
		if type(s) == "table" and Data.status[friend] == "online" and Alts.FriendOf(s.alt) == friend then
			Alts.onAlt[friend] = s.alt
			Alts.altInfo[friend] = { class = s.class, level = s.level, zone = s.zone }
		end
	end
end)
