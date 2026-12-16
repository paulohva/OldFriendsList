--------------------------------------------------------------------------------
-- Addon messages (prefix "OFL"), all as whispers to one character:
--   "PING"                     are you there? (also how a friend's addon learns you're online)
--   "PONG\tclass\tlevel\tzone" yes, and here's what I'm up to (zone only to people on my list)
--   (1.5.0: both may end in "\tA", and "ALTS" carries shared characters: see Alts.lua)
-- A PING works with anyone: if they're offline the server answers with a
-- "No player named ..." system message (see Presence.lua). If they also run
-- Old Friends List they answer PONG, which is instant and carries details.
--------------------------------------------------------------------------------

local _, ns = ...
local Safe, Data = ns.Safe, ns.Data

local Comm = {}
ns.Comm = Comm

local PREFIX = ns.PREFIX
local SEP = "\t"

-- can addon messages go out right now? (Forever blocks them in combat and instances,
-- and trial accounts can't send them at all)
function Comm.CanSend()
	if not (C_ChatInfo and C_ChatInfo.SendAddonMessage) then return false, "no API" end
	if Safe.Call(IsTrialAccount) then return false, "trial account" end
	if Safe.InCombat() then return false, "in combat" end
	if Safe.InInstance() then return false, "in an instance" end
	return true
end

-- whispers an addon message; true when the client accepted it
function Comm.Whisper(target, text)
	local ok, result = pcall(C_ChatInfo.SendAddonMessage, PREFIX, text, "WHISPER", target)
	if not ok then
		ns.Debug("send to %s failed: %s", target, tostring(result))
		return false
	end
	-- older clients return a boolean, newer ones an Enum.SendAddonMessageResult (0 = Success)
	if result == nil or result == true or result == 0 then return true end
	local success = Enum and Enum.SendAddonMessageResult and Enum.SendAddonMessageResult.Success
	if success ~= nil and result == success then return true end
	ns.Debug("send to %s refused (result %s)", target, tostring(result))
	return false
end

-- "\tA" at the end of a PING or PONG: "I share my alts" (Alts.lua; only to friends on the list)
local function AltsFlag(key)
	local Alts = ns.Alts
	return (Alts and Alts.Flag(key)) and (SEP .. Alts.FLAG) or ""
end

function Comm.Ping(key)
	return Comm.Whisper(key, "PING" .. AltsFlag(key))
end

local function MyDetails(includeZone)
	local _, class = Safe.CallAll(UnitClass, "player")
	local level = Safe.Call(UnitLevel, "player") or 0
	local zone = ""
	if includeZone and ns.db.settings.shareZone then
		zone = Safe.Call(GetRealZoneText) or Safe.Call(GetZoneText) or ""
	end
	return table.concat({ class or "", tostring(level), zone }, SEP)
end

local function OnMessage(prefix, text, channel, sender)
	prefix, text, channel, sender = Safe.Value(prefix), Safe.Value(text), Safe.Value(channel), Safe.Value(sender)
	if prefix ~= PREFIX or channel ~= "WHISPER" or type(text) ~= "string" or type(sender) ~= "string" then return end
	local key = Data.Normalize(sender)
	if not key or key == Data.MyKey() then return end
	local cmd, a, b, c, d = strsplit(SEP, text)
	ns.Debug("%s from %s", tostring(cmd), key)
	local Alts = ns.Alts

	if cmd == "PING" then
		-- they're online (and likely just logged in or are checking on us)
		Alts.Heard(key, a)
		local friend = Data.Has(key)
		-- (or one of a friend's shared characters: the friend is online there)
		local owner = not friend and Alts.FriendOf(key)
		if friend then
			ns.Presence.Resolve(key)
			Data.SetStatus(key, "online")
		elseif owner then
			Alts.OnlineAs(owner, key)
		end
		if Comm.CanSend() then
			Comm.Whisper(sender, "PONG" .. SEP .. MyDetails(friend or owner) .. AltsFlag(key))
		end
	elseif cmd == "PONG" then
		Alts.Heard(key, d)
		if Data.Has(key) then
			ns.Presence.Resolve(key)
			Data.UpdateInfo(key, a, b, c)
			Data.SetStatus(key, "online")
		else
			local owner = Alts.FriendOf(key)
			if owner then Alts.OnlineAs(owner, key, a, b, c) end
		end
	elseif cmd == "ALTS" or cmd == "ALTS+" then
		Alts.Received(key, cmd, a)
	end
end

ns.Listen("DB_READY", function()
	if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
		pcall(C_ChatInfo.RegisterAddonMessagePrefix, PREFIX)
	end
end)

ns.On("CHAT_MSG_ADDON", OnMessage)
