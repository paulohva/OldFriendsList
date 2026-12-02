--------------------------------------------------------------------------------
-- Chat history (1.4.0, off by default: chatHistory): the whispers you send and receive with
-- friends on the list, the last HISTORY_MAX per friend, kept apart for each of your characters
-- (ns.db.history[my character][friend] = { { t = time, o = true when sent, m = text }, ... }).
-- Our pings and pongs are addon messages (Comm.lua): they never come as whispers. Whispers the
-- game keeps secret from addons (Midnight's restrictions) can't be kept.
--------------------------------------------------------------------------------

local _, ns = ...
local Safe, Data = ns.Safe, ns.Data

local History = {}
ns.History = History

local HISTORY_MAX = 200
History.MAX = HISTORY_MAX

local function Mine(create)
	local me = Data.MyKey()
	if not (me and ns.db and ns.db.history) then return nil end
	local mine = ns.db.history[me]
	if not mine and create then
		mine = {}
		ns.db.history[me] = mine
	end
	return mine
end

-- this character's whispers with `key`, oldest first (an empty table when none)
function History.Get(key)
	local mine = Mine(false)
	return (key and mine and mine[key]) or {}
end

function History.Clear(key)
	local mine = Mine(false)
	if not (key and mine and mine[key]) then return end
	mine[key] = nil
	ns.Fire("HISTORY_CHANGED", key)
end

-- for /ofl diag: friends with a history on this character
function History.Count()
	local n = 0
	for _, list in pairs(Mine(false) or {}) do
		if #list > 0 then n = n + 1 end
	end
	return n
end

-- one whisper with `name` (sent: `out`); kept when the option is on and they're on the list
function History.Add(name, text, out)
	if not (ns.db and ns.db.settings.chatHistory) then return end
	name, text = Safe.Value(name), Safe.Value(text)
	if type(name) ~= "string" or type(text) ~= "string" or text == "" then return end
	local key = Data.Normalize(name)
	if not (key and Data.Has(key)) then return end
	local mine = Mine(true)
	if not mine then return end
	local list = mine[key]
	if not list then
		list = {}
		mine[key] = list
	end
	list[#list + 1] = { t = time(), o = out or nil, m = text }
	while #list > HISTORY_MAX do table.remove(list, 1) end
	ns.Fire("HISTORY_CHANGED", key)
end

ns.On("CHAT_MSG_WHISPER", function(text, name) History.Add(name, text, false) end)
ns.On("CHAT_MSG_WHISPER_INFORM", function(text, name) History.Add(name, text, true) end)

-- a friend removed from the list: their history goes too, on every character
ns.Listen("FRIENDS_CHANGED", function(key, what)
	if what ~= "removed" or not (key and ns.db and ns.db.history) then return end
	for _, mine in pairs(ns.db.history) do mine[key] = nil end
	ns.Fire("HISTORY_CHANGED", key)
end)
