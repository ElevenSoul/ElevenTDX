--[[
	Eleven  ·  tower HUD and automation for Tower Defense X

	What it does
	  · Lists your towers live (hash, level, health, damage / cash / healing) and lets you inspect any of them.
	  · Auto-replace: a tower of yours that DIES is placed again on the same spot and upgraded back to its old
	    level along the same paths you used. A tower you SELL is left alone unless you ask for it.
	  · Auto-ability: fires every ability that needs no aiming the moment it's ready and affordable. Aimed ones too, once
	    you've shown it how.
	  · Upgrade queue, auto skip, cash goals, a macro recorder and guides you can follow step by step.
	  · A window with everything in it, and an overlay on the game screen (top bar, tower rail, next upgrade, cash goal,
	    guide, notifications) you can move and resize. Name tags and outlines on your towers.

	How the tower list works (stateless - nothing is "bound" to a model, so nothing can be lost)
	  1. Once, Eleven finds the GAME'S OWN tower list: a GetTowers()-style module function,
	     or (via getgc) the table the client keeps its tower objects in.
	  2. Every refresh it reads that list again from scratch: each tower object gives its hash, its current
	     model, its level and whether it's yours. Tower folders are read the same way as a fallback.
	  An upgrade that swaps a model simply appears as the new model on the next refresh.

	Controls:  RightShift = show / hide the window    End = quit    Esc = cancel, close a tower, camera back, close the window
	           drag the top of the window to move it, double-click it for a bigger one    Ctrl+F = search
	           right-click a tower (in the list or the rail) = camera on it    the gear on the top bar = edit the overlay's layout
	           Settings > General > Keyboard has more keys you can set
]]

local VERSION = "2.1.1"   -- bump on every release (major.minor.patch[-alpha|-beta]) and note it in the README changelog
local G = (typeof(getgenv) == "function" and getgenv()) or _G
-- one copy at a time: auto-execute and the copy queued for a teleport can both start Eleven in the same server.
-- The second one to arrive while the first is still starting leaves it alone
do
	local b = G.ElevenBooting
	if type(b) == "table" and b.Job == game.JobId and os.clock() - b.T < 40 then
		print("[Eleven] " .. VERSION .. "  ·  already starting, so this copy stopped")
		return
	end
	G.ElevenBooting = { T = os.clock(), Job = game.JobId }
end
if G.Eleven and G.Eleven.Unload then pcall(G.Eleven.Unload) end
if G.PrismHolo and G.PrismHolo.Unload then pcall(G.PrismHolo.Unload) end  -- old name

-- started from auto-execute or right after a teleport, the game (and you) may not exist yet: wait.
-- Without this LocalPlayer is nil and everything that asks "is this tower mine?" breaks.
if not game:IsLoaded() then game.Loaded:Wait() end
local S = setmetatable({}, { __index = function(t, k) local s = game:GetService(k) rawset(t, k, s) return s end })
while not S.Players.LocalPlayer do S.Players:GetPropertyChangedSignal("LocalPlayer"):Wait() end
local LP = S.Players.LocalPlayer
local Live = { Conns = {}, Alive = true, Start = os.clock() }
-- this script itself, so switching profiles can start it again in the same server (see App.Restart)
if type(debug) == "table" and type(debug.info) == "function" then Live.Main = debug.info(1, "f") end
local Con, Hash, D, Reg, Tele, App, AR, AB, UQ, SR, VS, RC, AA, GD = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
local function On(sig, fn) local c = sig:Connect(fn) table.insert(Live.Conns, c) return c end
-- what Eleven costs: its own work each frame (ms) and the requests it sends the game, over the last minute.
-- Shown on the About page and in Copy Report.
local Perf = { Buckets = {}, Cur = { T = 0, Worst = 0, Frames = 0, Sent = 0 }, CurAt = os.clock() }
function Perf.Roll()
	local now = os.clock()
	if now - Perf.CurAt >= 1 then
		table.insert(Perf.Buckets, Perf.Cur)
		if #Perf.Buckets > 60 then table.remove(Perf.Buckets, 1) end
		Perf.Cur = { T = 0, Worst = 0, Frames = 0, Sent = 0 }
		Perf.CurAt = now
	end
end
function Perf.Add(ms, frame)
	Perf.Roll()
	local c = Perf.Cur
	c.T += ms
	if frame then c.Frames += 1 end
	if ms > c.Worst then c.Worst = ms end
end
function Perf.Sent() Perf.Cur.Sent += 1 end
function Perf.Summary()
	local t, frames, worst, sent = 0, 0, 0, 0
	for _, b in ipairs(Perf.Buckets) do
		t += b.T
		frames += b.Frames
		sent += b.Sent
		if b.Worst > worst then worst = b.Worst end
	end
	local secs = #Perf.Buckets
	return { PerFrame = frames > 0 and t / frames or 0, PerSec = secs > 0 and t / secs or 0, Worst = worst, Sent = sent, Secs = secs }
end

--// ==========================================================
--// CONFIG  (saved in Eleven.json in the executor's workspace folder)
--// ==========================================================
local Cfg = {
	ToggleKey = "RightShift", UnloadKey = "End", TowerPics = true, Tags = true, Glow = true, SpyLog = false, AutoReplace = false, ReUpgrade = true, ReplaceSold = false,
	WaveSource = false, BaseSource = false, PlaceFormat = false, SellFormat = false, AutoAbility = false, AbilityOff = {},
	ARSkip = {}, LoadoutExtra = {}, Pinned = false, Page = "Home",
	Accent = "Lavender", UIScale = 1, Toasts = true, Sort = "Hash", UpgradeQueue = true, ChainAbilities = true, LoadAfterTeleport = true,
	AutoSkip = false, SkipMode = "all", SkipWaves = "", SkipFormat = false,
	LobbyWindow = true, LobbyPage = "Strategy", TagsAlways = false, GlowAlways = false,
	AutoOpen = true, WinPos = false, Zoomed = false, Tabs = {}, Scene = "Stars", Breathing = true, Calm = false,   -- the window
	Overlay = false, OverlayScale = 0, Launcher = true, LauncherPos = false,   -- the overlay (0: sized to fit your screen)
	AimCalls = false, AimMode = {}, RecordAll = false, RecordKeep = 25, MapPrints = {}, GuideRun = false, GuideUpgrade = false,
	ReplaceKey = "None", AbilityKey = "None", SkipKey = "None", QueueKey = "None", HudKey = "None",   -- keys you can add
	NewsSeen = "",   -- the version whose "New in" card you closed
}
local DEFAULTS = {}
for k, v in pairs(Cfg) do DEFAULTS[k] = type(v) == "table" and table.clone(v) or v end
-- options whose "off" value is false but whose real value is a table or a string
local FLEX = { WaveSource = "string", BaseSource = "string", PlaceFormat = "table", SellFormat = "table", SkipFormat = "table", Pinned = "table", AimCalls = "table", GuideRun = "table",
	WinPos = "table", Overlay = "table", LauncherPos = "table" }
local LISTS = { AbilityOff = true, ARSkip = true, LoadoutExtra = true }
local MAPS = { AimMode = true, MapPrints = true, Tabs = true }   -- text -> text
local Store = { File = "Eleven.json", OldFile = "PrismHolo.json" }
-- profiles: each keeps its own settings. Eleven.json is the "Main" profile's file and also keeps the shared settings
local Prof = {
	SHARED = {
		PlaceFormat = true, SellFormat = true, SkipFormat = true, WaveSource = true, BaseSource = true, AimCalls = true, MapPrints = true,   -- what Eleven learned about the game
		Pinned = true, Page = true, LobbyPage = true, Tabs = true, WinPos = true, Zoomed = true, Overlay = true, OverlayScale = true, LauncherPos = true,   -- where things are on screen
		ToggleKey = true, UnloadKey = true, ReplaceKey = true, AbilityKey = true, SkipKey = true, QueueKey = true, HudKey = true,   -- the keys
		NewsSeen = true,
	},
	MAX = 20, NAME_MAX = 32, NOTES_MAX = 400, Cur = "main",
}
Store.Can = typeof(writefile) == "function" and typeof(readfile) == "function" and typeof(isfile) == "function"
-- a hand-edited or broken settings file must never break Eleven: only values of the right type are taken
function Store.Accept(k, v)
	local def = DEFAULTS[k]
	if def == nil then return false end
	if FLEX[k] then return v == false or type(v) == FLEX[k] end
	if LISTS[k] then
		if type(v) ~= "table" then return false end
		for i, x in pairs(v) do if type(i) ~= "number" or type(x) ~= "string" then return false end end
		return true
	end
	if MAPS[k] then
		if type(v) ~= "table" then return false end
		for i, x in pairs(v) do if type(i) ~= "string" or type(x) ~= "string" then return false end end
		return true
	end
	return type(v) == type(def)
end
-- settings older versions had: dropped quietly (macro replay went in 1.15.0, auto join in 1.16.0, the side panel in 2.0.0)
Store.RETIRED = {
	ReplayWaves = true, AutoJoin = true, JoinPick = true, JoinDelay = true, JoinCalls = true, StatusHud = true, HudPos = true, GuidePos = true,
	Dock = true, PanelOpen = true, Tucked = true,
}
function Store.Load()
	if not Store.Can then return end
	-- rename the old PRISM settings file to Eleven.json (executors have no rename: copy, then delete)
	pcall(function()
		if not isfile(Store.File) and isfile(Store.OldFile) then
			writefile(Store.File, readfile(Store.OldFile))
			if isfile(Store.File) and typeof(delfile) == "function" then delfile(Store.OldFile) end
			Store.Renamed = true
		end
	end)
	local ok, err = pcall(function()
		local file = isfile(Store.File) and Store.File or (isfile(Store.OldFile) and Store.OldFile)
		if file then
			Store.Had = true   -- you've run Eleven before
			local data = S.HttpService:JSONDecode(readfile(file))
			if type(data) ~= "table" then error("not a settings table") end
			for k, v in pairs(data) do
				if Store.Accept(k, v) then Cfg[k] = v elseif not Store.RETIRED[k] then Store.Skipped = (Store.Skipped or 0) + 1 end
			end
		end
	end)
	if not ok then Store.LoadError = tostring(err) end
end
-- saves are batched: many quick changes (dragging, switching pages) write the file once
function Store.Flush()
	Store.Pending = false
	if not Store.Dirty then return end
	Store.Dirty = false
	if Store.Can then
		-- in the lobby the window shows other pages: keep the match page you were on for next time
		local data = Cfg
		if Live.Lobby and Store.MatchPage then
			data = table.clone(Cfg)
			data.Page = Store.MatchPage
		end
		local ok, err = pcall(function()
			if Prof.Cur == "main" then
				writefile(Store.File, S.HttpService:JSONEncode(data))
				return
			end
			-- another profile: its own settings go to its own file, the shared ones (formats, window, keys) stay in Eleven.json
			Prof.WriteCfg(Prof.Cur, data)
			local base = {}
			pcall(function()
				if isfile(Store.File) then
					local d = S.HttpService:JSONDecode(readfile(Store.File))
					if type(d) == "table" then base = d end
				end
			end)
			for k in pairs(Prof.SHARED) do if data[k] ~= nil then base[k] = data[k] end end
			writefile(Store.File, S.HttpService:JSONEncode(base))
		end)
		if not ok then Store.SaveError = tostring(err) end
	end
end
function Store.Save()
	Store.Dirty = true
	if not Store.Pending then
		Store.Pending = true
		task.delay(0.5, Store.Flush)
	end
end
Store.Load()

--// ----------------------------------------------------------
--// PROFILES  (Eleven/profiles.json lists them; each one's own settings are in Eleven/profiles/<id>.json)
--// ----------------------------------------------------------
Prof.Folder = typeof(makefolder) == "function"
Prof.IndexFile = Prof.Folder and "Eleven/profiles.json" or "Eleven_profiles.json"
function Prof.Path(id)
	if id == "main" then return Store.File end
	return (Prof.Folder and "Eleven/profiles/" or "Eleven_profile_") .. id .. ".json"
end
function Prof.Dirs()
	if Prof.Folder and not Prof.MadeDirs then
		Prof.MadeDirs = true
		pcall(makefolder, "Eleven")
		pcall(makefolder, "Eleven/profiles")
	end
end
-- at most n characters (not bytes: names can have emoji or accents)
function Prof.Cut(s, n)
	local ok, len = pcall(utf8.len, s)
	if ok and len then
		if len <= n then return s end
		return string.sub(s, 1, utf8.offset(s, n + 1) - 1)
	end
	return string.sub(s, 1, n)
end
function Prof.CleanName(s)
	if type(s) ~= "string" then return nil end
	s = string.gsub(string.gsub(s, "%c", " "), "%s+", " ")
	s = string.match(s, "^%s*(.-)%s*$") or ""
	if s == "" then return nil end
	return Prof.Cut(s, Prof.NAME_MAX)
end
function Prof.Own(k) return DEFAULTS[k] ~= nil and not Prof.SHARED[k] end
-- a hand-edited or broken profiles file never breaks Eleven: what's valid is kept, Main always exists
function Prof.Clean(data)
	local idx = { Version = 1, Active = "main", List = {}, Accounts = {}, Names = {} }
	local seen = {}
	local now = os.time()
	if type(data) == "table" and type(data.List) == "table" then
		for _, e in ipairs(data.List) do
			if type(e) == "table" and type(e.Id) == "string" and #e.Id <= 24 and string.match(e.Id, "^[%w_]+$") and not seen[e.Id] and #idx.List < Prof.MAX then
				seen[e.Id] = true
				local function n(v) return math.max(0, math.floor(tonumber(v) or 0)) end
				table.insert(idx.List, {
					Id = e.Id, Name = Prof.CleanName(e.Name) or (e.Id == "main" and "Main" or "Profile"),
					Notes = type(e.Notes) == "string" and Prof.Cut(e.Notes, Prof.NOTES_MAX) or "",
					Created = n(e.Created) > 0 and n(e.Created) or now, LastUsed = n(e.LastUsed), Uses = n(e.Uses), Matches = n(e.Matches),
					LastJob = type(e.LastJob) == "string" and e.LastJob or nil,
				})
			end
		end
	end
	if not seen.main then
		table.insert(idx.List, 1, { Id = "main", Name = "Main", Notes = "", Created = now, LastUsed = 0, Uses = 0, Matches = 0 })
		seen.main = true
	end
	if type(data) == "table" then
		if type(data.Active) == "string" and seen[data.Active] then idx.Active = data.Active end
		if type(data.Accounts) == "table" then
			for uid, id in pairs(data.Accounts) do
				if type(uid) == "string" and string.match(uid, "^%-?%d+$") and type(id) == "string" and seen[id] then idx.Accounts[uid] = id end
			end
		end
		if type(data.Names) == "table" then
			for uid, nm in pairs(data.Names) do
				if type(uid) == "string" and idx.Accounts[uid] and type(nm) == "string" then idx.Names[uid] = Prof.Cut(nm, 40) end
			end
		end
	end
	return idx
end
function Prof.Read()
	local data
	if Store.Can then
		local ok, err = pcall(function()
			if isfile(Prof.IndexFile) then data = S.HttpService:JSONDecode(readfile(Prof.IndexFile)) end
		end)
		if not ok then Prof.LoadError = tostring(err) end
	end
	if data == nil and Prof.Idx then return Prof.Idx end   -- no file (or no file functions): what this copy already has
	return Prof.Clean(data)
end
function Prof.Write(idx)
	Prof.Idx = idx
	if not Store.Can then return false end
	Prof.Dirs()
	local ok, err = pcall(function() writefile(Prof.IndexFile, S.HttpService:JSONEncode(idx)) end)
	if not ok then Prof.SaveError = tostring(err) end
	return ok
end
-- every change reads the file again first, so two Roblox windows (two accounts) don't undo each other's changes
function Prof.Edit(fn)
	local idx = Prof.Read()
	local a, b = fn(idx)
	Prof.Write(idx)
	return a, b
end
function Prof.Find(idx, id)
	for i, e in ipairs(idx.List) do if e.Id == id then return e, i end end
	return nil
end
function Prof.Get(id) return Prof.Idx and Prof.Find(Prof.Idx, id or Prof.Cur) end
function Prof.UserKey() return tostring(LP.UserId) end
-- the profile this Roblox account always opens with, if you set one
function Prof.LinkOf() return Prof.Idx and Prof.Idx.Accounts[Prof.UserKey()] end
-- one profile's own settings (the defaults for anything it never saved)
function Prof.Defaults()
	local out = {}
	for k, v in pairs(DEFAULTS) do if Prof.Own(k) then out[k] = type(v) == "table" and table.clone(v) or v end end
	return out
end
function Prof.ReadCfg(id)
	if id == Prof.Cur then return Cfg end
	local out = Prof.Defaults()
	if Store.Can then
		pcall(function()
			local f = Prof.Path(id)
			if not isfile(f) then return end
			local data = S.HttpService:JSONDecode(readfile(f))
			if type(data) ~= "table" then return end
			for k, v in pairs(data) do if Prof.Own(k) and Store.Accept(k, v) then out[k] = v end end
		end)
	end
	return out
end
function Prof.WriteCfg(id, values)
	if id == "main" or not Store.Can then return false end   -- Main's settings are written with Eleven.json itself
	Prof.Dirs()
	local data = {}
	for k, v in pairs(values) do if Prof.Own(k) then data[k] = v end end
	local ok, err = pcall(function() writefile(Prof.Path(id), S.HttpService:JSONEncode(data)) end)
	if not ok then Store.SaveError = tostring(err) end
	return ok
end
-- at start: this account's profile if you linked one, otherwise the one you picked last
function Prof.Boot()
	local uid = Prof.UserKey()
	Prof.Edit(function(idx)
		local want = idx.Accounts[uid] or idx.Active
		local e = Prof.Find(idx, want)
		if not e then want, e = "main", Prof.Find(idx, "main") end
		if want ~= "main" then
			-- Eleven.json gave the shared settings: the profile's own ones replace everything else
			for k, v in pairs(Prof.ReadCfg(want)) do Cfg[k] = v end
		end
		Prof.Cur = want
		e.LastUsed = os.time()
		e.Uses += 1
		if idx.Accounts[uid] then idx.Names[uid] = LP.Name end
	end)
end
-- one more match played with this profile (once per server, even if Eleven starts again in it)
function Prof.CountMatch()
	Prof.Edit(function(idx)
		local e = Prof.Find(idx, Prof.Cur)
		if e and e.LastJob ~= game.JobId then
			e.Matches += 1
			e.LastJob = game.JobId
		end
	end)
end
function Prof.UniqueName(idx, name, skipId)
	local base, n = name, 1
	local function taken(s)
		for _, e in ipairs(idx.List) do if e.Id ~= skipId and string.lower(e.Name) == string.lower(s) then return true end end
		return false
	end
	while taken(name) and n < 99 do
		n += 1
		name = Prof.Cut(base, Prof.NAME_MAX - #tostring(n) - 1) .. " " .. n
	end
	return name
end
function Prof.NewId(idx)
	for _ = 1, 40 do
		local ok, guid = pcall(function() return S.HttpService:GenerateGUID(false) end)
		local id = "p" .. string.lower(string.sub(string.gsub(ok and guid or tostring(math.random(1e8, 9e8)), "[^%w]", ""), 1, 8))
		if not Prof.Find(idx, id) then return id end
	end
	return "p" .. os.time() .. math.random(100, 999)
end
-- a new profile: the defaults, or a copy of another profile's settings. Returns its id, or nil and why not
function Prof.Create(name, fromId)
	if not Store.Can then return nil, "This executor can't save files, so it can't keep profiles." end
	local values
	if fromId then
		values = Prof.ReadCfg(fromId)
		if values == Cfg then values = table.clone(Cfg) end
	else
		values = Prof.Defaults()
	end
	return Prof.Edit(function(idx)
		if #idx.List >= Prof.MAX then return nil, "You already have " .. Prof.MAX .. " profiles. Delete one first." end
		local src = fromId and Prof.Find(idx, fromId)
		local clean = Prof.CleanName(name) or (src and Prof.Cut(src.Name, Prof.NAME_MAX - 5) .. " copy") or "New profile"
		local id = Prof.NewId(idx)
		if not Prof.WriteCfg(id, values) then return nil, "Couldn't save the new profile (" .. tostring(Store.SaveError) .. ")." end
		local now = os.time()
		table.insert(idx.List, { Id = id, Name = Prof.UniqueName(idx, clean), Notes = "", Created = now, LastUsed = 0, Uses = 0, Matches = 0 })
		return id
	end)
end
function Prof.Rename(id, name)
	local clean = Prof.CleanName(name)
	if not clean then return nil, "Type a name first." end
	return Prof.Edit(function(idx)
		local e = Prof.Find(idx, id)
		if not e then return nil, "That profile isn't there any more." end
		e.Name = Prof.UniqueName(idx, clean, id)
		return e.Name
	end)
end
function Prof.SetNotes(id, text)
	return Prof.Edit(function(idx)
		local e = Prof.Find(idx, id)
		if not e then return nil end
		e.Notes = Prof.Cut(string.gsub(tostring(text or ""), "\r", ""), Prof.NOTES_MAX)
		return e.Notes
	end)
end
function Prof.Delete(id)
	if id == "main" then return nil, "Main can't be deleted. You can rename it." end
	if id == Prof.Cur then return nil, "Switch to another profile before deleting this one." end
	local ok = Prof.Edit(function(idx)
		local _, i = Prof.Find(idx, id)
		if i then table.remove(idx.List, i) end
		if idx.Active == id then idx.Active = "main" end
		for uid, pid in pairs(idx.Accounts) do
			if pid == id then
				idx.Accounts[uid] = nil
				idx.Names[uid] = nil
			end
		end
		return true
	end)
	if Store.Can and typeof(delfile) == "function" then pcall(function() if isfile(Prof.Path(id)) then delfile(Prof.Path(id)) end end) end
	return ok
end
-- always open with the profile in use on this Roblox account (on) / with the one picked last (off)
function Prof.Link(on)
	local uid = Prof.UserKey()
	Prof.Edit(function(idx)
		if on then
			idx.Accounts[uid] = Prof.Cur
			idx.Names[uid] = LP.Name
		else
			idx.Accounts[uid] = nil
			idx.Names[uid] = nil
		end
	end)
end
-- the profile Eleven opens with next; App.Restart then starts it
function Prof.Pick(id)
	local uid = Prof.UserKey()
	return Prof.Edit(function(idx)
		if not Prof.Find(idx, id) then return nil, "That profile isn't there any more." end
		idx.Active = id
		if idx.Accounts[uid] then
			idx.Accounts[uid] = id   -- this account follows what you pick on it
			idx.Names[uid] = LP.Name
		end
		return true
	end)
end
pcall(Prof.Boot)
if not Prof.Idx then Prof.Idx = Prof.Clean(nil) end

--// ==========================================================
--// THEME
--// ==========================================================
local function rgb(r, g, b) return Color3.fromRGB(r, g, b) end
local T = {
	-- the window's gradient, pop-ups, notifications
	WinTop = rgb(21, 18, 31), WinBot = rgb(11, 9, 18), Pop = rgb(22, 19, 31), Toast = rgb(20, 17, 29), Ink = rgb(13, 11, 20),
	White = Color3.new(1, 1, 1), Black = Color3.new(0, 0, 0), Lift = rgb(232, 227, 255),
	-- text
	Text = rgb(243, 241, 248), Sub = rgb(196, 190, 211), Muted = rgb(164, 158, 182), Faint = rgb(107, 101, 121), Nav = rgb(146, 141, 163),
	-- states
	Good = rgb(76, 195, 138), Warn = rgb(245, 181, 68), Bad = rgb(242, 107, 107), Info = rgb(90, 200, 255),
	-- name, accent, darker, lighter, text
	ACCENTS = {
		{ "Lavender", rgb(141, 127, 183), rgb(118, 100, 168), rgb(155, 135, 215), rgb(183, 169, 236) },
		{ "Neon", rgb(177, 78, 255), rgb(122, 43, 255), rgb(199, 125, 255), rgb(207, 160, 255) },
		{ "Cyan", rgb(56, 189, 248), rgb(14, 165, 233), rgb(125, 211, 252), rgb(125, 211, 252) },
		{ "Mint", rgb(45, 190, 150) }, { "Rose", rgb(240, 92, 138) }, { "RGB" },
	},
	OLD_ACCENTS = { Iris = "Lavender", Ocean = "Cyan", Sunset = "Rose" },   -- the colours before 2.0
	Seq = {},
}
-- see-through fills: { colour, transparency }. They sit on the window's gradient, so everything picks up its tint
T.Card, T.Raised, T.Hover, T.Track = { T.Lift, 0.955 }, { T.Lift, 0.93 }, { T.Lift, 0.905 }, { T.Lift, 0.86 }
T.Well, T.Rail = { rgb(5, 4, 10), 0.5 }, { rgb(6, 5, 11), 0.55 }
-- the accent colour and everything made from it
function T.Tint(a, deep, edge, glow)
	T.Accent, T.Deep, T.Edge, T.Glow = a, deep or a:Lerp(T.Black, 0.18), edge or a:Lerp(T.White, 0.22), glow or a:Lerp(T.White, 0.4)
	T.On = a.R * 0.3 + a.G * 0.59 + a.B * 0.11 > 0.58 and T.Ink or T.White   -- text on an accent button
	local key = ColorSequenceKeypoint.new
	T.Seq.Flow = ColorSequence.new({ key(0, T.Deep), key(0.55, a), key(1, T.Edge) })
	T.Seq.Hub = ColorSequence.new({ key(0, T.Glow), key(0.6, a), key(1, T.Deep) })
	T.Seq.Button = ColorSequence.new(a:Lerp(T.Deep, 0.5), T.Deep:Lerp(T.Black, 0.12))
end
function T.SetAccent(name)
	name = T.OLD_ACCENTS[name] or name
	local pick = T.ACCENTS[1]
	for _, a in ipairs(T.ACCENTS) do if a[1] == name then pick = a end end
	T.AccentName = pick[1]
	if pick[2] then T.Tint(pick[2], pick[3], pick[4], pick[5]) else T.Tint(Color3.fromHSV(0.7, 0.5, 0.95)) end   -- RGB: the loop moves it on
end
T.SetAccent(Cfg.Accent)
Cfg.Accent = T.AccentName
-- older names the engine code uses
T.Label, T.Sec, T.Ter, T.Dim = T.Text, T.Sub, T.Muted, T.Sub
T.Green, T.Yellow, T.Red, T.Cyan, T.Violet = T.Good, T.Warn, T.Bad, T.Info, rgb(167, 139, 250)
do
	local function face(weight) return Font.new("rbxasset://fonts/families/Montserrat.json", weight) end
	T.Regular, T.Font, T.Bold = face(Enum.FontWeight.Regular), face(Enum.FontWeight.Medium), face(Enum.FontWeight.SemiBold)
	T.Mono = Font.new("rbxasset://fonts/families/RobotoMono.json")
	local ok, wide = pcall(function() return Font.fromEnum(Enum.Font.Michroma) end)
	T.Wide = ok and wide or T.Bold
end
-- every hash maps to its own hue (golden-ratio spacing keeps neighbours distinct)
function T.HashColor(h)
	if h == nil then return rgb(120, 126, 160) end
	local n = tonumber(h)
	if not n then
		n = 0
		local s = tostring(h)
		for i = 1, #s do n = (n * 31 + string.byte(s, i)) % 1000003 end
	end
	return Color3.fromHSV((n * 0.61803398875) % 1, 0.55, 1)
end
function T.Hex(c) return string.format("#%02X%02X%02X", math.floor(c.R * 255 + 0.5), math.floor(c.G * 255 + 0.5), math.floor(c.B * 255 + 0.5)) end

-- things that follow the accent colour: painted now, and again when you pick another one.
-- Cards: every card, repainted when the animated background changes
local Theme = { Paints = {}, Cards = {} }
function Theme.Paint(inst, fn)
	Theme.Paints[inst] = Theme.Paints[inst] or {}
	table.insert(Theme.Paints[inst], fn)
	fn()
end
function Theme.Prune()
	for _, list in ipairs({ Theme.Paints, Theme.Cards }) do
		for inst in pairs(list) do if not inst.Parent then list[inst] = nil end end
	end
end
function Theme.Apply()
	Theme.Prune()
	for _, fns in pairs(Theme.Paints) do for _, fn in ipairs(fns) do pcall(fn) end end
end

--// ==========================================================
--// UI KIT
--// ==========================================================
local U = {}
-- Font takes a Font; BackgroundColor3 takes a colour or one of the fills above
function U.New(class, props, kids)
	local o = Instance.new(class)
	local parent
	if props then
		for k, v in pairs(props) do
			if k == "Parent" then parent = v
			elseif k == "Font" and typeof(v) == "Font" then o.FontFace = v
			elseif k == "BackgroundColor3" and type(v) == "table" then
				o.BackgroundColor3 = v[1]
				if props.BackgroundTransparency == nil then o.BackgroundTransparency = v[2] end
			else o[k] = v end
		end
		if props.BackgroundColor3 == T.Card then Theme.Cards[o] = true end
	end
	if kids then for _, c in ipairs(kids) do c.Parent = o end end
	if parent then o.Parent = parent end
	return o
end
function U.Corner(r) return U.New("UICorner", { CornerRadius = typeof(r) == "UDim" and r or UDim.new(0, r or 10) }) end
function U.Round(parent, r) U.Corner(r).Parent = parent return parent end
function U.Stroke(tr, col, th)
	return U.New("UIStroke", { Color = col or T.White, Transparency = tr or 0.92, Thickness = th or 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border })
end
function U.Pad(t, r, b, l)
	return U.New("UIPadding", { PaddingTop = UDim.new(0, t), PaddingRight = UDim.new(0, r or t), PaddingBottom = UDim.new(0, b or t), PaddingLeft = UDim.new(0, l or r or t) })
end
function U.List(dir, gap, ha, va)
	return U.New("UIListLayout", {
		FillDirection = dir or Enum.FillDirection.Vertical, Padding = UDim.new(0, gap or 6), SortOrder = Enum.SortOrder.LayoutOrder,
		HorizontalAlignment = ha or Enum.HorizontalAlignment.Left, VerticalAlignment = va or Enum.VerticalAlignment.Top,
	})
end
function U.Text(props)
	local class = props.Class or "TextLabel"
	props.Class = nil
	if props.BackgroundTransparency == nil and props.BackgroundColor3 == nil then props.BackgroundTransparency = 1 end
	props.BorderSizePixel = 0
	props.Font = props.Font or T.Font
	props.TextColor3 = props.TextColor3 or T.Text
	props.TextSize = props.TextSize or 13
	props.TextXAlignment = props.TextXAlignment or Enum.TextXAlignment.Left
	if props.TextTruncate == nil and not props.TextWrapped and not props.AutomaticSize then props.TextTruncate = Enum.TextTruncate.AtEnd end
	if class == "TextButton" then props.AutoButtonColor = false end
	return U.New(class, props)
end
function U.Frame(props)
	props.BorderSizePixel = 0
	if props.BackgroundTransparency == nil and props.BackgroundColor3 == nil then props.BackgroundTransparency = 1 end
	return U.New("Frame", props)
end
function U.Tween(o, t, p, style, dir)
	local ok, tw = pcall(function()
		local tw = S.TweenService:Create(o, TweenInfo.new(t, style or Enum.EasingStyle.Quint, dir or Enum.EasingDirection.Out), p)
		tw:Play()
		return tw
	end)
	if not ok then for k, v in pairs(p) do pcall(function() o[k] = v end) end end
	return ok and tw or nil
end
function U.Short(n)
	n = tonumber(n)
	if not n then return "–" end
	local a = math.abs(n)
	if a >= 1e9 then return string.format("%.2fB", n / 1e9) end
	if a >= 1e6 then return string.format("%.2fM", n / 1e6) end
	if a >= 1e4 then return string.format("%.1fk", n / 1e3) end
	if a >= 1e3 then
		local i = math.floor(n + 0.5)
		return string.format("%d,%03d", math.floor(i / 1000), i % 1000)
	end
	return tostring(math.floor(n + 0.5))
end
function U.Plural(n, one, many) return n .. " " .. (n == 1 and one or (many or one .. "s")) end
function U.Fmt(v)
	local t = typeof(v)
	if t == "number" then
		if v == math.floor(v) then return tostring(v) end
		return string.format("%.2f", v)
	elseif t == "string" then
		return '"' .. (#v > 28 and string.sub(v, 1, 28) .. ".." or v) .. '"'
	elseif t == "Vector3" then
		return string.format("(%d, %d, %d)", v.X, v.Y, v.Z)
	elseif t == "CFrame" then
		return string.format("CF(%d, %d, %d)", v.X, v.Y, v.Z)
	elseif t == "Instance" then
		return v.ClassName .. ":" .. v.Name
	elseif t == "table" then
		local n = 0
		for _ in pairs(v) do n += 1 if n > 99 then break end end
		return "{" .. n .. "}"
	end
	return tostring(v)
end
function U.Esc(s) return (string.gsub(tostring(s), "[<>&\"]", { ["<"] = "&lt;", [">"] = "&gt;", ["&"] = "&amp;", ['"'] = "&quot;" })) end
function U.Copy(s)
	local f = (typeof(setclipboard) == "function" and setclipboard) or (typeof(toclipboard) == "function" and toclipboard)
	if f and pcall(f, s) then
		App.Flash("Copied to clipboard", T.Good)
	else
		print(s)
		App.Flash("No clipboard on this executor - printed to the console (F9)", T.Warn)
	end
end
function U.TextWidth(text, size, font)
	local ok, v = pcall(function() return S.TextService:GetTextSize(text, size, font, Vector2.new(2000, 100)).X end)
	return ok and v or #text * size * 0.55
end
function U.Safe(label, cb, ...)
	local ok, err = pcall(cb, ...)
	if not ok then Con.Log("WARN", label .. " failed: " .. tostring(err)) end
end
function U.Ago(t)
	local d = math.max(0, os.clock() - t)
	if d < 5 then return "now" end
	if d < 60 then return math.floor(d) .. "s" end
	if d < 3600 then return math.floor(d / 60) .. "m" end
	return math.floor(d / 3600) .. "h"
end

-- where Eleven's windows go: the executor's hidden folder, else CoreGui, else PlayerGui
function App.Parent()
	if typeof(gethui) == "function" then
		local ok, h = pcall(gethui)
		if ok and typeof(h) == "Instance" then return h end
	end
	local probe = Instance.new("Folder")
	local ok = pcall(function() probe.Parent = S.CoreGui end)
	probe:Destroy()
	if ok then return S.CoreGui end
	return LP:WaitForChild("PlayerGui")
end

--// ==========================================================
--// WHERE AM I  (only Tower Defense X, and only in a match)
--// ==========================================================
-- TDX is one Roblox game (universe 3541611379) with a lobby place and match places. Eleven only has work to do
-- in a match: anywhere else it doesn't load, it just says why.
local PLACE = { Universe = 3541611379, Lobby = 9503261072, Match = 11739766412 }
local function Notice(title, msg)
	print("[Eleven] " .. VERSION .. "  ·  " .. msg)
	local shown = pcall(function()
		local host = App.Parent()
		local old = host:FindFirstChild("ElevenLobby")
		if old then old:Destroy() end
		local gui = U.New("ScreenGui", { Name = "ElevenLobby", ResetOnSpawn = false, IgnoreGuiInset = true, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 62 })
		local col = T.Accent
		local f = U.Frame({ Parent = gui, BackgroundColor3 = T.Pop, BackgroundTransparency = 0.04, AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, 360, 0, 16), Size = UDim2.fromOffset(330, 62), ClipsDescendants = true })
		U.Corner(12).Parent = f
		U.Stroke(0.88).Parent = f
		local logo = U.Frame({ Parent = f, BackgroundColor3 = col, BackgroundTransparency = 0, Position = UDim2.new(0, 14, 0.5, -15), Size = UDim2.fromOffset(30, 30) })
		U.Corner(9).Parent = logo
		U.Text({ Parent = logo, Text = "11", Font = T.Bold, TextSize = 14, TextColor3 = T.White, TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.fromScale(1, 1) })
		U.Text({ Parent = f, Text = title, Font = T.Bold, TextSize = 13, TextColor3 = T.Text, Position = UDim2.fromOffset(56, 10), Size = UDim2.new(1, -70, 0, 16) })
		U.Text({ Parent = f, Text = msg, Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, TextWrapped = true, TextYAlignment = Enum.TextYAlignment.Top,
			Position = UDim2.fromOffset(56, 28), Size = UDim2.new(1, -70, 0, 30) })
		local bar = U.Frame({ Parent = f, BackgroundColor3 = col, BackgroundTransparency = 0.3, AnchorPoint = Vector2.new(0, 1), Position = UDim2.fromScale(0, 1), Size = UDim2.new(1, 0, 0, 2) })
		gui.Parent = host
		U.Tween(f, 0.35, { Position = UDim2.new(1, -16, 0, 16) }, Enum.EasingStyle.Back)
		U.Tween(bar, 8, { Size = UDim2.new(0, 0, 0, 2) }, Enum.EasingStyle.Linear)
		task.delay(8, function()
			U.Tween(f, 0.3, { Position = UDim2.new(1, 360, 0, 16) })
			task.wait(0.35)
			gui:Destroy()
		end)
	end)
	if not shown then
		pcall(function() S.StarterGui:SetCore("SendNotification", { Title = "Eleven", Text = msg, Duration = 8 }) end)
	end
end
-- many executors don't run auto-execute again after a teleport (lobby -> match -> lobby), so Eleven asks the
-- executor to start it again in the next place. Once per server; the copy that starts there does the same
App.SOURCE = "https://raw.githubusercontent.com/ElevenSoul/ElevenTDX/main/Eleven.lua"
function App.QueueTeleport()
	if not Cfg.LoadAfterTeleport then return false end
	if G.ElevenQueued ~= nil and G.ElevenQueued == game.JobId then return true end
	local q
	for _, f in ipairs({
		function() return queue_on_teleport end,
		function() return queueonteleport end,
		function() return syn and syn.queue_on_teleport end,
		function() return fluxus and fluxus.queue_on_teleport end,
	}) do
		local ok, fn = pcall(f)
		if ok and typeof(fn) == "function" then q = fn break end
	end
	if not q then return false end
	local ok, err = pcall(q, 'loadstring(game:HttpGet("' .. App.SOURCE .. '"))()')
	if ok then G.ElevenQueued = game.JobId else print("[Eleven] couldn't queue for the next teleport: " .. tostring(err)) end
	return ok
end
-- start Eleven again in this server, with the profile you just picked: this same script again if the executor
-- allows it, otherwise the latest one from GitHub. False if neither works (then nothing was stopped)
function App.Restart()
	Store.Dirty = true
	pcall(Store.Flush)
	local fn = Live.Main
	if typeof(fn) ~= "function" then
		local ok, f = pcall(function() return loadstring(game:HttpGet(App.SOURCE)) end)
		if ok and typeof(f) == "function" then fn = f end
	end
	if typeof(fn) ~= "function" then return false end
	G.ElevenRestart = { T = os.clock(), Job = game.JobId }
	G.ElevenBooting = nil
	G.ElevenLobbyNoticed = nil
	task.defer(function()
		if G.Eleven and G.Eleven.Unload then pcall(G.Eleven.Unload) end
		fn()
	end)
	return true
end
if not (game.GameId == PLACE.Universe or game.PlaceId == PLACE.Lobby or game.PlaceId == PLACE.Match) then
	G.ElevenBooting = nil
	Notice("Eleven  ·  Not Tower Defense X", "Eleven only runs in Tower Defense X, so it didn't load in this game.")
	return
end
-- in the lobby Eleven shows the window with guides, macros, profiles and settings, and does no match work.
-- Settings > General > "Run in the lobby" off: only a notice
if game.PlaceId == PLACE.Lobby then
	local queued = App.QueueTeleport()
	if not Cfg.LobbyWindow then
		G.ElevenBooting = nil
		-- auto-execute and the queued copy can both run here: one notice per server is enough
		if G.ElevenLobbyNoticed ~= nil and G.ElevenLobbyNoticed == game.JobId then return end
		G.ElevenLobbyNoticed = game.JobId
		if queued then
			Notice("Eleven  ·  In the lobby", "Eleven only runs in a match. It will start by itself when you join one.")
		else
			Notice("Eleven  ·  In the lobby", "Eleven only runs in a match, so it didn't load here. Run it again once you're in one.")
		end
		return
	end
	Live.Lobby = true
	Store.MatchPage, Cfg.Page = Cfg.Page, Cfg.LobbyPage
else
	pcall(App.QueueTeleport)   -- back to the lobby after this match, then into the next one
	pcall(Prof.CountMatch)
end

-- give your character and the game's own scripts 5 seconds to load in before Eleven starts. A run in the middle
-- of a match (you've been in the server a while) starts straight away.
do
	local okT, up = pcall(time)
	local r = G.ElevenRestart   -- started again for a profile switch: no need to wait
	G.ElevenRestart = nil
	Live.Restarted = type(r) == "table" and r.Job == game.JobId and os.clock() - r.T < 30
	if not (Live.Restarted or (okT and type(up) == "number" and up > 30)) then
		print("[Eleven] " .. VERSION .. "  ·  starting in 5 seconds")
		task.wait(5)
	end
	Live.Start = os.clock()
	print("[Eleven] " .. VERSION .. "  ·  starting")
end
-- if something breaks while Eleven starts, say so instead of failing silently (the error itself is in the F9 console)
task.delay(30, function()
	if Live.Alive and not Live.Booted then
		G.ElevenBooting = nil
		Notice("Eleven  ·  Didn't start", "Something went wrong while Eleven was starting. Press F9 and look for red lines that mention Eleven.")
	end
end)
--// ==========================================================
--// TOWER GEOMETRY / OWNERSHIP
--// ==========================================================
D.Containers = {}   -- [Instance] = why it was trusted
D.NAMES = {
	towers = true, placedtowers = true, playertowers = true, activetowers = true, towerfolder = true,
	units = true, placedunits = true, defenses = true, defences = true, structures = true,
}
D.NEVER = {
	enemies = true, enemy = true, mobs = true, mob = true, npcs = true, npc = true, zombies = true, bosses = true,
	projectiles = true, bullets = true, effects = true, vfx = true, fx = true, debris = true, ghost = true,
	preview = true, previews = true, placement = true, waypoints = true, nodes = true, path = true, paths = true,
	map = true, lobby = true, lighting = true, terrain = true, camera = true, spawns = true, shop = true,
}
D.BLOCK = { "preview", "ghost", "shop", "display", "enemy", "placement", "spawn", "path" }

function D.Never(i)
	local l = string.lower(i.Name)
	if D.NEVER[l] then return true end
	return string.find(l, "enem", 1, true) ~= nil
end
function D.PlayerByKey(key)
	if key == nil then return nil end
	local s = tostring(key)
	for _, p in ipairs(S.Players:GetPlayers()) do
		if s == p.Name or s == tostring(p.UserId) or s == p.DisplayName then return p end
	end
	return nil
end
function D.Resolve(v)
	if typeof(v) == "Instance" then
		if v:IsA("Player") then return v end
		if v:IsA("Model") then return S.Players:GetPlayerFromCharacter(v) end
		return D.PlayerByKey(v.Name)
	end
	return D.PlayerByKey(v)
end
function D.OwnerWord(k)
	local l = string.lower(k)
	return string.find(l, "owner", 1, true) or string.find(l, "player", 1, true) or string.find(l, "placer", 1, true)
		or string.find(l, "creator", 1, true) or l == "user" or l == "userid"
end
function D.Owner(inst)
	for k, v in pairs(inst:GetAttributes()) do
		if D.OwnerWord(k) then local p = D.Resolve(v) if p then return p end end
	end
	for _, c in ipairs(inst:GetChildren()) do
		if c:IsA("ValueBase") and D.OwnerWord(c.Name) then
			local ok, v = pcall(function() return c.Value end)
			local p = ok and D.Resolve(v)
			if p then return p end
		end
	end
	local a = inst.Parent
	while a and a ~= workspace do
		local p = D.PlayerByKey(a.Name)
		if p then return p end
		a = a.Parent
	end
	return nil
end
function D.HasParts(m) return m:IsA("BasePart") or m:FindFirstChildWhichIsA("BasePart", true) ~= nil end
function D.Pivot(m)
	local ok, cf = pcall(m.GetPivot, m)
	return ok and cf.Position or nil
end
function D.Size(m)
	if m:IsA("BasePart") then return m.Size.Magnitude end
	local ok, s = pcall(m.GetExtentsSize, m)
	return ok and s.Magnitude or 0
end
function D.Candidate(m)
	if not (m:IsA("Model") or m:IsA("BasePart")) then return false end
	if m:IsA("Model") and S.Players:GetPlayerFromCharacter(m) then return false end
	if D.Never(m) or not D.HasParts(m) then return false end
	return D.Size(m) <= 90
end
function D.Grouping(i) -- a per-player sub-folder inside a tower folder
	if not D.PlayerByKey(i.Name) then return false end
	return i:IsA("Folder") or (i:IsA("Model") and not i:FindFirstChildWhichIsA("BasePart"))
end
function D.ContainerLike(i)
	if i == workspace or i:IsA("Folder") or D.Containers[i] then return true end
	if i:IsA("Model") and not i:FindFirstChildWhichIsA("BasePart") then
		local n = 0
		for _, c in ipairs(i:GetChildren()) do
			if c:IsA("Model") then n += 1 if n >= 2 then return true end end
		end
	end
	return false
end
-- climb from any clicked part up to the object that sits directly in a container
function D.TowerFrom(inst)
	if not inst or inst:IsA("Terrain") or not inst:IsDescendantOf(workspace) then return nil end
	local node = inst
	while node.Parent and not D.ContainerLike(node.Parent) do node = node.Parent end
	if not (node:IsA("Model") or node:IsA("BasePart")) then return nil end
	if node:IsA("Model") and S.Players:GetPlayerFromCharacter(node) then return nil end
	return node
end
function D.Learn(container, why)
	if not container or container == workspace or not container:IsDescendantOf(workspace) then return end
	if D.Grouping(container) and container.Parent ~= workspace then
		container = container.Parent   -- towers grouped per player: trust the parent folder
	end
	if not D.Containers[container] then
		D.Containers[container] = why
		Con.Log("SCAN", "tower folder: " .. container:GetFullName() .. "  [" .. why .. "]")
	end
end
function D.PathArray(inst)
	local parts = {}
	local n = inst
	while n and n ~= workspace do table.insert(parts, 1, n.Name) n = n.Parent end
	return parts
end
function D.FromPath(arr)
	local n = workspace
	for _, name in ipairs(arr) do
		n = n:FindFirstChild(name)
		if not n then return nil end
	end
	return n
end
-- finds containers by name and by "most children carry a hash"
function D.Scan()
	for c in pairs(D.Containers) do if not c.Parent then D.Containers[c] = nil end end
	if type(Cfg.Pinned) == "table" then
		local p = D.FromPath(Cfg.Pinned)
		if p then D.Containers[p] = "pinned" end
	end
	local function walk(node, depth)
		for _, c in ipairs(node:GetChildren()) do
			if (c:IsA("Folder") or c:IsA("Model")) and c ~= workspace.CurrentCamera and not D.Never(c)
				and not S.Players:GetPlayerFromCharacter(c) then
				local l = string.lower(c.Name)
				local byName = D.NAMES[l]
				if not byName and c:IsA("Folder") and string.find(l, "tower", 1, true) then
					byName = true
					for _, w in ipairs(D.BLOCK) do if string.find(l, w, 1, true) then byName = false break end end
				end
				if byName then D.Learn(c, "name") end
				local kids = c:GetChildren()
				if not D.Containers[c] and #kids > 0 and #kids <= 400 then
					local models, hashed = 0, 0
					for _, k in ipairs(kids) do
						if k:IsA("Model") then
							models += 1
							if Hash.FromInstance(k) ~= nil and D.HasParts(k) then hashed += 1 end
							if models >= 30 then break end
						end
					end
					if hashed >= 1 and hashed >= models * 0.6 then D.Learn(c, "hash-names") end
				end
				if depth < 3 and D.ContainerLike(c) then walk(c, depth + 1) end
			end
		end
	end
	pcall(walk, workspace, 1)
	for _, tag in ipairs(S.CollectionService:GetAllTags()) do
		if string.find(string.lower(tag), "tower", 1, true) then
			for _, i in ipairs(S.CollectionService:GetTagged(tag)) do
				if i:IsDescendantOf(workspace) and i.Parent then D.Learn(i.Parent, "tag:" .. tag) end
			end
		end
	end
end

--// ==========================================================
--// HASH ENGINE
--// Stateless: nothing is bound to a model. Every refresh the tower list is rebuilt from
--// the game's own data (its tower list / tower objects) plus the tower folders, then filtered.
--// An upgrade that swaps a model simply shows up as the new model on the next refresh.
--// ==========================================================
Hash.Sources = {}        -- module functions like TowerClass.GetTowers()  { Fn, Mod, Name }
Hash.Registries = {}     -- the game's own tower tables, found once with getgc  { T }
Hash.Metas = {}          -- metatables of tower objects (fallback sweep)
Hash.Swept = {}          -- tower objects from the last fallback sweep
Hash.Snap = {}           -- [Model] = { Hash, Src, Mine, Obj }  rebuilt every refresh
Hash.Mine = {}           -- [tostring(hash)] = true, only from the optional remote log
Hash.LastDeep = -math.huge
Hash.Stats = { Spy = "off", Calls = 0, Gc = 0, Module = 0, Registry = 0, Live = 0 }
Hash.KEYS = {
	hash = true, towerhash = true, towerid = true, uid = true, guid = true, id = true, serverid = true,
	netid = true, entityid = true, uniqueid = true, towerindex = true, towerkey = true,
}
Hash.FIELD_KEYS = { "Hash", "hash", "TowerHash", "TowerId", "Id", "ID", "id", "Uid", "UID", "Guid", "GUID", "Index" }
Hash.MODEL_KEYS = { "Character", "Model", "TowerModel", "CharacterModel", "Instance", "Object", "Rig", "Visual", "Tower", "Body" }
Hash.TOWER_WORDS = { "level", "upgrade", "owner", "range", "tower", "target", "ability", "sell", "spawncframe", "placed" }
Hash.ENEMY_WORDS = { "progress", "waypoint", "node", "walk", "reward", "bounty", "enemy", "mob", "pathindex" }
Hash.WATCH = { "tower", "sell", "upgrade", "ability", "target", "query", "place", "skip", "vote" }

function Hash.KeyLike(name)
	local l = string.lower(name)
	return Hash.KEYS[l] or string.find(l, "hash", 1, true) ~= nil
end
function Hash.Valid(v) return type(v) == "number" or (type(v) == "string" and v ~= "" and #v <= 64) end
function Hash.Looks(v)
	if type(v) == "number" then return true end
	return type(v) == "string" and #v >= 6 and #v <= 64 and string.match(v, "^[%w%-{}_]+$") ~= nil and string.find(v, "%d") ~= nil
end
function Hash.Same(a, b) return a ~= nil and b ~= nil and tostring(a) == tostring(b) end
function Hash.FromInstance(inst)
	for k, v in pairs(inst:GetAttributes()) do
		if Hash.KeyLike(k) and Hash.Valid(v) then return v, "attr:" .. k end
	end
	for _, c in ipairs(inst:GetChildren()) do
		if c:IsA("ValueBase") and Hash.KeyLike(c.Name) then
			local ok, v = pcall(function() return c.Value end)
			if ok and Hash.Valid(v) then return v, "value:" .. c.Name end
		end
	end
	local n = inst.Name
	local num = tonumber(n)
	if num then return num, "name" end
	if #n >= 12 and string.match(n, "^[%x%-{}]+$") and string.find(n, "%d") then return n, "name(guid)" end
	return nil
end
function Hash.Get(m)
	local s = Hash.Snap[m]
	if s and s.Hash ~= nil then return s.Hash, s.Src end
	return Hash.FromInstance(m)
end
function Hash.KeyOf(t)
	for _, k in ipairs(Hash.FIELD_KEYS) do
		local v = rawget(t, k)
		if Hash.Valid(v) then return v, k end
	end
	return nil
end
function Hash.IsWorldModel(v)
	return typeof(v) == "Instance" and v:IsA("Model") and v:IsDescendantOf(workspace) and not S.Players:GetPlayerFromCharacter(v)
end
function Hash.ModelIn(t, depth)
	depth = depth or 0
	for _, k in ipairs(Hash.MODEL_KEYS) do
		local v = rawget(t, k)
		if Hash.IsWorldModel(v) then return v end
		if depth < 1 and type(v) == "table" then
			local m = Hash.ModelIn(v, depth + 1)
			if m then return m end
			for _, fn in ipairs({ "GetCharacterModel", "GetModel" }) do
				local okf, f = pcall(function() return v[fn] end)
				if okf and type(f) == "function" then
					local ok, r = pcall(f, v)
					if ok and Hash.IsWorldModel(r) then return r end
				end
			end
		end
	end
	if depth == 0 then
		local n = 0
		for _, v in next, t do
			n += 1
			if n > 48 then break end
			if Hash.IsWorldModel(v) then return v end
		end
	end
	return nil
end
-- positive = looks like a tower object, negative = looks like an enemy
function Hash.TowerScore(t)
	local s, n = 0, 0
	for k in next, t do
		n += 1
		if n > 64 then break end
		if type(k) == "string" then
			local l = string.lower(k)
			for _, w in ipairs(Hash.TOWER_WORDS) do if string.find(l, w, 1, true) then s += 1 break end end
			for _, w in ipairs(Hash.ENEMY_WORDS) do if string.find(l, w, 1, true) then s -= 2 break end end
		end
	end
	return s
end
-- is this a client tower object? returns its model and hash
function Hash.IsTowerObj(v, needHash, score)
	if type(v) ~= "table" then return nil end
	local ok, h = pcall(Hash.KeyOf, v)
	if not ok then return nil end
	if needHash and h == nil then return nil end
	local okm, m = pcall(Hash.ModelIn, v)
	if not okm or not m then return nil end
	if score then
		local oks, s = pcall(Hash.TowerScore, v)
		if not oks or s <= 0 then return nil end
		local a = m.Parent
		while a and a ~= workspace do
			if D.Never(a) then return nil end
			a = a.Parent
		end
	end
	return m, h
end
function Hash.ObjMine(obj)
	if rawget(obj, "OwnedByLocalPlayer") == true then return true end
	for _, k in ipairs({ "Owner", "OwnerId", "OwnerUserId", "PlayerId", "UserId", "Player", "OwnerName" }) do
		if D.Resolve(rawget(obj, k)) == LP then return true end
	end
	return false
end
function Hash.ObjName(obj)
	for _, k in ipairs({ "Type", "TowerType", "TowerName", "Name", "DisplayName", "UnitName" }) do
		local v = rawget(obj, k)
		if type(v) == "string" and v ~= "" then return v end
	end
	return nil
end
function Hash.ObjLevel(obj)
	for _, k in ipairs({ "Level", "UpgradeLevel", "Tier", "CurrentLevel" }) do
		local v = rawget(obj, k)
		if type(v) == "number" then return tostring(v) end
	end
	for k, v in next, obj do
		if type(k) == "string" and type(v) == "table" and string.find(string.lower(k), "level", 1, true) then
			local okf, f = pcall(function() return v.GetLevelOnPath end)
			if okf and type(f) == "function" then
				local ok1, a = pcall(f, v, 1)
				local ok2, b = pcall(f, v, 2)
				if ok1 and type(a) == "number" then
					return (ok2 and type(b) == "number") and (a .. " | " .. b) or tostring(a)
				end
			end
			for _, lk in ipairs({ "Level", "CurrentLevel" }) do
				local lv = rawget(v, lk)
				if type(lv) == "number" then return tostring(lv) end
			end
			local okg, g = pcall(function() return v.GetLevel end)
			if okg and type(g) == "function" then
				local ok, r = pcall(g, v)
				if ok and type(r) == "number" then return tostring(r) end
			end
		end
	end
	return nil
end

--// ----------------------------------------------------------
--// SNAPSHOT  (runs every refresh; cheap - only reads the tables found by the deep scan)
--// ----------------------------------------------------------
function Hash.Take(out, obj, key, src, score)
	local m, h = Hash.IsTowerObj(obj, false, score)
	if not m or out[m] then return end
	if h == nil and Hash.Valid(key) then h = key end
	local okM, mine = pcall(Hash.ObjMine, obj)
	out[m] = { Hash = h, Src = src, Mine = okM and mine or false, Obj = obj }
end
function Hash.Snapshot()
	local out = {}
	for _, s in ipairs(Hash.Sources) do
		local ok, list = pcall(s.Fn)
		if not (ok and type(list) == "table") then ok, list = pcall(s.Fn, s.Mod) end
		if ok and type(list) == "table" then
			for k, o in pairs(list) do Hash.Take(out, o, k, s.Name, false) end
		end
	end
	for _, r in ipairs(Hash.Registries) do
		for k, o in pairs(r.T) do Hash.Take(out, o, k, "game list", true) end
	end
	for _, o in ipairs(Hash.Swept) do Hash.Take(out, o, nil, "game object", true) end
	local n = 0
	for _ in pairs(out) do n += 1 end
	Hash.Stats.Live = n
	Hash.Snap = out
	return out
end
function Hash.HasList() return #Hash.Sources > 0 or #Hash.Registries > 0 or next(Hash.Metas) ~= nil end

-- fallback when no list table was found: collect live objects that share a tower metatable
function Hash.Sweep()
	if #Hash.Sources > 0 or #Hash.Registries > 0 or next(Hash.Metas) == nil or typeof(getgc) ~= "function" then return end
	local ok, gc = pcall(getgc, true)
	if not (ok and type(gc) == "table") then return end
	local list = {}
	for _, v in ipairs(gc) do
		if type(v) == "table" then
			local okmt, mt = pcall(getmetatable, v)
			if okmt and mt ~= nil and Hash.Metas[mt] then table.insert(list, v) end
		end
	end
	Hash.Swept = list
end

--// ----------------------------------------------------------
--// DEEP SCAN  (runs once, then again only if the game's list goes missing)
--// ----------------------------------------------------------
-- call into the game without ever getting stuck: a module that waits for something while the match loads
-- would otherwise hang the caller forever (that is how the tower-list scan used to die for a whole session)
-- Eleven never starts one of the game's modules itself. A module required before the game's own scripts got
-- to it starts up in Eleven's thread, too early, and the game then gets that half-set-up copy (or "Requested
-- module experienced an error while loading"). That's why running Eleven from auto-execute could stop the match
-- from loading its data. Eleven now only uses modules the game has already loaded.
Hash.LoadedSet, Hash.LoadedAt = nil, -math.huge
function Hash.GameHasLoaded(m)
	if typeof(getloadedmodules) == "function" then
		if os.clock() - Hash.LoadedAt > 2 then
			Hash.LoadedAt = os.clock()
			local ok, list = pcall(getloadedmodules)
			if ok and type(list) == "table" and #list > 0 then
				local set = {}
				for _, x in ipairs(list) do set[x] = true end
				Hash.LoadedSet = set
			end
		end
		if Hash.LoadedSet then return Hash.LoadedSet[m] == true end
	end
	-- the executor can't tell us: give the game's own scripts time to start first
	local okT, t = pcall(time)
	local up = (okT and type(t) == "number") and t or 0
	return up >= 30 and os.clock() - Live.Start >= 5
end
function Hash.Require(m)
	if not (typeof(m) == "Instance" and m:IsA("ModuleScript")) then return false, "not a module" end
	if not Hash.GameHasLoaded(m) then
		Hash.ModuleWait = true
		return false, "the game hasn't loaded it yet"
	end
	return Hash.Timed(3, require, m)
end
function Hash.Timed(secs, fn, ...)
	local args = table.pack(...)
	local res
	task.spawn(function() res = table.pack(pcall(fn, table.unpack(args, 1, args.n))) end)
	local t0 = os.clock()
	while not res and os.clock() - t0 < secs do task.wait(0.05) end
	if not res then return false, "timed out" end
	return table.unpack(res, 1, res.n)
end
function Hash.DeepScanRun(quiet, modulesOnly)
	-- a scan that has been running for a minute is stuck: let a new one start
	if Hash.Scanning and os.clock() - Hash.LastDeep < 60 then return end
	Hash.Scanning = true
	if not modulesOnly then Hash.LastDeep = os.clock() end
	Hash.LastModuleTry = os.clock()
	Hash.ModuleWait = false
	if not quiet then App.Flash("Looking for the game's tower list...", T.Violet) end
	-- 1) client modules that expose GetTowers()-style functions. TDX's own TowerClass first, then any other
	local ps = LP:FindFirstChildOfClass("PlayerScripts")
	if ps then
		local mods = {}
		local tc = ps:FindFirstChild("Client") and ps.Client:FindFirstChild("GameClass")
		tc = tc and tc:FindFirstChild("TowerClass")
		if tc and tc:IsA("ModuleScript") then table.insert(mods, tc) end
		for _, m in ipairs(ps:GetDescendants()) do
			if m ~= tc and m:IsA("ModuleScript") and string.find(string.lower(m.Name), "tower", 1, true) then table.insert(mods, m) end
		end
		for _, m in ipairs(mods) do
			if #Hash.Sources > 0 or not Live.Alive then break end
			do
				local ok, mod = Hash.Require(m)
				if ok and type(mod) == "table" then
					for k, f in pairs(mod) do
						if type(f) == "function" and type(k) == "string" and string.match(string.lower(k), "^get%a*towers$") then
							local ok2, list = Hash.Timed(2, f)
							if not (ok2 and type(list) == "table") then ok2, list = Hash.Timed(2, f, mod) end
							if ok2 and type(list) == "table" then
								local known = false
								for _, s in ipairs(Hash.Sources) do if s.Fn == f then known = true break end end
								if not known then
									table.insert(Hash.Sources, { Fn = f, Mod = mod, Name = "module:" .. m.Name })
									Con.Log("SCAN", "tower list found: " .. m:GetFullName() .. "." .. k .. "()")
								end
								Hash.Stats.Module = #Hash.Sources
							end
						end
					end
				end
			end
		end
	end
	-- 2) getgc: find tower objects, then the game's tables that hold them
	-- (a retry that only waited for the game's tower module skips this if a list was already found)
	if #Hash.Sources == 0 and typeof(getgc) == "function" and not modulesOnly then
		local ok, gc = pcall(getgc, true)
		if ok and type(gc) == "table" then
			local objs, n = {}, 0
			for i, v in ipairs(gc) do
				if type(v) == "table" and Hash.IsTowerObj(v, true, true) then
					objs[v] = true
					n += 1
					local okmt, mt = pcall(getmetatable, v)
					if okmt and type(mt) == "table" then Hash.Metas[mt] = true end
				end
				if i % 5000 == 0 then task.wait() end
				if not Live.Alive then break end
			end
			local regs = {}
			if n > 0 then
				for i, v in ipairs(gc) do
					if type(v) == "table" and not objs[v] and v ~= Hash.Swept and v ~= objs then
						local hits, total = 0, 0
						for _, x in next, v do
							total += 1
							if total > 600 then break end
							if objs[x] then hits += 1 end
						end
						if hits >= 1 and total <= 600 and hits >= total * 0.6 then table.insert(regs, { T = v, Hits = hits }) end
					end
					if i % 5000 == 0 then task.wait() end
					if not Live.Alive then break end
				end
				table.sort(regs, function(a, b) return a.Hits > b.Hits end)
			end
			if #regs > 0 then
				Hash.Registries = {}
				for i = 1, math.min(3, #regs) do table.insert(Hash.Registries, { T = regs[i].T }) end
				Hash.Swept = {}
			elseif n > 0 then
				Hash.Sweep()
			end
			Hash.Stats.Gc = n
			Hash.Stats.Registry = #Hash.Registries
			Con.Log("SCAN", string.format("getgc: %d tower objects, %d game list table(s)%s", n, #Hash.Registries,
				(#regs == 0 and n > 0) and " - using object sweep" or ""))
		end
	elseif typeof(getgc) ~= "function" and #Hash.Sources == 0 then
		Con.Log("INFO", "getgc not available - listing towers from their folders only")
	end
	Hash.Scanning = false
	-- nothing found: look less and less often (15s, 30s, 1 min, then every 2 min), since each look reads the
	-- whole of the game's memory
	if not modulesOnly then Hash.DeepEvery = Hash.HasList() and 15 or math.min(120, (Hash.DeepEvery or 15) * 2) end
	pcall(D.Scan)
	Reg.Dirty = true
	if not quiet then
		App.Flash(Hash.HasList() and "Found the game's tower list" or "No tower list found yet - place a tower and try again", Hash.HasList() and T.Good or T.Warn)
	end
end
function Hash.DeepScan(quiet, modulesOnly)
	if Hash.Scanning and os.clock() - Hash.LastDeep < 60 then return end
	local ok, err = pcall(Hash.DeepScanRun, quiet, modulesOnly)
	if not ok then
		Hash.Scanning = false
		Con.Log("WARN", "tower list search failed: " .. tostring(err))
	end
end

--// ----------------------------------------------------------
--// REMOTE WATCH  (always on when the executor allows it: feeds auto-replace;
--// the Console log of those calls is optional and off by default)
--// ----------------------------------------------------------
function Hash.Watched(remote)
	local l = string.lower(remote.Name)
	for _, w in ipairs(Hash.WATCH) do if string.find(l, w, 1, true) then return true end end
	return false
end
function Hash.FromValue(v)
	if type(v) == "number" then return v end
	if typeof(v) == "Instance" then return (Hash.FromInstance(v)) end
	if type(v) == "table" then
		local h = Hash.KeyOf(v)
		if h ~= nil then return h end
		for _, x in pairs(v) do if type(x) == "number" then return x end end
	end
	return nil
end
function Hash.OnRemote(remote, method, args, res)
	if not Live.Alive then return end
	Hash.Stats.Calls += 1
	local parts = {}
	for i = 1, math.min(args.n or #args, 6) do parts[i] = U.Fmt(args[i]) end
	local line = remote.Name .. "(" .. table.concat(parts, ", ") .. ")"
	if string.find(string.lower(remote.Name), "place", 1, true) then
		local h
		if res then
			local r = {}
			for i = 1, math.min(res.n or #res, 4) do
				r[i] = U.Fmt(res[i])
				if h == nil then h = Hash.FromValue(res[i]) end
			end
			line = line .. "  =>  " .. (#r > 0 and table.concat(r, ", ") or "nil")
		end
		if h ~= nil then Hash.Mine[tostring(h)] = true end
		Con.Log("PLACE", line)
	else
		Con.Log("SPY", line)
		if Hash.Looks(args[1]) then Hash.Mine[tostring(args[1])] = true end
	end
	Reg.Dirty = true
end
function Hash.InstallSpy()
	-- which remotes matter is worked out once per remote, right in the hook: the thousands of other calls a
	-- match makes (chat, effects, input) pass straight through instead of each starting a thread
	local watch = setmetatable({}, { __mode = "k" })
	G.ElevenWatch = function(remote)
		if G.ElevenAimTeach then return true end   -- teaching an aimed ability: every call counts
		local w = watch[remote]
		if w == nil then
			local ok, res = pcall(Hash.Watched, remote)
			w = (ok and res) and true or false
			watch[remote] = w
		end
		return w
	end
	G.ElevenSpy = function(remote, method, args, res)
		if not G.ElevenWatch(remote) then return end   -- a hook left by an older Eleven calls this for every remote
		if not AR.IsOwn(remote, args) then            -- Eleven's own calls are booked where they're sent
			pcall(AR.OnRemote, remote, method, args)   -- sell / place / upgrade bookkeeping for auto-replace
			pcall(VS.OnRemote, remote, method, args)   -- your skip vote: auto skip learns it
			if G.ElevenAimTeach then pcall(AA.OnCall, remote, method, args) end
		end
		if Cfg.SpyLog then pcall(Hash.OnRemote, remote, method, args, res) end
	end
	G.ElevenCapture = function(remote)
		return Cfg.SpyLog and string.find(string.lower(remote.Name), "place", 1, true) ~= nil
	end
	if G.ElevenHooked then Hash.Stats.Spy = "armed" return true end
	if typeof(hookmetamethod) ~= "function" or typeof(getnamecallmethod) ~= "function" then
		Hash.Stats.Spy = "unsupported"
		return false
	end
	local old
	local function handler(self, ...)
		local method = getnamecallmethod()
		if (method == "FireServer" or method == "InvokeServer") and typeof(self) == "Instance" then
			local spy, watched = G.ElevenSpy, G.ElevenWatch
			if spy and watched and watched(self) then
				if method == "InvokeServer" and G.ElevenCapture and G.ElevenCapture(self) then
					local args = table.pack(...)
					local res = table.pack(old(self, ...))
					task.spawn(spy, self, method, args, res)
					return table.unpack(res, 1, res.n)
				end
				task.spawn(spy, self, method, table.pack(...))
			end
		end
		return old(self, ...)
	end
	local ok, err = pcall(function()
		old = hookmetamethod(game, "__namecall", typeof(newcclosure) == "function" and newcclosure(handler) or handler)
	end)
	if ok then
		G.ElevenHooked = true
		Hash.Stats.Spy = "armed"
	else
		Hash.Stats.Spy = "failed"
		Con.Log("WARN", "remote hook failed: " .. tostring(err))
	end
	return ok
end

--// ==========================================================
--// REGISTRY  (rebuilt from scratch every refresh, then filtered)
--// ==========================================================
Reg.List, Reg.Set, Reg.Dirty, Reg.Last = {}, {}, true, -math.huge
Reg.NAME_KEYS = { "TowerName", "TowerType", "UnitName", "Type", "Tower", "DisplayName", "Name" }
Reg.LEVEL_KEYS = { "Level", "UpgradeLevel", "Upgrade", "Tier", "Rank" }

function Reg.Name(m, obj)
	local n = obj and Hash.ObjName(obj)
	if n then return n end
	for _, k in ipairs(Reg.NAME_KEYS) do
		local v = m:GetAttribute(k)
		if type(v) == "string" and v ~= "" then return v end
	end
	for _, k in ipairs(Reg.NAME_KEYS) do
		local c = m:FindFirstChild(k)
		if c and c:IsA("StringValue") and c.Value ~= "" then return c.Value end
	end
	local raw = m.Name
	if not tonumber(raw) and not string.match(raw, "^[%x%-{}]+$") then
		local clean = string.gsub(raw, "[_%s%-]*%d+$", "")
		return clean ~= "" and clean or raw
	end
	for _, c in ipairs(m:GetChildren()) do
		if c:IsA("Model") and not tonumber(c.Name) then return c.Name end
	end
	return "Tower"
end
function Reg.Level(m, obj)
	local l = obj and Hash.ObjLevel(obj)
	if l then return l end
	for _, k in ipairs(Reg.LEVEL_KEYS) do
		local v = m:GetAttribute(k)
		if type(v) == "number" then return tostring(v) end
		local c = m:FindFirstChild(k)
		if c and (c:IsA("IntValue") or c:IsA("NumberValue")) then return tostring(c.Value) end
	end
	return nil
end

-- blacklist (backend only - not shown to users): things in the game's tower folders that are not
-- real towers can be listed here by name and Eleven leaves them out of the list, tags and glow.
Reg.HIDDEN_TYPES = {}   -- e.g. ["Ring"] = true
function Reg.Blocked(e)
	if e.Name and Reg.HIDDEN_TYPES[e.Name] then return "type" end
	return nil
end

function Reg.Entry(m, why, s)
	local h, src
	if s and s.Hash ~= nil then
		h, src = s.Hash, s.Src
	else
		h, src = Hash.FromInstance(m)
		if s then src = s.Src .. (h ~= nil and (" + " .. src) or "") end
	end
	local obj = s and s.Obj
	local owner = D.Owner(m)
	local mine = (s and s.Mine) or owner == LP or (h ~= nil and Hash.Mine[tostring(h)] == true)
	local e = {
		M = m, Hash = h, Src = src or why, Why = why, Obj = obj, Name = Reg.Name(m, obj), Level = Reg.Level(m, obj),
		Owner = owner or (mine and LP) or nil, Mine = mine and true or false, Color = T.HashColor(h),
	}
	e.Blocked = Reg.Blocked(e)
	return e
end
function Reg.Rebuild()
	Reg.Last = os.clock()
	Reg.Dirty = false
	local snap = Hash.Snapshot()
	local list, seen = {}, {}
	local function add(m, why)
		if m and m.Parent and not seen[m] and m:IsDescendantOf(workspace) then
			seen[m] = true
			table.insert(list, Reg.Entry(m, why, snap[m]))
		end
	end
	local fromList = false
	for m in pairs(snap) do
		fromList = true
		add(m, "game list")
		-- remember where towers live, for when the list is missing. TDX gives every tower its own folder
		-- inside Game.Towers: learn the shared folder once, not one folder per tower
		local p = m.Parent
		if p and not D.Containers[p] and not (p.Parent and D.Containers[p.Parent]) then D.Learn(p, "game list") end
	end
	-- the game's own list is complete (every player's towers): the folder read only adds copies and
	-- pieces of models, so it's the fallback for when the list can't be read
	for c, why in pairs(fromList and {} or D.Containers) do
		if c.Parent then
			for _, ch in ipairs(c:GetChildren()) do
				if D.Grouping(ch) then
					for _, g in ipairs(ch:GetChildren()) do if D.Candidate(g) then add(g, "folder") end end
				elseif D.Candidate(ch) then
					add(ch, "folder")
				end
			end
		end
	end
	table.sort(list, function(a, b)
		local x, y = tonumber(a.Hash), tonumber(b.Hash)
		if x and y then return x < y end
		if x or y then return x ~= nil end
		return a.Name < b.Name
	end)
	Reg.List = list
	Reg.Set = seen
	-- the game's list went missing (new match / rebuilt table) or was never found: look again quietly
	local now = os.clock()
	if not Hash.Scanning then
		-- the game's tower module wasn't loaded yet last time: check again every few seconds (cheap)
		if Hash.ModuleWait and #Hash.Sources == 0 and now - (Hash.LastModuleTry or -math.huge) > 4 then
			task.spawn(Hash.DeepScan, true, true)
		elseif now - Hash.LastDeep > (Hash.DeepEvery or 15) and (typeof(getgc) == "function" or #Hash.Sources == 0) then
			local lost = Hash.HasList() and next(snap) == nil and #list > 0
			local never = not Hash.HasList()
			if lost or never then task.spawn(Hash.DeepScan, true) end
		end
	end
end

--// ==========================================================
--// TELEMETRY (wave / cash / base hp)
--// ==========================================================
Tele.Refs, Tele.LastScan = {}, -math.huge
-- Scans used to read every object in ReplicatedStorage, your player and your screen in one go (tens of
-- thousands in a late match), which froze a frame every few seconds. Now they skip models and parts (tower
-- models, maps, effects: most of the game, and never where a wave or cash number lives), skip Eleven's own
-- windows, and do a slice per frame in the background.
function Tele.Walk(root, fn, maxDepth)
	local seen, t0 = 0, os.clock()
	local function go(node, depth)
		local ok, kids = pcall(node.GetChildren, node)
		if not ok then return end
		for _, c in ipairs(kids) do
			if not Live.Alive then return end
			if not (c:IsA("Model") or c:IsA("BasePart")) and not (depth == 1 and App.Own and App.Own(c)) then
				fn(c)
				seen += 1
				if seen % 600 == 0 then
					Perf.Add((os.clock() - t0) * 1000)
					task.wait()
					t0 = os.clock()
				end
				if depth < maxDepth then go(c, depth + 1) end
			end
		end
	end
	go(root, 1)
	Perf.Add((os.clock() - t0) * 1000)
end
Tele.VALUE_KEYS = {
	cash = "Cash", money = "Cash", gold = "Cash",
}
function Tele.Scan()
	Tele.LastScan = os.clock()
	local refs = {}
	for _, root in ipairs({ S.ReplicatedStorage, LP }) do
		Tele.Walk(root, function(o)
			if o:IsA("ValueBase") then
				local k = Tele.VALUE_KEYS[string.lower(o.Name)]
				if k and not refs[k] then refs[k] = o end
			end
		end, 8)
	end
	local pg = LP:FindFirstChildOfClass("PlayerGui")
	if pg then
		Tele.Walk(pg, function(o)
			if not refs.CashLabel and o:IsA("TextLabel") and o.Text ~= "" and string.match(o.Text, "^%$%s*[%d,%.]+[kKmM]?$") then refs.CashLabel = o end
		end, 14)
	end
	Tele.Refs = refs
end
function Tele.ScanInBackground()
	if Tele.Scanning then return end
	Tele.Scanning = true
	Tele.LastScan = os.clock()
	task.spawn(function()
		pcall(Tele.Scan)
		Tele.Scanning = false
	end)
end
function Tele.Val(k)
	local r = Tele.Refs[k]
	if r and r.Parent then return r.Value end
	return nil
end
-- WAVE: collect every possible source, then trust what's actually on screen.
-- (A value named "Wave" somewhere in the game can be anything - a setting, a lobby stat...)
Tele.WAVE_NAMES = { wave = true, currentwave = true, wavenumber = true, wavenum = true, wavecount = true, round = true, currentround = true }
Tele.WaveCands, Tele.WaveScan = {}, -math.huge
function Tele.Visible(gui)
	local o = gui
	while o and not o:IsA("LayerCollector") do
		if o:IsA("GuiObject") and not o.Visible then return false end
		o = o.Parent
	end
	if not o or (o:IsA("ScreenGui") and not o.Enabled) then return false end
	return gui.AbsoluteSize.X > 0 and gui.AbsoluteSize.Y > 0 and gui.TextTransparency < 0.95
end
-- the number, and whether the text says nothing but the wave ("WAVE 37", "Wave: 5/40")
function Tele.WaveFromText(o)
	local t = string.lower(o.ContentText ~= "" and o.ContentText or o.Text)
	if string.find(t, "per wave", 1, true) or string.find(t, "per round", 1, true) then return nil end   -- "MORE CASH PER WAVE: 800"
	local n = string.match(t, "wave%s*[:#]?%s*(%d+)") or string.match(t, "round%s*[:#]?%s*(%d+)")
	if n then return tonumber(n), string.match(t, "^%W*%a+%W*%d+[%s/%d]*%W*$") ~= nil end
	-- a bare number inside something named "wave" (e.g. Frame "Wave" > TextLabel "145" or "145/200")
	local named = string.find(string.lower(o.Name), "wave", 1, true) or (o.Parent and string.find(string.lower(o.Parent.Name), "wave", 1, true))
	if named then
		n = string.match(t, "^%s*(%d+)%s*$") or string.match(t, "^%s*(%d+)%s*/")
		if n then return tonumber(n), true end
	end
	return nil
end
function Tele.WaveCandidates()
	local out = {}
	local function attrs(holder)
		for k, v in pairs(holder:GetAttributes()) do
			if Tele.WAVE_NAMES[string.lower(k)] and type(v) == "number" then
				table.insert(out, { Kind = "attr", Inst = holder, Label = holder:GetFullName() .. " @" .. k, Get = function() return holder:GetAttribute(k) end })
			end
		end
	end
	for _, root in ipairs({ workspace, S.ReplicatedStorage, LP }) do
		attrs(root)
		for _, c in ipairs(root:GetChildren()) do if not c:IsA("BasePart") and not c:IsA("Model") then attrs(c) end end
	end
	for _, root in ipairs({ S.ReplicatedStorage, LP }) do
		Tele.Walk(root, function(o)
			if (o:IsA("IntValue") or o:IsA("NumberValue")) and Tele.WAVE_NAMES[string.lower(o.Name)] then
				table.insert(out, { Kind = "value", Inst = o, Label = o:GetFullName(), Get = function() return o.Value end })
			end
		end, 8)
	end
	for _, c in ipairs(workspace:GetChildren()) do
		if (c:IsA("IntValue") or c:IsA("NumberValue")) and Tele.WAVE_NAMES[string.lower(c.Name)] then
			table.insert(out, { Kind = "value", Inst = c, Label = c:GetFullName(), Get = function() return c.Value end })
		end
	end
	local pg = LP:FindFirstChildOfClass("PlayerGui")
	if pg then
		Tele.Walk(pg, function(o)
			if (o:IsA("TextLabel") or o:IsA("TextButton")) and Tele.WaveFromText(o) then
				table.insert(out, { Kind = "screen", Inst = o, Label = o:GetFullName(), Get = function() return Tele.WaveFromText(o) end })
			end
		end, 14)
	end
	return out
end
-- look for wave sources again (yields across frames; the Match page's "Choose source" waits for it)
function Tele.RefreshWaves()
	Tele.WaveScan = os.clock()
	local ok, list = pcall(Tele.WaveCandidates)
	if ok then Tele.WaveCands = list end
end
function Tele.Wave()
	local now = os.clock()
	-- a wave number on your screen that's still there: look again only once a minute
	local u = Tele.WaveUsed
	local good = u and u.Inst.Parent and (u.Kind ~= "screen" or Tele.Visible(u.Inst))
	if not Tele.WaveBusy and now - Tele.WaveScan > (good and 60 or 10) then
		Tele.WaveBusy = true
		Tele.WaveScan = now
		task.spawn(function()
			Tele.RefreshWaves()
			Tele.WaveBusy = false
		end)
	end
	local best, bestScore, bestVal
	for _, c in ipairs(Tele.WaveCands) do
		if c.Inst.Parent then
			local ok, v, plain = pcall(c.Get)
			v = ok and tonumber(v) or nil
			if v then
				if Cfg.WaveSource and c.Label == Cfg.WaveSource then
					Tele.WaveUsed = c
					return v
				end
				-- visible text on your screen beats hidden text and loose values, and "WAVE 37" beats a sentence with a wave in it
				local score = c.Kind == "screen" and (Tele.Visible(c.Inst) and (plain and 3 or 2) or -1) or 1
				if not best or score > bestScore or (score == bestScore and v > bestVal) then best, bestScore, bestVal = c, score, v end
			end
		end
	end
	Tele.WaveUsed = best
	return bestVal
end
-- BASE HEALTH: like the wave, collect every place it could be (TDX's own match modules, values, attributes, the
-- health number on your screen), then use the best one, or the one you chose on the Match page
Tele.HP_STRONG = { basehp = true, basehealth = true, corehealth = true, basehitpoints = true, castlehealth = true, gatehealth = true, basehitpoint = true }
Tele.HP_WEAK = { health = true, hp = true, lives = true, life = true, hitpoints = true, currenthealth = true, currenthp = true }
Tele.HpCands, Tele.HpScan = {}, -math.huge
-- "1,250" / "12.5k" / "3M" -> number
function Tele.Num(s)
	if s == nil then return nil end
	s = string.gsub(tostring(s), ",", "")
	local n, suf = string.match(s, "^%s*([%d%.]+)%s*([kKmMbB]?)%s*$")
	n = tonumber(n)
	if not n then return nil end
	suf = string.lower(suf or "")
	return n * (suf == "k" and 1e3 or (suf == "m" and 1e6 or (suf == "b" and 1e9 or 1)))
end
-- how much a name says "base health": 2 = it says so, 1 = plain "Health" where base health could live, nil = no
function Tele.HpName(lname, holder)
	lname = string.gsub(lname, "[%s_]", "")
	if Tele.HP_STRONG[lname] then return 2 end
	if not Tele.HP_WEAK[lname] then return nil end
	local o = holder
	for _ = 1, 3 do
		if not o then break end
		local n = string.lower(o.Name)
		if string.find(n, "base", 1, true) or string.find(n, "core", 1, true) or string.find(n, "castle", 1, true) then return 2 end
		o = o.Parent
	end
	return 1
end
-- "maxbasehealth", "basehealthmax", "maxhp" -> the max for that health name
function Tele.MaxName(lname)
	lname = string.gsub(lname, "[%s_]", "")
	local rest = string.match(lname, "^max(.+)$") or string.match(lname, "^(.+)max$")
	return rest ~= nil and (Tele.HP_STRONG[rest] or Tele.HP_WEAK[rest]) and true or false
end
-- a function from the game, called so it can never stall Eleven (one that waits is skipped)
function Tele.SafeCall(fn, ...)
	local co = coroutine.create(fn)
	local ok, v = coroutine.resume(co, ...)
	if coroutine.status(co) ~= "dead" then return nil end
	return ok and v or nil
end
-- the health number in a label: "1,250 / 2,000", "85%", "5095 HP", "HP 900" or a bare number
function Tele.HpFromText(o)
	local t = o.ContentText ~= "" and o.ContentText or o.Text
	t = string.gsub(t, "<[^>]+>", "")   -- rich text tags
	local a, b = string.match(t, "([%d,%.]+[kKmM]?)%s*/%s*([%d,%.]+[kKmM]?)")
	if a then
		local hp, max = Tele.Num(a), Tele.Num(b)
		if hp and max and max > 0 then return hp, max end
	end
	local pct = string.match(t, "^%s*([%d%.]+)%s*%%%s*$")
	if pct and tonumber(pct) then return tonumber(pct), 100 end
	local n = string.match(t, "^%s*[hH][pP]%s*:?%s*([%d,%.]+[kKmM]?)%s*$") or string.match(t, "^%s*([%d,%.]+[kKmM]?)%s*[hH][pP]%s*$")
		or string.match(t, "^%s*([%d,%.]+[kKmM]?)%s*$") or string.match(t, "([%d,%.]+[kKmM]?)%s*[hH][pP]%f[%A]")
		or string.match(t, "[hH][eE][aA][lL][tT][hH]%s*:?%s*([%d,%.]+[kKmM]?)") or string.match(t, "%f[%a][hH][pP]%s*:?%s*([%d,%.]+[kKmM]?)")
	return Tele.Num(n), nil
end
-- the label says it's health in its own text ("5095 HP", "HP: 900", "1,500 / 2,000 HP")
function Tele.HpUnit(o)
	local t = string.lower(o.ContentText ~= "" and o.ContentText or o.Text)
	return string.find(t, "%d%s*hp%f[%A]") ~= nil or string.find(t, "%f[%a]hp%s*:?%s*%d") ~= nil or string.find(t, "health", 1, true) ~= nil
end
Tele.HP_SKIP = { "boss", "enemy", "tower", "unit", "mob", "selected", "upgrade", "shop", "inventory" }
-- a label that sits in something named for health (and not a boss bar, enemy or tower panel): 2 = base health by name, 1 = health
-- (unit: its own text says HP, so the names around it needn't)
function Tele.HpLabelName(o, unit)
	local score, n = nil, 0
	local p = o
	while p and n < 5 and not p:IsA("LayerCollector") do
		local l = string.lower(p.Name)
		for _, bad in ipairs(Tele.HP_SKIP) do if string.find(l, bad, 1, true) then return nil end end
		if string.find(l, "health", 1, true) or l == "hp" or string.find(l, "basehp", 1, true) or string.find(l, "lives", 1, true) or string.find(l, "heart", 1, true) or string.match(l, "^hp") or string.match(l, "hp$") then
			score = math.max(score or 1, 1)
		end
		if score and (string.find(l, "base", 1, true) or string.find(l, "core", 1, true)) then score = 2 end
		p = p.Parent
		n += 1
	end
	local lc = o:FindFirstAncestorWhichIsA("LayerCollector")
	if not (lc and lc:IsA("ScreenGui")) then return nil end   -- health bars over enemies and towers aren't the base
	local ln = string.lower(lc.Name)
	if not score and (unit or string.find(ln, "health", 1, true)) then score = 1 end
	if score and string.find(ln, "base", 1, true) then score = 2 end
	return score
end
function Tele.HpCandidates()
	local out = {}
	-- TDX's own match modules: a "get base health" there is the real number
	local g = AR.Game and AR.Game()
	local w = AR.Wrapper and AR.Wrapper()
	local tabs = {}
	if g and type(g.GC) == "table" then
		table.insert(tabs, { T = g.GC, Name = "GameClass", Score = 0 })
		for k, v in pairs(g.GC) do
			local lk = type(k) == "string" and string.lower(k) or ""
			if type(v) == "table" and (string.find(lk, "base", 1, true) or string.find(lk, "health", 1, true) or string.find(lk, "state", 1, true) or string.find(lk, "match", 1, true)) then
				table.insert(tabs, { T = v, Name = "GameClass." .. k, Score = 0 })
			end
		end
	end
	if w then
		-- (your player's own health is not the base's: these only count when nothing better is there)
		table.insert(tabs, { T = w, Name = "Player", Score = -3 })
		if type(w.Stats) == "table" then table.insert(tabs, { T = w.Stats, Name = "Player.Stats", Score = -3 }) end
	end
	for _, tb in ipairs(tabs) do
		local T = tb.T
		local maxGet
		for k, v in pairs(T) do
			if type(k) == "string" then
				local lk = string.lower(k)
				local nm = string.match(lk, "^get(.+)$")
				if type(v) == "function" and nm and Tele.MaxName(nm) then maxGet = v end
				if type(v) == "number" and Tele.MaxName(lk) then maxGet = function() return T[k] end end
			end
		end
		for k, v in pairs(T) do
			if type(k) == "string" then
				local lk = string.lower(k)
				local nm = string.match(lk, "^get(.+)$")
				local sc
				if type(v) == "function" and nm and not Tele.MaxName(nm) then sc = Tele.HpName(nm) end
				if type(v) == "number" and not Tele.MaxName(lk) then sc = Tele.HpName(lk) end
				if sc then
					local get
					if type(v) == "function" then
						get = function()
							local r = Tele.SafeCall(v)
							if type(r) ~= "number" then r = Tele.SafeCall(v, T) end
							return type(r) == "number" and r or nil
						end
					else
						get = function() return tonumber(T[k]) end
					end
					local getMax = maxGet and function()
						local r = type(maxGet) == "function" and Tele.SafeCall(maxGet) or nil
						if type(r) ~= "number" then r = Tele.SafeCall(maxGet, T) end
						return type(r) == "number" and r or nil
					end or nil
					if get() ~= nil then
						table.insert(out, { Kind = "game", Label = tb.Name .. "." .. k, Score = 4 + tb.Score + sc, Alive = function() return true end,
							Get = function() return get(), getMax and getMax() or nil end })
					end
				end
			end
		end
	end
	-- attributes on the game, the map and your player
	local function attrs(holder, depthScore)
		local at = holder:GetAttributes()
		local maxKey
		for k, v in pairs(at) do if type(v) == "number" and Tele.MaxName(string.lower(k)) then maxKey = k end end
		for k, v in pairs(at) do
			local lk = string.lower(k)
			local sc = type(v) == "number" and not Tele.MaxName(lk) and Tele.HpName(lk, holder) or nil
			if sc then
				table.insert(out, { Kind = "attr", Inst = holder, Label = holder:GetFullName() .. " @" .. k, Score = sc + depthScore, Alive = function() return holder.Parent ~= nil end,
					Get = function() return tonumber(holder:GetAttribute(k)), maxKey and tonumber(holder:GetAttribute(maxKey)) or nil end })
			end
		end
	end
	for _, root in ipairs({ workspace, S.ReplicatedStorage, LP }) do
		attrs(root, root == LP and -1 or 0)
		for _, c in ipairs(root:GetChildren()) do
			if not c:IsA("BasePart") and not c:IsA("Player") and c ~= LP.Character then
				if not c:IsA("Model") or string.find(string.lower(c.Name), "base", 1, true) then attrs(c, -1) end
			end
		end
	end
	-- values (IntValue "BaseHealth" and friends)
	local function value(o)
		if not (o:IsA("IntValue") or o:IsA("NumberValue")) then return end
		local lk = string.lower(o.Name)
		if Tele.MaxName(lk) then return end
		local sc = Tele.HpName(lk, o.Parent)
		if not sc then return end
		local par = o.Parent
		-- a plain "Health" deep in the game's data is an enemy or tower stat; near the top it can be the base
		local function top(x) return x == S.ReplicatedStorage or x == LP or x == workspace end
		if sc == 1 and not (par and (top(par) or top(par.Parent))) then return end
		if #out > 60 then return end
		local maxV
		if par then
			for _, s in ipairs(par:GetChildren()) do
				if (s:IsA("IntValue") or s:IsA("NumberValue")) and Tele.MaxName(string.lower(s.Name)) then maxV = s break end
			end
		end
		table.insert(out, { Kind = "value", Inst = o, Label = o:GetFullName(), Score = sc, Alive = function() return o.Parent ~= nil end,
			Get = function() return tonumber(o.Value), (maxV and maxV.Parent) and tonumber(maxV.Value) or nil end })
	end
	for _, root in ipairs({ S.ReplicatedStorage, LP }) do Tele.Walk(root, value, 8) end
	for _, c in ipairs(workspace:GetChildren()) do
		if c:IsA("ValueBase") then value(c)
		elseif c:IsA("Folder") or c:IsA("Configuration") then for _, cc in ipairs(c:GetChildren()) do if cc:IsA("ValueBase") then value(cc) end end end
	end
	-- the number on your screen
	local pg = LP:FindFirstChildOfClass("PlayerGui")
	if pg then
		Tele.Walk(pg, function(o)
			if (o:IsA("TextLabel") or o:IsA("TextButton")) then
				local unit = Tele.HpUnit(o)
				local sc = Tele.HpLabelName(o, unit)
				if sc and Tele.HpFromText(o) then
					-- a number on your screen that says it's HP ("5095 HP") is what you see, so it beats a guess from a name
					table.insert(out, { Kind = "screen", Inst = o, Label = o:GetFullName(), Score = (unit and 4.5 or 1) + sc, Alive = function() return o.Parent ~= nil end,
						Get = function() return Tele.HpFromText(o) end })
				end
			end
		end, 14)
	end
	return out
end
function Tele.RefreshHp()
	Tele.HpScan = os.clock()
	local ok, list = pcall(Tele.HpCandidates)
	if ok then Tele.HpCands = list end
end
-- base health and its max (nil when it isn't known)
function Tele.Hp()
	local now = os.clock()
	local u = Tele.HpUsed
	local good = u and u.Alive() and (u.Kind ~= "screen" or Tele.Visible(u.Inst))
	if not Tele.HpBusy and now - Tele.HpScan > (good and 60 or 20) then
		Tele.HpBusy = true
		Tele.HpScan = now
		task.spawn(function()
			Tele.RefreshHp()
			Tele.HpBusy = false
		end)
	end
	local best, bestScore, bestHp, bestMax
	for _, c in ipairs(Tele.HpCands) do
		if c.Alive() then
			local ok, hp, max = pcall(c.Get)
			hp, max = ok and tonumber(hp) or nil, ok and tonumber(max) or nil
			if hp then
				if Cfg.BaseSource and c.Label == Cfg.BaseSource then
					Tele.HpUsed = c
					return hp, max
				end
				-- visible text beats hidden text; knowing the max beats not knowing it
				local score = c.Score + (max and 0.5 or 0)
				if c.Kind == "screen" and not Tele.Visible(c.Inst) then score = -1 end
				if not best or score > bestScore then best, bestScore, bestHp, bestMax = c, score, hp, max end
			end
		end
	end
	Tele.HpUsed = best
	return bestHp, bestMax
end
function Tele.Read()
	local r = Tele.Refs
	local have = (r.Cash and r.Cash.Parent) or (r.CashLabel and r.CashLabel.Parent)
	if os.clock() - Tele.LastScan > (have and 120 or 15) then Tele.ScanInBackground() end
	local wave = Tele.Wave()
	local cash = Tele.Val("Cash") or LP:GetAttribute("Cash") or LP:GetAttribute("Money")
	if cash == nil then
		local ls = LP:FindFirstChild("leaderstats")
		if ls then
			for _, c in ipairs(ls:GetChildren()) do
				local l = string.lower(c.Name)
				if c:IsA("ValueBase") and (string.find(l, "cash", 1, true) or string.find(l, "money", 1, true)) then cash = c.Value break end
			end
		end
	end
	if cash == nil and r.CashLabel and r.CashLabel.Parent then cash = tonumber((string.gsub(r.CashLabel.Text, "[^%d%.]", ""))) end
	local hp, max = Tele.Hp()
	return wave, cash, hp, max
end

--// ==========================================================
--// CONSOLE (data side)
--// ==========================================================
Con.Lines = {}
Con.COLORS = { SPY = T.Cyan, PLACE = T.Violet, HASH = T.Good, SCAN = T.Warn, WARN = T.Bad, INFO = T.Dim }
function Con.Log(kind, text)
	text = tostring(text)
	print("[Eleven] " .. kind .. "  " .. text)
	table.insert(Con.Lines, { kind, text, os.date("%H:%M:%S") })
	if #Con.Lines > 140 then table.remove(Con.Lines, 1) end
	if Con.Push then pcall(Con.Push, kind, text) end
end
-- the things worth showing you on the Overview page: replacements, deaths, sells, upgrades, abilities, problems
Con.Activity, Con.Rev = {}, 0
function Con.Event(kind, text)
	table.insert(Con.Activity, 1, { Kind = kind, Text = tostring(text), T = os.clock(), Clock = os.date("%H:%M") })
	if #Con.Activity > 40 then table.remove(Con.Activity) end
	Con.Rev += 1
end

--// ==========================================================
--// AUTO-REPLACE
--// When one of YOUR towers disappears Eleven decides why:
--//   sold      -> a sell call was seen around that moment          -> never replaced
--//   upgraded  -> a tower of yours is back on the same spot / hash -> nothing to do
--//   match end -> several of your towers vanished at once          -> nothing to do
--//   died      -> anything else                                     -> replaced if the option is on
--// The placement call is copied from your own last placement, so place one tower by hand
--// after loading Eleven and it learns the game's exact format.
--// ==========================================================
AR.Known = {}                                    -- [Model] = info about one of your towers (strong: a weak table could lose a dead tower before it was judged)
AR.Limbo = {}                                    -- [Model] = towers that left the game's list while their model was still dying / fading out
AR.Gone = setmetatable({}, { __mode = "k" })     -- [Model] = towers already judged gone (a fading model is never "your tower" again)
AR.LastLv = {}    -- [tostring(hash)] = the level last seen: an upgrade swaps the model, and the old model's record can be the one judged dead
AR.Targets = {}   -- [tostring(hash)] = what a replacement has to get back to ({ Target, THist, ... }): an upgrade swaps the model, the hash stays
AR.Dead = {}      -- [tostring(hash)] = when it was judged gone: an upgrade leaves old models behind, and each one would count the same death again
AR.Spots = {}     -- [tostring(hash)] = how, where and when (At) you placed it, for the model an upgrade swaps in
AR.Judging = {}   -- [info] = towers that just left, not judged yet
AR.Ours = setmetatable({}, { __mode = "k" })     -- [Model] = towers Eleven placed as replacements (claimed by exactly one dead tower)
AR.Placing = nil                                 -- the queue entry being placed right now (one at a time)
AR.Pending = {}                                  -- placements seen, waiting for their model
AR.Queue = {}                                    -- towers waiting to be re-placed
AR.Sold = {}                                     -- [tostring(hash)] = time of a sell call
AR.LastSell = -math.huge
AR.Tpl = nil                                     -- learned placement call
AR.UpJobs = {}                                   -- re-upgrades in progress (shown on the Auto-replace page)
AR.Stats = { Replaced = 0, Died = 0, Sold = 0, Upgrades = 0 }
AR.Hist = {}                                     -- [tostring(hash)] = { path, path, ... } from your upgrade clicks
AR.UpTpl = nil                                   -- learned upgrade call

function AR.ParseLevel(s)
	if s == nil then return nil end
	local out = {}
	for n in string.gmatch(tostring(s), "%d+") do table.insert(out, tonumber(n)) end
	return #out > 0 and out or nil
end
function AR.FindByHash(h)
	if h == nil then return nil end
	for _, e in ipairs(Reg.List) do if Hash.Same(e.Hash, h) then return e end end
	return nil
end
-- the upgrade call: learned from your own clicks, else TDX's TowerUpgradeRequest(hash, path)
function AR.DefaultUp()
	local rem = S.ReplicatedStorage:FindFirstChild("Remotes")
	local r = rem and rem:FindFirstChild("TowerUpgradeRequest")
	if not r then
		for _, d in ipairs(S.ReplicatedStorage:GetDescendants()) do
			if (d:IsA("RemoteEvent") or d:IsA("RemoteFunction")) and string.find(string.lower(d.Name), "upgrade", 1, true) then r = d break end
		end
	end
	if not r then return nil end
	return { Remote = r, Method = r:IsA("RemoteFunction") and "InvokeServer" or "FireServer", Args = { n = 2 }, Hash = 1, Path = 2 }
end
function AR.Upgrade(h, path, who)
	local t = AR.UpTpl or AR.DefaultUp()
	if not t or not t.Remote.Parent then return false, "upgrade remote not found" end
	local args = table.clone(t.Args)
	args[t.Hash] = h
	args[t.Path] = path
	-- TDX sends TowerUpgradeRequest(hash, path, levels). The call Eleven learned from may have been a
	-- max-upgrade of several levels: always buy exactly one, so re-upgrading never overshoots the old tower
	local c = t.Path + 1
	if type(args[c]) == "number" or (t.Remote.Name == "TowerUpgradeRequest" and (args.n or 0) < c) then
		args[c] = 1
		if (args.n or 0) < c then args.n = c end
	end
	local fn = t.Method == "InvokeServer" and t.Remote.InvokeServer or t.Remote.FireServer
	Perf.Sent()
	AR.MarkOwn(t.Remote, args, who)
	local res = table.pack(pcall(fn, t.Remote, table.unpack(args, 1, args.n)))
	AR.Own = nil
	return table.unpack(res, 1, res.n)
end
-- Eleven's own remote calls. Whether the remote hook sees them depends on the executor (they aren't namecalls),
-- so bookkeeping for them is done where they're sent, and the hook skips a call that matches the one being sent:
-- otherwise an upgrade would be counted twice, and auto-replace's work would land in a strategy recording
function AR.MarkOwn(remote, args, who)
	AR.Own = { R = remote, A = args, For = who }
end
function AR.IsOwn(remote, args)
	local own = AR.Own
	if not own or own.R ~= remote then return false end
	local n = math.min(tonumber(own.A.n) or 4, 4)
	for i = 1, n do if own.A[i] ~= args[i] then return false end end
	AR.Own = nil
	return true
end
-- the checks TDX runs before it sends an upgrade (UpgradePathClass:UpgradePressed): rebuilding, reviving,
-- an ability in use, and the exact cost of one level with discounts. true, false + why, or nil if the game can't be asked
function AR.UpCheck(obj, name, path)
	if type(obj) ~= "table" then return nil end
	local ok, res, why = pcall(function()
		if obj:IsRebuilding() then return false, "tower is rebuilding" end
		if type(obj.IsReviving) == "function" and obj:IsReviving() then return false, "tower is reviving" end
		if obj.AbilityHandler and not obj.AbilityHandler:CanUpgrade() then return false, "waiting - ability in use" end
		local g = AR.Game()
		local mult = (g and g.GC and type(g.GC.GetTowerCostMultiplier) == "function") and g.GC.GetTowerCostMultiplier(name) or 1
		local cost = obj.LevelHandler:GetLevelUpgradeCost(path, 1, obj.BuffHandler:GetDiscount(), mult, obj:GetDynamicPriceScalingData())
		local w = AR.Wrapper()
		if w and type(cost) == "number" and not w.Stats:HasCash(cost) then
			return false, "waiting for cash ($" .. U.Short(math.ceil(cost - w.Stats:GetCash())) .. " more)"
		end
		return true
	end)
	if not ok then return nil end
	return res, why
end
-- what one more level on a path costs, with the game's discounts (nil when the game can't say, like a maxed path)
function AR.UpCost(obj, name, path)
	if type(obj) ~= "table" then return nil end
	local ok, cost = pcall(function()
		local g = AR.Game()
		local mult = (g and g.GC and type(g.GC.GetTowerCostMultiplier) == "function") and g.GC.GetTowerCostMultiplier(name) or 1
		return obj.LevelHandler:GetLevelUpgradeCost(path, 1, obj.BuffHandler:GetDiscount(), mult, obj:GetDynamicPriceScalingData())
	end)
	return (ok and type(cost) == "number") and cost or nil
end
-- TDX's own modules, for the same checks the game runs before you place a tower:
-- cost = ResourceManager.GetTowerConfig(name).UpgradePathData.BaseLevelData.Cost * GameClass.GetTowerCostMultiplier(name)
-- and PlayerClass.GetLocalPlayerWrapper(): .Stats:HasCash / GetCash / MaxTowersReached, :TowerTypeLimitReached(name)
AR.GameMods, AR.GameModsAt = nil, -math.huge
function AR.Game()
	if AR.GameMods then return AR.GameMods end
	if os.clock() - AR.GameModsAt < 10 then return AR.GamePartial end
	AR.GameModsAt = os.clock()
	local ps = LP:FindFirstChildOfClass("PlayerScripts")
	local client = ps and ps:FindFirstChild("Client")
	local shared = S.ReplicatedStorage:FindFirstChild("TDX_Shared")
	local common = shared and shared:FindFirstChild("Common")
	local function req(parent, name)
		local m = parent and parent:FindFirstChild(name)
		if not (m and m:IsA("ModuleScript")) then return nil end
		local ok, mod = Hash.Require(m)
		return ok and type(mod) == "table" and mod or nil
	end
	local gc = client and client:FindFirstChild("GameClass")
	local g = {
		RM = req(common, "ResourceManager"), Enums = req(common, "Enums"),
		PC = req(client, "PlayerClass"), GC = req(client, "GameClass"), TC = req(gc, "TowerClass"),
		PH = req(common, "PlacementHandler"),
	}
	if not (g.RM or g.PC) then return nil end
	-- keep looking until the match's own modules are there (Eleven can load before the game is set up)
	if g.RM and g.PC then AR.GameMods = g else AR.GamePartial = g end
	return g
end
function AR.Wrapper()
	local g = AR.Game()
	if not (g and g.PC and type(g.PC.GetLocalPlayerWrapper) == "function") then return nil end
	local ok, w = pcall(g.PC.GetLocalPlayerWrapper)
	return ok and type(w) == "table" and w or nil
end
function AR.TowerCost(name)
	local g = AR.Game()
	if not (g and g.RM and type(g.RM.GetTowerConfig) == "function") then return nil end
	local ok, cost = pcall(function() return g.RM.GetTowerConfig(name).UpgradePathData.BaseLevelData.Cost end)
	if not (ok and type(cost) == "number") then return nil end
	if g.GC and type(g.GC.GetTowerCostMultiplier) == "function" then
		local okM, m = pcall(g.GC.GetTowerCostMultiplier, name)
		if okM and type(m) == "number" then cost = cost * m end
	end
	return cost
end
-- your cash straight from the game's own player stats (nil outside a match)
function AR.GameCash()
	local w = AR.Wrapper()
	if w and type(w.Stats) == "table" then
		local ok, c = pcall(function() return w.Stats:GetCash() end)
		if ok and type(c) == "number" then return c end
	end
	return nil
end
function AR.Cash()
	local c = AR.GameCash()
	if c then return c end
	local ok, _, cash = pcall(Tele.Read)
	return ok and tonumber(cash) or nil
end
-- replacements come before re-upgrades: while a tower is being placed or waits for cash, upgrades hold
function AR.PlacingFirst()
	if AR.Placing then return true end
	for _, q in ipairs(AR.Queue) do
		if q.Why and string.find(q.Why, "cash", 1, true) then return true end
	end
	return false
end
-- the checks TDX runs before it lets you place a tower. ok, or false + the real reason
function AR.CanPlace(name)
	local w = AR.Wrapper()
	local stats = w and type(w.Stats) == "table" and w.Stats or nil
	local cost = AR.TowerCost(name)
	if cost then
		local enough
		if stats then
			local ok, has = pcall(function() return stats:HasCash(cost) end)
			if ok and type(has) == "boolean" then enough = has end
		end
		local cash = AR.Cash()
		if enough == nil and cash then enough = cash >= cost end
		if enough == false then
			return false, cash and ("needs $" .. U.Short(math.ceil(cost - cash)) .. " more cash") or ("needs $" .. U.Short(cost) .. " cash")
		end
	end
	if stats then
		local ok, full = pcall(function() return stats:MaxTowersReached() end)
		if ok and full == true then return false, "you're at the game's tower limit" end
	end
	if w then
		local ok, lim = pcall(function() return w:TowerTypeLimitReached(name) end)
		if ok and lim == true then return false, "the game's limit for this tower is reached" end
	end
	local g = AR.Game()
	if g and g.RM and g.Enums and g.TC then
		local ok, air = pcall(function()
			local cfg = g.RM.GetTowerConfig(name)
			return cfg.PlacementType == g.Enums.PlacementTypes.Air and not cfg.IgnoreAirPlacementLimit and g.TC.AirTowerLimitReached()
		end)
		if ok and air == true then return false, "the game's air tower limit is reached" end
	end
	return true
end
function AR.MaxLevels(a, b)
	if not a then return b end
	if not b then return a end
	local out = {}
	for i = 1, math.max(#a, #b) do out[i] = math.max(a[i] or 0, b[i] or 0) end
	return out
end
-- keep the level a tower was last seen at. One that's dying can report less than it had, or only one of its paths:
-- that never lowers it
function AR.SeeLevel(h, s, alive)
	local key = tostring(h)
	local was = AR.LastLv[key]
	if was == s then return end
	local a, b = AR.ParseLevel(s), AR.ParseLevel(was)
	if not a then return end
	if b and (not alive or #a < #b) then s = table.concat(AR.MaxLevels(a, b), " | ") end
	AR.LastLv[key] = s
end
-- did a tower's level go up between two readings?
function AR.Rose(was, now)
	local a, b = AR.ParseLevel(was), AR.ParseLevel(now)
	if not b then return false end
	if not a then return true end
	for p = 1, #b do if a[p] and b[p] > a[p] then return true end end
	return false
end
-- the next path to buy on the way to target: your old order first, then whatever is still missing. skip = paths the
-- game keeps refusing. nil when there's nothing to buy; then the second value says whether something is still missing
function AR.NextPath(lv, target, hist, skip)
	local n, left = {}, false
	local function want(p) return (lv[p] or 0) < (target[p] or 0) end
	for _, p in ipairs(hist or {}) do
		n[p] = (n[p] or 0) + 1
		if n[p] > (lv[p] or 0) and want(p) and not (skip and skip[p]) then return p end
	end
	for p = 1, #target do
		if want(p) then
			if not (skip and skip[p]) then return p end
			left = true
		end
	end
	return nil, left
end
-- buy one level and wait until it shows (up to 4s). Nothing else is sent meanwhile: a second call would buy a second
-- level. true when the tower went up
function AR.BuyOne(cur, path, who)
	local h, was, cash = cur.Hash, cur.Level, AR.Cash()
	AR.Upgrade(h, path, who)
	local t0, up, now = os.clock(), false, nil
	repeat
		task.wait(0.3)
		local okL, l = pcall(Hash.ObjLevel, cur.Obj)
		now = okL and l or nil
		up = AR.Rose(was, now)
	until up or not Live.Alive or os.clock() - t0 > ((type(cur.Obj) == "table" and okL) and 4 or 1.2)
	pcall(Reg.Rebuild)
	local after = AR.FindByHash(h)
	if after and after.Level ~= nil then
		now = after.Level
		up = up or AR.Rose(was, now)
	end
	if up then return true end
	-- when the level can be read, only a level change counts: cash can drop for other reasons (a replacement being
	-- placed), and counting that would skip a step
	if was ~= nil and now ~= nil then return false end
	local left = AR.Cash()
	if was == nil and cash == nil then return true end   -- nothing to go by: carry on with your old clicks
	return cash ~= nil and left ~= nil and left < cash
end
-- remember an upgrade Eleven bought, for re-upgrading the tower if it dies (the remote hook skips Eleven's own calls,
-- so this is the only place they're recorded)
function AR.NoteUpgrade(h, path)
	local key = tostring(h)
	AR.Hist[key] = AR.Hist[key] or {}
	table.insert(AR.Hist[key], path)
end
-- a replacement and what it has to get back to belong together from here on, whatever happens to its model
function AR.Claim(h, claim)
	local key = tostring(h)
	claim.Hash = h
	AR.Targets[key] = claim
	AR.Spots[key] = claim.Spot
	if claim.Old ~= nil then
		pcall(SR.Remap, claim.Old, h)
		UQ.Follow(claim.Old, h)
	end
end
-- one turn of a re-upgrade: buys a level, or notes what it's waiting for. Returns how long to wait before the next
-- turn. nil when it's over: then whether the tower is back at its old level, and why not
function AR.UpgradeTurn(job, st, claim)
	if not (Cfg.AutoReplace and Cfg.ReUpgrade) then return nil, false end
	job.Ability = nil
	if AR.PlacingFirst() then
		job.Why = "waiting - replacing towers first"
		return 0.5
	end
	if os.clock() - Reg.Last > 0.25 then pcall(Reg.Rebuild) end
	local cur, now = AR.FindByHash(claim.Hash), os.clock()
	if not cur then
		-- an upgrade swaps the model, so a tower can be off the list for a moment: only a death ends this
		if AR.Dead[tostring(claim.Hash)] then return nil, false, "it died again" end
		st.Lost = st.Lost or now
		if now - st.Lost > 8 then return nil, false, "it disappeared" end
		job.Why = "looking for it"
		return 0.3
	end
	st.Lost = nil
	local target, hist = claim.Target, claim.THist or {}
	local lv, path = AR.ParseLevel(cur.Level), nil
	if target and lv and #lv >= #target then
		-- level-driven: keep going until every path matches the old tower
		local left
		st.Blind = nil
		path, left = AR.NextPath(lv, target, hist, st.Skip)
		if not path then
			if left then return nil, false, "the game keeps refusing it" end
			return nil, true
		end
	else
		-- its level can't be read. Usually that passes; if it doesn't, replay your old clicks in order
		st.Blind = st.Blind or now
		if target and now - st.Blind < 8 then
			job.Why = "reading its level"
			return 0.5
		end
		path = hist[st.Done + 1]
		if not path then return nil, not target, target and "its level can't be read" or nil end
	end
	local can, why = AR.UpCheck(cur.Obj, cur.Name, path)
	if can == false then
		-- the game would refuse it right now: nothing is sent
		job.Why = why
		job.Ability = string.find(why, "ability", 1, true) ~= nil
		return job.Ability and 0.25 or 0.5
	end
	job.Why = "upgrading"
	if AR.BuyOne(cur, path, "reupgrade") then
		st.Bad[path], st.Misses = nil, 0
		st.Done += 1
		claim.Rests = 0
		AR.Stats.Upgrades += 1
		AR.NoteUpgrade(claim.Hash, path)
		return 0
	end
	if can then
		-- two towers being upgraded can both count on the same cash: that isn't the game saying no
		if AR.UpCheck(cur.Obj, cur.Name, path) == false then return 0.5 end
		st.Bad[path] = (st.Bad[path] or 0) + 1
		job.Why = "the game didn't take the upgrade - trying again"
		if st.Bad[path] >= ((claim.Rests or 0) > 0 and 1 or 3) then
			st.Skip[path] = true   -- the other path first
			return 0
		end
		return 2
	end
	st.Misses += 1
	job.Why = "waiting for cash"
	return math.min(3 + st.Misses, 10)   -- not enough cash yet: try again, a little slower each time
end
-- bring a replacement back to the old tower's level, following your old upgrade order. No time limit: it waits for
-- cash as long as the tower lives. If it has to stop early, AR.CatchUp starts it again
function AR.Reupgrade(e, claim)
	if claim.Job or not (Cfg.AutoReplace and Cfg.ReUpgrade) then return end
	local target, name = claim.Target, claim.Name
	local need = target == nil and #(claim.THist or {}) > 0
	for _, n in ipairs(target or {}) do need = need or n > 0 end
	if not need then
		Con.Log("INFO", name .. ": " .. (target and "the old one had no upgrades - nothing to buy back" or "no upgrade info from the old tower - leaving it at its base level"))
		return
	end
	local job = { Name = name, Why = "upgrading", Since = os.clock() }
	local st = { Done = 0, Misses = 0, Bad = {}, Skip = {} }
	AR.UpJobs[job] = true
	claim.Job = job
	task.spawn(function()
		local reached, why = false, nil
		local ok, err = pcall(function()
			-- the game can list a new tower before it has its hash
			local t0 = os.clock()
			while claim.Hash == nil and Live.Alive do
				local k, h = AR.Known[e.M], e.Hash
				if h == nil and k then h = k.Hash end
				if h ~= nil then AR.Claim(h, claim) break end
				if os.clock() - t0 > 15 then
					why = "the new tower has no hash"
					return
				end
				job.Why = "waiting for the game to list it"
				task.wait(0.25)
			end
			while Live.Alive do
				local wait, done, stop = AR.UpgradeTurn(job, st, claim)
				if not wait then
					reached, why = done, stop
					return
				end
				task.wait(wait)
			end
		end)
		AR.UpJobs[job], claim.Job = nil, nil
		if not ok then why = "error: " .. tostring(err) end
		local to = target and table.concat(target, " | ") or nil
		if st.Done > 0 then
			Con.Log("HASH", string.format("re-upgraded %s #%s (%d upgrade%s)%s", name, tostring(claim.Hash), st.Done, st.Done == 1 and "" or "s", reached and to and (", back at " .. to) or ""))
			Con.Event("upgraded", string.format("Re-upgraded %s  ·  %s", name, U.Plural(st.Done, "upgrade")))
			App.Flash("Re-upgraded " .. name, T.Green)
		end
		if why and not reached then
			-- look again later, a little less often each time
			claim.Rests = (claim.Rests or 0) + 1
			claim.Rest = os.clock() + math.min(15 * 2 ^ (claim.Rests - 1), 120)
			claim.Why = why
			local cur = AR.FindByHash(claim.Hash)
			Con.Log("WARN", string.format("%s #%s: re-upgrade stopped at %s%s (%s)", name, tostring(claim.Hash), cur and tostring(cur.Level) or "?", to and (" of " .. to) or "", why))
			if cur and not claim.Told then
				claim.Told = true
				Con.Event("warn", name .. " isn't back at " .. tostring(to) .. " yet: " .. why .. ". Trying again in a bit")
			end
		end
	end)
end
-- once a second: a replacement that still misses levels with nobody working on it gets picked up again
function AR.CatchUp()
	if not Cfg.ReUpgrade then return end
	local now = os.clock()
	for _, claim in pairs(AR.Targets) do
		if claim.Target and not claim.Job and now >= (claim.Rest or 0) then
			local e = AR.FindByHash(claim.Hash)
			local lv = e and AR.ParseLevel(e.Level)
			if lv and #lv >= #claim.Target and AR.NextPath(lv, claim.Target, claim.THist) then AR.Reupgrade(e, claim) end
		end
	end
end
-- a tower that's off the list, but not for good: it's dying, or waiting to be put back
function AR.Returning(h)
	if not Cfg.AutoReplace then return false end
	for _, q in ipairs(AR.Queue) do if Hash.Same(q.OldHash, h) then return true end end
	for _, k in pairs(AR.Limbo) do if Hash.Same(k.Hash, h) then return true end end
	return false
end
-- something of yours just died, is being put back, or is getting its levels back
function AR.Busy()
	if not Cfg.AutoReplace then return false end
	if AR.PlacingFirst() or next(AR.UpJobs) ~= nil then return true end
	local now = os.clock()
	for _, q in ipairs(AR.Queue) do if now - q.Since < 30 then return true end end
	for k in pairs(AR.Judging) do
		if k.Hash ~= nil and not AR.Dead[tostring(k.Hash)] and not AR.Sold[tostring(k.Hash)] and not AR.FindByHash(k.Hash) then return true end
	end
	return false
end

--// ----------------------------------------------------------
--// UPGRADE QUEUE
--// ----------------------------------------------------------
-- You line up "this tower to these levels" and Eleven buys one level at a time, the top entry first, the moment
-- the game's own checks pass (cash, rebuilding, ability in use). Replacing dead towers always goes first. The
-- queue lasts for the match (towers get new hashes every match), so it isn't saved.
UQ.List, UQ.Bought = {}, 0
function UQ.Find(h)
	if h == nil then return nil end
	for i, q in ipairs(UQ.List) do if Hash.Same(q.Hash, h) then return q, i end end
	return nil
end
function UQ.Text(t) return table.concat(t, " · ") end
-- add a tower (or change its target). true + "queued" / "updated", or false + why
function UQ.Add(e, target)
	if not (e and e.Hash ~= nil) then return false, "this tower has no hash yet" end
	local lv = AR.ParseLevel(e.Level)
	if not lv then return false, "can't read this tower's level" end
	local want, more = {}, false
	for p = 1, #lv do
		want[p] = math.max(math.floor(tonumber(target[p]) or lv[p]), lv[p])
		if want[p] > lv[p] then more = true end
	end
	if not more then return false, "pick a level above the one it has" end
	local q = UQ.Find(e.Hash)
	if q then
		q.Target, q.Refused, q.Misses, q.Why = want, 0, 0, "waiting"
		return true, "updated"
	end
	table.insert(UQ.List, { Hash = e.Hash, Name = e.Name, Target = want, Why = "waiting", Refused = 0, Misses = 0 })
	return true, "queued"
end
-- auto-replace put a queued tower back: its entry carries on with the new one
function UQ.Follow(old, new)
	local q = UQ.Find(old)
	if q and not UQ.Find(new) then q.Hash, q.Lost, q.Why = new, nil, "waiting" end
end
function UQ.Remove(h)
	local _, i = UQ.Find(h)
	if i then table.remove(UQ.List, i) end
end
function UQ.Move(i, d)
	local j = i + d
	if UQ.List[i] and UQ.List[j] then UQ.List[i], UQ.List[j] = UQ.List[j], UQ.List[i] end
end
function UQ.Drop(q, why, color, kind)
	UQ.Remove(q.Hash)
	local text = q.Name .. " #" .. tostring(q.Hash) .. " " .. why
	Con.Log("INFO", "upgrade queue: " .. text)
	Con.Event(kind or "info", text)
	App.Flash(text, color or T.Sub)
end
-- one step for the top entry. Returns how long to wait before the next step, and whether the queue has nothing to do
function UQ.Step()
	if #UQ.List == 0 then return 0.5, true end
	if not Cfg.UpgradeQueue then UQ.List[1].Why = "paused" return 0.5, true end
	-- a tower that just died keeps its place: auto-replace brings it back. Meanwhile the next one gets its turn
	local q, cur
	local now = os.clock()
	for _, x in ipairs(table.clone(UQ.List)) do
		cur = AR.FindByHash(x.Hash)
		if cur then
			q, x.Lost = x, nil
			break
		end
		if AR.Returning(x.Hash) then
			x.Lost, x.Why = nil, "waiting for its replacement"
		else
			x.Lost = x.Lost or now
			local sold = AR.Sold[tostring(x.Hash)] ~= nil and not (Cfg.AutoReplace and Cfg.ReplaceSold)
			if sold or now - x.Lost > (Cfg.AutoReplace and 6 or 2) then
				UQ.Drop(x, "is gone, so it was taken off the upgrade queue", T.Warn, "warn")
				return 0.2
			end
			x.Why = "looking for it"
		end
	end
	if not q then return 0.5, true end
	if AR.PlacingFirst() or next(AR.UpJobs) ~= nil then q.Why = "waiting - auto-replace goes first" return 1 end
	local lv = AR.ParseLevel(cur.Level)
	if not lv then q.Why = "can't read its level" return 2 end
	local path
	for p = 1, #q.Target do if lv[p] and lv[p] < q.Target[p] then path = p break end end
	if not path then
		UQ.Drop(q, "reached " .. UQ.Text(q.Target), T.Good, "upgraded")
		return 0.2
	end
	local can, why = AR.UpCheck(cur.Obj, cur.Name, path)
	if can == false then q.Why = why return 0.5 end   -- the game would refuse it: nothing is sent
	q.Why = "buying path " .. path .. " level " .. (lv[path] + 1)
	if AR.BuyOne(cur, path, "queue") then
		q.Refused, q.Misses = 0, 0
		UQ.Bought += 1
		AR.NoteUpgrade(cur.Hash, path)
		if SR.Recording then pcall(SR.OnUpgrade, cur.Hash, path, 1) end   -- you queued it, so it's part of your plan
		local after = AR.FindByHash(cur.Hash)
		Con.Log("HASH", string.format("upgrade queue: %s #%s path %d -> %s", q.Name, tostring(cur.Hash), path, after and tostring(after.Level) or "?"))
		return 0.1
	end
	if can == true then
		-- the game's own checks passed and it still said no: usually that path is maxed
		if not AR.FindByHash(cur.Hash) or AR.UpCheck(cur.Obj, cur.Name, path) == false then return 0.5 end   -- it died, or the cash went elsewhere
		q.Refused += 1
		if q.Refused >= 4 then
			UQ.Drop(q, "stopped at " .. tostring(cur.Level) .. ": the game didn't take path " .. path .. " (it may be maxed)", T.Warn, "warn")
			return 0.2
		end
		q.Why = "the game didn't take it - trying again"
		return 2
	end
	-- the game couldn't be asked first: most likely not enough cash yet. Look a little less often each time
	q.Misses += 1
	q.Why = "waiting for cash"
	return math.min(2 + q.Misses, 8)
end
function UQ.Loop()
	while Live.Alive do
		local ok, wait, idle = pcall(UQ.Step)
		if not ok then
			Con.Log("WARN", "upgrade queue: " .. tostring(wait))
			wait = 2
		elseif idle then
			-- nothing in your queue to buy: the guide's turn
			local okG, w = pcall(GD.UpStep)
			if not okG then
				Con.Log("WARN", "guide upgrades: " .. tostring(w))
				GD.Auto.Why, w = "something went wrong, trying again", 2
			end
			wait = w or wait
		else
			local okD, due = pcall(GD.UpDue)
			GD.Auto.Why, GD.Auto.Warn = okD and due and "your upgrade queue goes first" or nil, nil
		end
		task.wait(type(wait) == "number" and wait or 0.5)
	end
end

--// ----------------------------------------------------------
--// STRATEGY RECORDER
--// ----------------------------------------------------------
-- Records what you do in a match (place, upgrade, sell) with the wave and cash at the time, and saves it. Towers
-- are referred to by the step that placed them, never by hash: hashes are new every match, steps aren't.
-- Eleven's own auto-replace work is left out (it puts towers back, it isn't part of your plan). Upgrades bought by
-- the upgrade queue are your plan, so they're kept.
SR.File = "Eleven_strategies.json"
SR.Recording, SR.Rec, SR.ByHash, SR.Pending = false, nil, {}, {}
SR.Saved, SR.Loaded = {}, false
--// MAP NAME
-- Which map this match is on. TDX loads the map after the vote, so the name is looked for again every few seconds
-- until it's found (a recording that started during the vote gets it then). Clues, best first:
--   a name you gave this map (remembered by the shape of its path), a game value that holds a map's name, the
--   folder the map's path is in, a model named after a map, a map's name on your screen.
-- Only a single clear answer counts: the vote boards show several maps at once, and that means "not yet".
SR.UNKNOWN = "unknown map"
SR.MAPS = {   -- Tower Defense X maps (from the TDX wiki). Names you type are added to these
	"Anchor Fort", "Summit", "Highrise", "Oil Rig", "Outpost", "Forge", "Research Base", "Western",
	"Ancient Sky Island", "Apocalypse", "Blox Out", "Junction", "Moon Outpost", "Singularity", "Treasure Cove", "Baseplate Toilet",
	"Lava World", "Borderlands", "Santa's Stronghold", "Assembly Line", "Chalet", "Cow Annoyance", "Danger Beach", "GDI Port City",
	"Hakurei Shrine", "Limbo", "Military Harbor", "Purgatory", "Route", "Secret Forest", "Simulation", "Vapor City", "Vinland",
	"Military Base", "Pond", "Calamity Factorium", "Hellspire", "Ragnarok", "Arctic Research Base", "Fortress Snowlyn",
	"Dead End Valley", "Gas Station", "Misleading Pond", "Obscure Island", "Scorched Passage", "SFOTH", "Sorrows Harbor",
	"Survival 202", "Unforgiving Winter", "Volcanic Mishap", "Winter Fort", "Super Secret Forest", "Toilet City",
	"The Really Long Map", "Grasslands", "Carrier", "Asteroid", "Baseplate", "Blade Works", "Deserted Island",
}
-- values that never are a map's name
SR.MAP_NOT = { [""] = true, none = true, ["nil"] = true, null = true, lobby = true, voting = true, vote = true, map = true, maps = true,
	unknown = true, unknownmap = true, loading = true, intermission = true, waiting = true, random = true, default = true,
	["false"] = true, ["true"] = true, tbd = true, empty = true, nothing = true, changemaps = true, override = true, overridemap = true }
-- value names that hold the map that was picked
SR.MAP_KEYS = { map = true, mapname = true, currentmap = true, selectedmap = true, chosenmap = true, activemap = true, mapchosen = true,
	mapselected = true, currentmapname = true, loadedmap = true }
-- folder names that say nothing about which map it is
SR.MAP_GENERIC = { workspace = true, map = true, maps = true, currentmap = true, game = true, world = true, level = true, levels = true,
	stage = true, folder = true, model = true, environment = true, geometry = true, scenery = true, decor = true, decorations = true,
	terrain = true, assets = true, misc = true, important = true, ignore = true, debris = true, gameplay = true, mapfolder = true,
	enemies = true, towers = true, path = true, paths = true, nodes = true, waypoints = true, track = true, route = true, routes = true }
function SR.MapKey(s) return string.lower((string.gsub(tostring(s or ""), "[^%w]", ""))) end
-- a folder name like MapHolder or Waypoints, not a map's name
function SR.GenericName(s)
	local k = SR.MapKey(s)
	if SR.MAP_GENERIC[k] or AA.PATH_WORDS[k] or string.match(k, "^path%d*$") or string.match(k, "^route%d*$") then return true end
	for _, w in ipairs({ "map", "folder", "holder", "container", "storage", "workspace", "path", "node", "waypoint", "spawn", "lobby", "vote" }) do
		if string.find(k, w, 1, true) then return true end
	end
	return false
end
-- value names about another map than this one (the last match's, a favourite, the next vote)
SR.MAP_OTHER = { "last", "prev", "next", "fav", "best", "unlock", "record", "vote", "option", "choice", "board", "queue" }
function SR.OtherMapKey(k)
	for _, w in ipairs(SR.MAP_OTHER) do if string.find(k, w, 1, true) then return true end end
	return false
end
-- every map name Eleven knows: the built-in list and the names you gave maps. key -> name
function SR.KnownMaps()
	local rev = tostring(SR.KnownRev or 0)
	if SR.KnownCache and SR.KnownAt == rev then return SR.KnownCache end
	local out = {}
	for _, n in ipairs(SR.MAPS) do out[SR.MapKey(n)] = n end
	if type(Cfg.MapPrints) == "table" then
		for _, n in pairs(Cfg.MapPrints) do if type(n) == "string" and SR.MapKey(n) ~= "" then out[SR.MapKey(n)] = n end end
	end
	SR.KnownCache, SR.KnownAt = out, rev
	return out
end
function SR.KnownMap(text)
	if type(text) ~= "string" then return nil end
	return SR.KnownMaps()[SR.MapKey(text)]
end
function SR.NameLike(s)
	if type(s) ~= "string" or #s < 3 or #s > 40 then return false end
	if not string.find(s, "%a") or string.find(s, "[\n\r/\\]") or string.find(s, "://") then return false end
	return not SR.MAP_NOT[SR.MapKey(s)]
end
-- the shape of the map's path: the same map always gives the same text
function SR.MapPrint()
	local ok, lines = pcall(AA.Paths)
	if not ok or type(lines) ~= "table" or #lines == 0 then return nil end
	local function r(v) return math.floor(v / 4 + 0.5) end
	local parts = {}
	for _, l in ipairs(lines) do
		local a, b = l.P[1], l.P[#l.P]
		if a and b then table.insert(parts, string.format("%d,%d,%d,%d,%d", r(a.X), r(a.Z), r(b.X), r(b.Z), math.floor((l.Len or 0) / 10 + 0.5))) end
	end
	if #parts == 0 then return nil end
	table.sort(parts)
	return "p" .. #parts .. ":" .. table.concat(parts, ";")
end
-- game values: attributes and StringValues with "map" in their name, on the usual holders and in state folders
function SR.MapValues()
	local holders, out = { workspace, S.ReplicatedStorage, LP }, {}
	for _, root in ipairs({ S.ReplicatedStorage, workspace }) do
		for _, c in ipairs(root:GetChildren()) do
			if #holders > 300 then break end
			if c:IsA("Folder") or c:IsA("Configuration") then
				table.insert(holders, c)
				if root == S.ReplicatedStorage then
					for _, cc in ipairs(c:GetChildren()) do
						if cc:IsA("Folder") or cc:IsA("Configuration") then table.insert(holders, cc) end
					end
				end
			end
		end
	end
	local function add(text, key, where)
		if type(text) == "string" then table.insert(out, { Text = text, Key = SR.MapKey(key), Where = where }) end
	end
	for _, h in ipairs(holders) do
		local okA, attrs = pcall(function() return h:GetAttributes() end)
		if okA and type(attrs) == "table" then
			for k, v in pairs(attrs) do
				if type(v) == "string" and string.find(string.lower(k), "map", 1, true) then add(v, k, h.Name .. "@" .. k) end
			end
		end
		if h ~= workspace then
			for _, c in ipairs(h:GetChildren()) do
				local l = string.lower(c.Name)
				if string.find(l, "map", 1, true) then
					if c:IsA("StringValue") then add(c.Value, c.Name, h.Name .. "." .. c.Name)
					elseif c:IsA("ObjectValue") and typeof(c.Value) == "Instance" then add(c.Value.Name, c.Name, h.Name .. "." .. c.Name) end
				end
			end
		else
			for _, k in ipairs({ "Map", "MapName", "CurrentMap" }) do
				local c = workspace:FindFirstChild(k)
				if c and c:IsA("StringValue") then add(c.Value, k, "Workspace." .. k) end
			end
		end
	end
	return out
end
-- models and folders named after a map, a few levels into the workspace
function SR.MapModels()
	local known, seen, count = SR.KnownMaps(), {}, 0
	local function look(node, depth)
		for _, c in ipairs(node:GetChildren()) do
			count += 1
			if count > 6000 then return end
			if (c:IsA("Model") or c:IsA("Folder")) and not D.Containers[c] and not c:FindFirstChildOfClass("Humanoid") then
				local name = known[SR.MapKey(c.Name)]
				if name then seen[name] = c:GetFullName() end
				if depth < 3 then look(c, depth + 1) end
			end
		end
	end
	pcall(look, workspace, 0)
	return seen
end
-- a map's name on your screen (the game's own windows, not Eleven's)
function SR.MapOnScreen()
	local known, seen = SR.KnownMaps(), {}
	local pg = LP:FindFirstChildOfClass("PlayerGui")
	if not pg then return seen end
	local list = pg:GetDescendants()
	if #list > 20000 then return seen end
	for _, d in ipairs(list) do
		if (d:IsA("TextLabel") or d:IsA("TextButton")) and d.Visible and d.Text ~= "" and #d.Text <= 60
			and not App.Own(d) then
			local t = string.gsub(d.Text, "<[^>]+>", "")
			t = string.gsub(t, "^%s*[Mm][Aa][Pp]%s*[:%-]%s*", "")
			local name = known[SR.MapKey(t)]
			if name and SR.GuiShown(d, pg) then seen[name] = d:GetFullName() end
		end
	end
	return seen
end
-- really on screen: it and everything it's in are visible, in a window that's switched on
function SR.GuiShown(d, root)
	local i = d
	while i and i ~= root do
		if i:IsA("GuiObject") and not i.Visible then return false end
		if i:IsA("LayerCollector") and not i.Enabled then return false end
		i = i.Parent
	end
	return true
end
function SR.Only(set)
	local one, n, where = nil, 0, nil
	for k, v in pairs(set) do n += 1 one, where = k, v end
	if n == 1 then return one, where end
	return nil, n
end
-- name, where it came from
function SR.MapFind()
	local job = game.JobId
	local print = SR.MapPrint()
	-- you named it in this match
	local set = G.ElevenMapSet
	if type(set) == "table" and set.Job == job and type(set.Name) == "string" and (set.Print == nil or print == nil or set.Print == print) then
		return set.Name, "you named it"
	end
	-- you named this map before
	if print and type(Cfg.MapPrints) == "table" and type(Cfg.MapPrints[print]) == "string" then
		return Cfg.MapPrints[print], "you named it before"
	end
	-- a game value holding a map's name (one map, or one under a "current map" kind of name)
	local vals = SR.MapValues()
	local strong, picked, weak = {}, {}, {}
	for _, v in ipairs(vals) do
		local name = SR.KnownMap(v.Text)
		if name and SR.OtherMapKey(v.Key) then
			-- not this map
		elseif name then
			strong[name] = v.Where
			if SR.MAP_KEYS[v.Key] then picked[name] = v.Where end
		elseif SR.MAP_KEYS[v.Key] and SR.NameLike(v.Text) then
			weak[v.Text] = v.Where
		end
	end
	local name, where = SR.Only(picked)
	if name then return name, "game value " .. where end
	name, where = SR.Only(strong)
	if name then return name, "game value " .. where end
	-- the folder the map's path is in
	local okP, lines = pcall(AA.Paths)
	local pathKnown, pathWeak = {}, {}
	if okP and type(lines) == "table" then
		for _, l in ipairs(lines) do
			local segs = string.split(tostring(l.Name or ""), ".")
			local firstOther
			for i, s in ipairs(segs) do
				local n2 = SR.KnownMap(s)
				if n2 then pathKnown[n2] = l.Name end
				if i > 1 and i < #segs and not firstOther and not SR.GenericName(s) then
					firstOther = s
				end
			end
			if firstOther and SR.NameLike(firstOther) then pathWeak[firstOther] = l.Name end
		end
	end
	name, where = SR.Only(pathKnown)
	if name then return name, "path " .. where end
	-- a model named after a map
	local models = SR.MapModels()
	name, where = SR.Only(models)
	if name then return name, "model " .. where end
	-- on your screen
	local screen = SR.MapOnScreen()
	name, where = SR.Only(screen)
	if name then return name, "on screen " .. where end
	-- not a known map, but the game calls it the map
	name, where = SR.Only(weak)
	if name then return name, "game value " .. where end
	name, where = SR.Only(pathWeak)
	if name then return name, "path " .. where end
	-- a Map folder with a single map model in it
	local m = workspace:FindFirstChild("Map")
	if m then
		local models2 = {}
		for _, c in ipairs(m:GetChildren()) do if c:IsA("Model") or c:IsA("Folder") then table.insert(models2, c) end end
		if #models2 == 1 and SR.NameLike(models2[1].Name) and not SR.GenericName(models2[1].Name) then return models2[1].Name, "Workspace.Map" end
		local v = m:GetAttribute("Name")
		if SR.NameLike(v) then return v, "Workspace.Map@Name" end
	end
	return SR.UNKNOWN, nil
end
-- looked up again every 3 seconds until found, then every 15
function SR.MapInfo()
	local c = SR.MapCache
	local now = os.clock()
	local again = c and c.Name ~= SR.UNKNOWN and 15 or ((now - (Live.Start or 0) < 180) and 3 or 10)
	if c and c.Job == game.JobId and now - c.At < again then return c.Name, c.From end
	local ok, name, from = pcall(SR.MapFind)
	if not ok then
		Con.Log("WARN", "map name: " .. tostring(name))
		name, from = SR.UNKNOWN, nil
	end
	if c and c.Name ~= name and name ~= SR.UNKNOWN then Con.Log("INFO", "map: " .. name .. " (" .. tostring(from) .. ")") end
	SR.MapCache = { Job = game.JobId, At = now, Name = name, From = from }
	return name, from
end
function SR.MapName()
	if Live.Lobby then return SR.UNKNOWN end
	return (SR.MapInfo())
end
function SR.MapSame(a, b) return SR.MapKey(a) == SR.MapKey(b) end
-- what you typed, as a map's name: a known map when it is one ("purg" is Purgatory), else as typed
function SR.CanonMap(text)
	text = string.gsub(string.gsub(tostring(text or ""), "^%s+", ""), "%s+$", "")
	text = string.sub(text, 1, 40)
	if text == "" or SR.MAP_NOT[SR.MapKey(text)] then return nil end
	local known = SR.KnownMaps()
	local k = SR.MapKey(text)
	if known[k] then return known[k] end
	if #k >= 3 then
		local hit
		for kk, n in pairs(known) do
			if string.sub(kk, 1, #k) == k then
				if hit and hit ~= n then hit = false break end
				hit = n
			end
		end
		if hit then return hit end
	end
	return text
end
-- recordings saved earlier in this match without a map get it
function SR.FixSaved(name)
	if not name or name == SR.UNKNOWN then return 0 end
	SR.Load()
	local n = 0
	for _, r in ipairs(SR.Saved) do
		if r.Job == game.JobId and (r.Map == nil or r.Map == SR.UNKNOWN) then
			SR.SetRecMap(r, name)
			n += 1
		end
	end
	if n > 0 then SR.Write() end
	return n
end
-- a recording's map, and its name too if the name was made from the map
function SR.SetRecMap(r, name)
	local old = tostring(r.Map or SR.UNKNOWN)
	r.Map = name
	if type(r.Name) == "string" and old ~= name and string.sub(r.Name, 1, #old + 2) == old .. "  " then
		r.Name = name .. string.sub(r.Name, #old + 1)
	end
end
-- you name the map you're on. Kept for this match, and for good by the shape of its path when Eleven can read it.
-- Empty clears it, so the map is found by itself again
function SR.NameMap(text)
	local name = SR.CanonMap(text)
	local print = SR.MapPrint()
	local prints = type(Cfg.MapPrints) == "table" and table.clone(Cfg.MapPrints) or {}
	if not name then
		G.ElevenMapSet = nil
		if print then prints[print] = nil end
		Cfg.MapPrints = prints
		pcall(Store.Save)
		SR.MapCache, SR.KnownRev = nil, (SR.KnownRev or 0) + 1
		return nil, false
	end
	G.ElevenMapSet = { Job = game.JobId, Print = print, Name = name }
	if print then
		prints[print] = name
		Cfg.MapPrints = prints
		pcall(Store.Save)
	end
	SR.MapCache, SR.KnownRev = nil, (SR.KnownRev or 0) + 1
	if SR.Rec and SR.Rec.Map ~= name then
		SR.Rec.Map = name
		SR.Rev = (SR.Rev or 0) + 1
	end
	SR.FixSaved(name)
	Con.Log("INFO", "map named " .. name .. (print and " (remembered by its path)" or " (for this match)"))
	return name, print ~= nil
end
-- while recording: the map that loaded after the vote goes into the recording
function SR.MapStep()
	if Live.Lobby then return end
	local name = SR.MapName()
	if name == SR.UNKNOWN then return end
	local rec = SR.Rec
	if SR.Recording and rec and (rec.Map == nil or rec.Map == SR.UNKNOWN) then
		rec.Map = name
		SR.Rev = (SR.Rev or 0) + 1
		Con.Log("INFO", "macro recorder: the map is " .. name)
	end
	if SR.FixedFor ~= game.JobId .. "|" .. name then
		SR.FixedFor = game.JobId .. "|" .. name
		SR.FixSaved(name)
	end
end
-- for Copy report: what Eleven sees that could say which map this is
function SR.MapReport()
	local out = {}
	local name, from = SR.MapInfo()
	local print = SR.MapPrint()
	table.insert(out, string.format("MAP  %s  from=%s  path-shape=%s  named=%d", tostring(name), tostring(from or "-"), print and "yes" or "no",
		type(Cfg.MapPrints) == "table" and AR.Count(Cfg.MapPrints) or 0))
	local vals = {}
	for _, v in ipairs(SR.MapValues()) do
		if #vals < 12 then table.insert(vals, v.Where .. "=" .. string.sub(v.Text, 1, 30)) end
	end
	table.insert(out, "  values: " .. (#vals > 0 and table.concat(vals, ", ") or "-"))
	local okP, lines = pcall(AA.Paths)
	local pl = {}
	if okP and type(lines) == "table" then for i, l in ipairs(lines) do if i <= 4 then table.insert(pl, tostring(l.Name) .. " (" .. #l.P .. ")") end end end
	table.insert(out, "  paths: " .. (#pl > 0 and table.concat(pl, ", ") or "-"))
	local ms, ss = {}, {}
	for n, w in pairs(SR.MapModels()) do if #ms < 8 then table.insert(ms, n .. " @ " .. w) end end
	for n, w in pairs(SR.MapOnScreen()) do if #ss < 8 then table.insert(ss, n .. " @ " .. w) end end
	table.insert(out, "  models: " .. (#ms > 0 and table.concat(ms, ", ") or "-"))
	table.insert(out, "  on screen: " .. (#ss > 0 and table.concat(ss, ", ") or "-"))
	local top = {}
	for _, c in ipairs(workspace:GetChildren()) do
		if #top >= 30 then break end
		if not c:IsA("Terrain") and not c:IsA("Camera") and not (c:IsA("Model") and S.Players:GetPlayerFromCharacter(c)) then
			table.insert(top, c.Name .. "[" .. c.ClassName .. "," .. #c:GetChildren() .. "]")
		end
	end
	table.insert(out, "  workspace: " .. table.concat(top, ", "))
	local m = workspace:FindFirstChild("Map")
	if m then
		local kids = {}
		for _, c in ipairs(m:GetChildren()) do if #kids < 20 then table.insert(kids, c.Name .. "[" .. c.ClassName .. "]") end end
		table.insert(out, "  Map: " .. table.concat(kids, ", "))
	end
	return out
end
function SR.Now()
	local d = App.Data or {}
	return d.Wave, AR.Cash(), SR.Rec and (os.clock() - SR.Rec.Started) or 0
end
function SR.Add(step)
	local rec = SR.Rec
	if not rec then return end
	step.Wave, step.Cash, step.T = SR.Now()
	step.T = math.floor(step.T * 10 + 0.5) / 10
	table.insert(rec.Steps, step)
	step.I = #rec.Steps
	SR.Rev = (SR.Rev or 0) + 1
	return step
end
function SR.OnPlace(name, raw, rot)
	if type(name) ~= "string" then return end
	local pos = typeof(raw) == "CFrame" and raw.Position or raw
	if typeof(pos) ~= "Vector3" then return end
	local step = SR.Add({ K = "place", Tower = name, Pos = AR.Enc(raw), Rot = rot })
	if step then table.insert(SR.Pending, { Step = step.I, Name = name, Pos = pos, T = os.clock() }) end
end
function SR.OnUpgrade(h, path, levels)
	local ref = SR.ByHash[tostring(h)]
	if not ref then return end   -- a tower that isn't part of this recording (a teammate's, or not matched yet)
	for _ = 1, levels or 1 do SR.Add({ K = "upgrade", Ref = ref, Path = path }) end
end
function SR.OnSell(h)
	local ref = SR.ByHash[tostring(h)]
	if not ref then return end
	SR.Add({ K = "sell", Ref = ref })
	SR.ByHash[tostring(h)] = nil
end
-- a tower auto-replace put back gets a new hash: keep it tied to the same step
function SR.Remap(old, new)
	local ref = SR.ByHash[tostring(old)]
	if ref then
		SR.ByHash[tostring(old)] = nil
		SR.ByHash[tostring(new)] = ref
	end
end
-- tie each recorded placement to the tower that appeared for it (same type, same spot, just placed)
function SR.Track()
	if not SR.Recording or #SR.Pending == 0 then return end
	local now = os.clock()
	for i = #SR.Pending, 1, -1 do
		local p = SR.Pending[i]
		if now - p.T > 15 then
			table.remove(SR.Pending, i)
			Con.Log("WARN", "recording: no tower appeared for step " .. p.Step .. " (" .. p.Name .. ")")
		else
			for _, e in ipairs(Reg.List) do
				if e.Mine and e.Hash ~= nil and not SR.ByHash[tostring(e.Hash)] and not SR.Before[tostring(e.Hash)] then
					local pos = D.Pivot(e.M)
					if pos and AR.Flat(pos, p.Pos) < 4 and (AR.Key(e.Name) == AR.Key(p.Name) or AR.Flat(pos, p.Pos) < 1.5) then
						SR.ByHash[tostring(e.Hash)] = p.Step
						table.remove(SR.Pending, i)
						break
					end
				end
			end
		end
	end
end
function SR.Start()
	if SR.Recording then return end
	pcall(Reg.Rebuild)
	SR.Rec = { Version = 1, Map = SR.MapName(), Job = game.JobId, Place = game.PlaceId, Started = os.clock(), Created = os.date("%Y-%m-%d %H:%M"), Steps = {} }
	SR.ByHash, SR.Pending, SR.Before = {}, {}, {}
	for _, e in ipairs(Reg.List) do if e.Hash ~= nil then SR.Before[tostring(e.Hash)] = true end end
	SR.Recording = true
	-- towers you already have become the first steps, so a recording started mid-match still gives a whole guide
	local have = 0
	for _, e in ipairs(Reg.List) do
		if e.Mine and e.Hash ~= nil and not e.Blocked then
			local k = AR.Known[e.M]
			local raw = (k and k.Raw) or (k and k.PlacePos) or AR.Ground(e.M) or D.Pivot(e.M)
			if raw then
				local step = SR.Add({ K = "place", Tower = (k and k.PlaceName) or e.Name, Pos = AR.Enc(raw), Rot = k and k.Rot or nil, Start = true })
				SR.ByHash[tostring(e.Hash)] = step.I
				local lv = AR.ParseLevel(e.Level)
				for p, n in ipairs(lv or {}) do
					for _ = 1, n do SR.Add({ K = "upgrade", Ref = step.I, Path = p, Start = true }) end
				end
				have += 1
			end
		end
	end
	Con.Log("INFO", "macro recorder: started on " .. SR.Rec.Map .. (have > 0 and (" with " .. have .. " towers already placed") or ""))
	return have
end
function SR.Stop(name)
	if not SR.Recording then return nil end
	SR.Recording = false
	local rec = SR.Rec
	SR.Rec = nil
	if not rec or #rec.Steps == 0 then return nil end
	-- a match recorded by itself where you did nothing (only towers that were already there) isn't worth keeping
	if rec.Auto then
		local mine = 0
		for _, st in ipairs(rec.Steps) do if not st.Start then mine += 1 end end
		if mine == 0 then
			SR.AutoRev = nil
			SR.Load()
			SR.Write()   -- drops its "(auto-saved)" copy
			return nil
		end
	end
	rec.Started = nil
	if rec.Map == nil or rec.Map == SR.UNKNOWN then
		SR.MapCache = nil
		local okM, m = pcall(SR.MapName)
		if okM and m then rec.Map = m end
	end
	local waves = 0
	for _, s in ipairs(rec.Steps) do if type(s.Wave) == "number" and s.Wave > waves then waves = s.Wave end end
	rec.Waves = waves
	rec.Name = (name and name ~= "") and name or (rec.Map .. "  ·  " .. rec.Created)
	SR.Load()
	table.insert(SR.Saved, 1, rec)
	if rec.Auto then SR.Prune() end
	SR.Write()
	Con.Event("info", "Saved macro " .. rec.Name .. "  ·  " .. #rec.Steps .. " steps")
	-- one you started yourself becomes a guide, however it ends (Stop, or the match sending you back to the lobby).
	-- Ones recorded by themselves don't, or every match would add a guide: their Guide button makes one
	if not rec.Auto then
		local okG, g = pcall(GD.FromMacro, rec)
		if okG and g then
			Con.Event("info", "Made the guide " .. g.Name .. "  ·  " .. #g.Steps .. " steps")
		else
			Con.Log("WARN", "recording to guide: " .. tostring(g))
		end
	end
	return rec
end
-- matches recorded by themselves: only the newest few are kept. Ones you recorded, imported or kept always stay
function SR.Prune()
	local keep = math.clamp(math.floor(tonumber(Cfg.RecordKeep) or 25), 1, 200)
	local n = 0
	for i = 1, #SR.Saved do
		local r = SR.Saved[i]
		if r and r.Auto then n += 1 end
	end
	local over = n - keep
	for i = #SR.Saved, 1, -1 do
		if over <= 0 then break end
		if SR.Saved[i].Auto and SR.Saved[i] ~= SR.Rec then
			table.remove(SR.Saved, i)
			over -= 1
		end
	end
end
-- a recording made by itself that you want to keep for good
function SR.Keep(rec)
	rec.Auto = nil
	SR.Write()
end
-- "Record every match": starts once per match, a few seconds in (the tower list is ready by then). Pressing
-- Stop yourself stops it for the rest of that match
function SR.AutoStep()
	if not Cfg.RecordAll or Live.Lobby or SR.Recording then return nil end
	if G.ElevenAutoRec == game.JobId or os.clock() - Live.Start < 4 then return nil end
	if not AR.Hooked() then
		if not SR.AutoWarned then
			SR.AutoWarned = true
			Con.Log("WARN", "record every match: recording needs the remote hook, and this executor doesn't have one")
		end
		return nil
	end
	G.ElevenAutoRec = game.JobId
	local have = SR.Start()
	if SR.Rec then SR.Rec.Auto = true end
	Con.Event("info", "Recording this match (record every match is on)")
	return true, have
end
function SR.Load()
	if SR.Loaded then return end
	SR.Loaded = true
	if not (Store.Can and isfile(SR.File)) then return end
	local ok, data = pcall(function() return S.HttpService:JSONDecode(readfile(SR.File)) end)
	if ok and type(data) == "table" and type(data.Strategies) == "table" then
		for _, r in ipairs(data.Strategies) do
			if type(r) == "table" and type(r.Steps) == "table" and type(r.Name) == "string" then table.insert(SR.Saved, r) end
		end
	elseif not ok then
		Con.Log("WARN", "couldn't read " .. SR.File .. ": " .. tostring(data))
	end
end
function SR.Write()
	if not Store.Can then return false end
	local ok, err = pcall(function() writefile(SR.File, S.HttpService:JSONEncode({ Version = 1, Strategies = SR.Saved })) end)
	if not ok then Con.Log("WARN", "couldn't save " .. SR.File .. ": " .. tostring(err)) end
	return ok
end
-- the match ending (you get teleported out) is the usual way a recording ends, so it's saved as it goes:
-- every 10 seconds while something changed, as "(auto-saved)". Stopping replaces it with the finished one.
function SR.Autosave()
	if not SR.Recording or not SR.Rec or #SR.Rec.Steps == 0 then return end
	if SR.Rev == SR.AutoRev or os.clock() - (SR.AutoAt or 0) < 10 then return end
	SR.AutoRev, SR.AutoAt = SR.Rev, os.clock()
	SR.Load()
	local snap = table.clone(SR.Rec)
	snap.Started = nil
	snap.Name = snap.Map .. "  ·  " .. snap.Created .. "  (auto-saved)"
	snap.Unfinished = true
	local list = { snap }
	for _, r in ipairs(SR.Saved) do table.insert(list, r) end
	if Store.Can then pcall(function() writefile(SR.File, S.HttpService:JSONEncode({ Version = 1, Strategies = list })) end) end
end
function SR.Delete(rec)
	local i = table.find(SR.Saved, rec)
	if i then table.remove(SR.Saved, i) SR.Write() end
end
-- "Place Farm", "Upgrade Farm (step 3) path 1", "Sell Farm (step 3)"
function SR.Describe(rec, s)
	local function towerOf(ref) local p = rec.Steps[ref] return p and p.Tower or "?" end
	if s.K == "place" then return "Place " .. tostring(s.Tower) end
	if s.K == "upgrade" then return "Upgrade " .. towerOf(s.Ref) .. " (step " .. tostring(s.Ref) .. ")  path " .. tostring(s.Path) end
	if s.K == "sell" then return "Sell " .. towerOf(s.Ref) .. " (step " .. tostring(s.Ref) .. ")" end
	return tostring(s.K)
end

--// ----------------------------------------------------------
--// RECORDINGS ARE GUIDES
--// ----------------------------------------------------------
-- TDX looks for macros, so Eleven never plays a recording back by itself. Stopping a recording turns it into a
-- guide (GD.FromMacro) that you follow by hand. SR.Play stays nil so older checks read "nothing is playing".
SR.Play = nil
function SR.Playing() return false end
function SR.MapDiffers(rec)
	local now = SR.MapName()
	return rec.Map ~= nil and not SR.MapSame(rec.Map, now) and rec.Map ~= SR.UNKNOWN and now ~= SR.UNKNOWN, now
end

--// ----------------------------------------------------------
--// SHARING STRATEGIES  (a code you copy, a friend pastes)
--// ----------------------------------------------------------
-- "ELEVEN1:" + base64 of a compact JSON copy of the strategy. Importing checks every step before anything is
-- saved: a code is someone else's text, so only the fields a strategy needs are kept, with sane values.
SR.CODE_PREFIX = "ELEVEN1:"
SR.B64CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
function SR.B64(s)
	local A, out = SR.B64CHARS, {}
	for i = 1, #s, 3 do
		local a, b, c = string.byte(s, i, i + 2)
		local n = a * 65536 + (b or 0) * 256 + (c or 0)
		local c1, c2, c3, c4 = n // 262144 % 64, n // 4096 % 64, n // 64 % 64, n % 64
		out[#out + 1] = string.sub(A, c1 + 1, c1 + 1) .. string.sub(A, c2 + 1, c2 + 1) .. (b and string.sub(A, c3 + 1, c3 + 1) or "=") .. (c and string.sub(A, c4 + 1, c4 + 1) or "=")
	end
	return table.concat(out)
end
function SR.UnB64(s)
	local map = {}
	for i = 1, 64 do map[string.sub(SR.B64CHARS, i, i)] = i - 1 end
	s = string.gsub(s, "[^%w%+/]", "")
	local out = {}
	for i = 1, #s, 4 do
		local n1, n2 = map[string.sub(s, i, i)], map[string.sub(s, i + 1, i + 1)]
		if not (n1 and n2) then return nil end
		local n3, n4 = map[string.sub(s, i + 2, i + 2)], map[string.sub(s, i + 3, i + 3)]
		local n = n1 * 262144 + n2 * 4096 + (n3 or 0) * 64 + (n4 or 0)
		out[#out + 1] = string.char(n // 65536 % 256)
		if n3 then out[#out + 1] = string.char(n // 256 % 256) end
		if n4 then out[#out + 1] = string.char(n % 256) end
	end
	return table.concat(out)
end
local function round(x, d) local m = 10 ^ d return math.floor(x * m + 0.5) / m end
function SR.Export(rec)
	local steps = {}
	for _, s in ipairs(rec.Steps) do
		local w = type(s.Wave) == "number" and s.Wave or -1
		if s.K == "place" then
			local p = s.Pos or {}
			local pos
			if p.t == "cf" and type(p.c) == "table" then
				pos = {}
				for i, v in ipairs(p.c) do pos[i] = round(v, 4) end
			else
				pos = { round(p.x or 0, 3), round(p.y or 0, 3), round(p.z or 0, 3) }
			end
			table.insert(steps, { "p", s.Tower, pos, type(s.Rot) == "number" and s.Rot or false, w, s.Start and 1 or 0 })
		elseif s.K == "upgrade" then
			table.insert(steps, { "u", s.Ref, s.Path, w, s.Start and 1 or 0 })
		elseif s.K == "sell" then
			table.insert(steps, { "s", s.Ref, w })
		end
	end
	local data = { v = 1, n = rec.Name, m = rec.Map, w = rec.Waves or 0, c = rec.Created or "", s = steps }
	return SR.CODE_PREFIX .. SR.B64(S.HttpService:JSONEncode(data))
end
-- a code -> a strategy ready to save, or nil + why
function SR.Decode(code)
	code = tostring(code or "")
	local at = string.find(code, SR.CODE_PREFIX, 1, true)
	if not at then return nil, "that isn't an Eleven macro code (they start with " .. SR.CODE_PREFIX .. ")" end
	local raw = SR.UnB64(string.sub(code, at + #SR.CODE_PREFIX))
	if not raw then return nil, "the code is damaged (was all of it copied?)" end
	local ok, data = pcall(function() return S.HttpService:JSONDecode(raw) end)
	if not ok or type(data) ~= "table" then return nil, "the code is damaged (was all of it copied?)" end
	if data.v ~= 1 then return nil, "this code is from a newer Eleven - update Eleven first" end
	if type(data.s) ~= "table" or #data.s == 0 then return nil, "the code has no steps" end
	if #data.s > 5000 then return nil, "the code has too many steps" end
	local function num(v) return type(v) == "number" and v == v and math.abs(v) < 1e7 end
	local function text(v, max)
		if type(v) ~= "string" then return nil end
		v = string.gsub(v, "[%c]", "")
		return string.sub(v, 1, max)
	end
	local rec = { Version = 1, Steps = {}, Imported = true }
	rec.Name = text(data.n, 60) or "Imported macro"
	if rec.Name == "" then rec.Name = "Imported macro" end
	rec.Map = text(data.m, 60) or "unknown map"
	rec.Created = text(data.c, 20) or ""
	for i, a in ipairs(data.s) do
		if type(a) ~= "table" then return nil, "step " .. i .. " is damaged" end
		local k = a[1]
		local wv = a[(k == "s" and 3) or (k == "p" and 5) or 4]
		local wave = (num(wv) and wv >= 0) and wv or nil
		local s
		if k == "p" then
			local name, pos = text(a[2], 60), a[3]
			if not name or name == "" or type(pos) ~= "table" then return nil, "step " .. i .. " is damaged" end
			local enc
			if #pos == 3 and num(pos[1]) and num(pos[2]) and num(pos[3]) then
				enc = { t = "v3", x = pos[1], y = pos[2], z = pos[3] }
			elseif #pos == 12 then
				for j = 1, 12 do if not num(pos[j]) then return nil, "step " .. i .. " is damaged" end end
				enc = { t = "cf", c = { table.unpack(pos, 1, 12) } }
			else
				return nil, "step " .. i .. " is damaged"
			end
			s = { K = "place", Tower = name, Pos = enc, Rot = num(a[4]) and a[4] or nil, Start = a[6] == 1 or nil }
		elseif k == "u" or k == "s" then
			local ref = a[2]
			if not (num(ref) and ref % 1 == 0 and ref >= 1 and ref < i and rec.Steps[ref] and rec.Steps[ref].K == "place") then return nil, "step " .. i .. " points at a tower that isn't there" end
			if k == "u" then
				local path = a[3]
				if not (num(path) and path % 1 == 0 and path >= 1 and path <= 3) then return nil, "step " .. i .. " is damaged" end
				s = { K = "upgrade", Ref = ref, Path = path, Start = a[5] == 1 or nil }
			else
				s = { K = "sell", Ref = ref }
			end
		else
			return nil, "step " .. i .. " is damaged"
		end
		s.Wave, s.I = wave, i
		rec.Steps[i] = s
	end
	local waves = 0
	for _, s in ipairs(rec.Steps) do if s.Wave and s.Wave > waves then waves = s.Wave end end
	rec.Waves = waves
	return rec
end
function SR.Import(code)
	local rec, why = SR.Decode(code)
	if not rec then return nil, why end
	SR.Load()
	-- the same strategy imported twice, or a name you already use: keep both, numbered
	local base, n, taken = rec.Name, 1, true
	while taken do
		taken = false
		for _, r in ipairs(SR.Saved) do if r.Name == rec.Name then taken = true break end end
		if taken then n += 1 rec.Name = base .. " (" .. n .. ")" end
	end
	table.insert(SR.Saved, 1, rec)
	SR.Write()
	Con.Event("info", "Imported macro " .. rec.Name .. "  ·  " .. #rec.Steps .. " steps")
	return rec
end

--// ----------------------------------------------------------
--// GUIDES  (strats you play by hand: the loadout it needs, then each step, and a window that shows what's next)
--// ----------------------------------------------------------
-- A guide is one step per line: what to do, how many, the level, the tower.
--   place 1 farm
--   place 4 2-x oil derrick        (4 Oil Derricks, path 1 at level 2)
--   place 2 2-x/2 sniper           (level 2 on either path)
--   upgrade 2 3-x oil derrick
--   remove 1 farm
-- A wave ("W5 place ...") and a tip after a dash are optional. "Loadout: ..." / "Map: ..." / "Mode: ..." lines set those too. While a guide runs, a step that
-- places, upgrades or sells moves on by itself once Eleven sees your towers match it; abilities and notes move on
-- when you press Next.
GD.File = "Eleven_guides.json"
GD.List, GD.Loaded = {}, false
GD.Run = nil
GD.CODE_PREFIX = "ELEVENGUIDE1:"
GD.TOWERS = {
	"AA Turret", "Armored Factory", "Artillery", "Aviator", "Barracks", "Behemoth Factory", "Bubble Blower", "Chicken House",
	"Combat Drone", "Combat Medic", "Commander", "Commando", "Cryo Blaster", "Cryo Helicopter", "Cryo Mortar", "Cryo Ranger", "EDJ",
	"Farm", "Flametrooper", "Golden Juggernaut", "Golden Minelayer", "Golden Mobster", "Golden Ranger", "Golden Warship", "Goo Gunner",
	"Grenadier", "Helicopter", "Icebreaker", "Jet Trooper", "John", "Juggernaut", "Laser Gunner", "Machine Gunner", "Medic",
	"Minelayer", "Missile Trooper", "MLRS", "Mobster", "Noob Tuber", "Oil Derrick", "Operator", "Patrol Boat", "Phaser", "Psycho Slayer",
	"Railgunner", "Ranger", "Refractor", "Relic", "Scarecrow", "Scout", "Scout Helicopter", "Sentry", "Shield Tower", "Shock Trooper",
	"Shotgunner", "Slammer Base", "Sniper", "Stinger", "Toxicnator", "Troll Tower", "Void Traitor", "War Machine Factory", "Warship",
	"XWM Turret", "Zed",
}
GD.VERBS = {
	place = "place", put = "place", build = "place", deploy = "place", drop = "place", plop = "place", buy = "place", get = "place", add = "place",
	upgrade = "upgrade", upg = "upgrade", up = "upgrade", level = "upgrade", lvl = "upgrade",
	sell = "sell", remove = "sell", rem = "sell", delete = "sell",
	ability = "ability", use = "ability", activate = "ability", fire = "ability", trigger = "ability", press = "ability",
	note = "note", tip = "note", info = "note",
}
GD.NUMBERS = { one = 1, two = 2, three = 3, four = 4, five = 5, six = 6, seven = 7, eight = 8, nine = 9, ten = 10 }
GD.MAX_STEPS, GD.MAX_TEXT = 300, 20000
function GD.Key(name)
	if type(name) ~= "string" then return "" end
	local k = App.ImgKey and App.ImgKey(name)
	return k or string.lower((string.gsub(name, "[^%w]", "")))
end
function GD.Same(a, b) return GD.Key(a) ~= "" and GD.Key(a) == GD.Key(b) end
function GD.Trim(s) return (string.gsub(string.gsub(tostring(s or ""), "^%s+", ""), "%s+$", "")) end
-- a tower named in a guide: one from its loadout, else one Eleven knows. "snipers" and "goo" work
function GD.Tower(word, loadout)
	word = GD.Trim(word)
	if word == "" then return nil end
	local w = string.lower((string.gsub(word, "[^%w]", "")))
	if w == "" then return nil end
	local tries = { w }
	if #w > 3 and string.sub(w, -1) == "s" then table.insert(tries, string.sub(w, 1, -2)) end
	if #w > 4 and string.sub(w, -2) == "es" then table.insert(tries, string.sub(w, 1, -3)) end
	for _, list in ipairs({ loadout or {}, GD.TOWERS }) do
		for _, t in ipairs(tries) do
			for _, name in ipairs(list) do
				local k = string.lower((string.gsub(name, "[^%w]", "")))
				if k == t or GD.Key(name) == t then return name end
			end
		end
		-- the start of a name: "goo" -> Goo Gunner, when only one fits
		for _, t in ipairs(tries) do
			if #t >= 3 then
				local hit
				for _, name in ipairs(list) do
					local k = string.lower((string.gsub(name, "[^%w]", "")))
					if string.sub(k, 1, #t) == t then
						if hit and hit ~= name then hit = false break end
						hit = name
					end
				end
				if hit then return hit end
			end
		end
	end
	return nil
end
-- the longest run of words at the start of text that is a tower: "Goo Gunner to 3" -> Goo Gunner, "to 3"
function GD.TowerAtStart(text, loadout)
	local words = {}
	for w in string.gmatch(text, "%S+") do table.insert(words, w) end
	for n = math.min(4, #words), 1, -1 do
		local phrase = table.concat(words, " ", 1, n)
		phrase = string.gsub(phrase, "'s$", "")
		local t = GD.Tower(phrase, loadout)
		if t then return t, table.concat(words, " ", n + 1) end
	end
	return nil, text
end
-- one line of a guide -> a step (or nil for a blank line), meta { Loadout | Map | Mode }, problem
function GD.ParseLine(line, loadout)
	line = GD.Trim(string.gsub(line, "[%c]", " "))
	if line == "" or string.match(line, "^#") or string.match(line, "^//") or string.match(line, "^%-%-") then return nil end
	local low = string.lower(line)
	local key = string.match(low, "^(%a+)%s*[:=]%s*.+$")
	if key == "loadout" or key == "towers" then
		local raw = string.match(line, "^%a+%s*[:=]%s*(.+)$")
		local list = {}
		for part in string.gmatch((string.gsub(raw, "%s+and%s+", ",")), "[^,/|;]+") do
			local t = GD.Tower(part, nil) or GD.Trim(part)
			if t ~= "" and #list < 10 then table.insert(list, t) end
		end
		return nil, { Loadout = list }
	elseif key == "map" then return nil, { Map = GD.Trim(string.match(line, "^%a+%s*[:=]%s*(.+)$")) }
	elseif key == "mode" or key == "difficulty" then return nil, { Mode = GD.Trim(string.match(line, "^%a+%s*[:=]%s*(.+)$")) }
	end
	local s = {}
	-- numbering like "3." or "3)" at the start is just a list
	line = string.gsub(line, "^%d+[%.%)]%s+", "")
	-- the wave: "W5", "Wave 5", "[W5]", "(wave 5)", or "at wave 5" anywhere
	local rest = line
	local w, after = string.match(rest, "^[%[%(]?[Ww][Aa][Vv][Ee]%s*(%d+)[%]%)]?%s*[:%-%.]?%s*(.*)$")
	if not w then w, after = string.match(rest, "^[%[%(]?[Ww]%s*(%d+)[%]%)]?%s*[:%-%.]?%s*(.*)$") end
	if w then s.Wave, rest = tonumber(w), after end
	if not s.Wave then
		local lowr = string.lower(rest)
		for _, pre in ipairs({ "at", "on", "by", "in", "before", "from" }) do
			local a, b = string.find(lowr, "%f[%a]" .. pre .. "%s+wave%s*%d+")
			if a then
				s.Wave = tonumber(string.match(string.sub(lowr, a, b), "(%d+)$"))
				rest = string.sub(rest, 1, a - 1) .. " " .. string.sub(rest, b + 1)
				rest = GD.Trim((string.gsub(string.gsub(rest, "%(%s*%)", ""), "%s*,%s*$", "")))
				break
			end
		end
	end
	-- a tip after a dash or a bar, or in brackets at the end (unless the brackets say which path or level)
	rest = string.gsub(string.gsub(rest, "%s\226\128\147%s", " - "), "%s\226\128\148%s", " - ")
	local main, tip = string.match(rest, "^(.-)%s+[%-|]%s+(.+)$")
	if not main then
		local m2, t2 = string.match(rest, "^(.-)%s*%(([^%(%)]+)%)%s*$")
		local tl = string.lower(t2 or "")
		if m2 and not string.find(tl, "path", 1, true) and not string.match(tl, "%d%s*[%-/|]%s*%d") then main, tip = m2, t2 end
	end
	if main and GD.Trim(main) ~= "" then rest, s.Tip = GD.Trim(main), GD.Trim(tip) end
	-- what to do
	local first, more = string.match(rest, "^(%S+)%s*(.*)$")
	first = first and string.lower((string.gsub(first, "[:,%.]$", ""))) or ""
	local kind = GD.VERBS[first]
	if kind then
		rest = more or ""
	else
		-- no verb: "2 Farms" or "Farm" means place, anything else is a note
		local bare = string.gsub(string.gsub(rest, "^%d+%s*[xX]?%s+", ""), "^[%dxX%-/%?%*]+%-[%dxX%-/%?%*]*%s+", "")
		local t = GD.TowerAtStart(bare, loadout)
		kind = t and "place" or "note"
	end
	s.K = kind
	if kind == "note" then
		s.Text = rest ~= "" and rest or line
		return s
	end
	-- how many, the level and the tower, in any order: "4 2-x oil derrick", "oil derrick x4", "all farm"
	local count, spec, words = nil, nil, {}
	for tok in string.gmatch(rest, "%S+") do
		local t = string.lower(tok)
		local sp = GD.Spec(t)
		if not count and #words == 0 and string.match(t, "^%d+$") then count = tonumber(t)
		elseif not count and string.match(t, "^x%d+$") then count = tonumber(string.sub(t, 2))
		elseif not count and string.match(t, "^%d+x$") then count = tonumber(string.sub(t, 1, -2))
		elseif not count and #words == 0 and GD.NUMBERS[t] then count = GD.NUMBERS[t]
		elseif #words == 0 and t == "all" then s.All = true
		elseif sp and not spec then spec = sp
		else table.insert(words, tok) end
	end
	s.Count = math.clamp(count or 1, 1, 50)
	local tower, tail = GD.TowerAtStart(table.concat(words, " "), loadout)
	local problem
	if tower then
		s.Tower = tower
	else
		local guess = table.concat(words, " ")
		guess = GD.Trim(string.match(guess, "^(.-)%s+[Tt][Oo]%s") or guess)
		if kind ~= "ability" then
			s.Tower = guess ~= "" and guess or nil
			problem = guess ~= "" and ("which tower is " .. guess .. "?") or "which tower?"
		end
		tail = ""
	end
	tail = GD.Trim(tail or "")
	if kind == "upgrade" and not spec and tail ~= "" then
		-- the long way: "farm to 3", "farm path 2 to 3"
		local low2 = string.lower(tail)
		local p = string.match(low2, "path%s*(%d)") or string.match(low2, "p(%d)")
		if string.find(low2, "bottom", 1, true) or string.find(low2, "right", 1, true) or string.find(low2, "second", 1, true) then p = p or "2" end
		local l = string.match(low2, "to%s*(%d+)") or string.match(low2, "lvl%s*(%d+)") or string.match(low2, "level%s*(%d+)")
		if not l then
			local nums = {}
			for d in string.gmatch((string.gsub(low2, "path%s*%d", "")), "%d+") do table.insert(nums, d) end
			l = nums[#nums]
		end
		l = tonumber(l)
		if l then spec = (tonumber(p) == 2) and { { nil, l } } or { { l, nil } } end
	end
	if spec and kind ~= "ability" and kind ~= "sell" then s.Spec = spec end
	if kind == "upgrade" and not s.Spec then problem = problem or "upgrade to which level? (like 2-x or x-3)" end
	if kind == "ability" then
		if tail ~= "" then s.Text = tail end
		if not s.Tower and not s.Text then s.Text = rest end
	end
	return s, nil, problem
end
-- a level: "2-x" path 1 at 2, "x-2" path 2 at 2, "2-1" both, "2-x/2" or "2-x/x-2" either path at 2.
-- -> list of { path 1 at least, path 2 at least } (nil = any), or nil if it isn't a level
function GD.Spec(t)
	t = string.gsub(string.lower(tostring(t or "")), "\194\183", "-")
	if not string.find(t, "[%-/]") then return nil end
	local alts, first = {}, nil
	for part in string.gmatch(t, "[^/]+") do
		local a, b = string.match(part, "^([%dx%?%*]+)%-%-?([%dx%?%*]+)$")
		if a then
			local alt = { tonumber(a), tonumber(b) }
			if alt[1] == nil and alt[2] == nil then return nil end
			table.insert(alts, alt)
			first = first or alt
		elseif first and string.match(part, "^%d+$") then
			-- "2-x/2": the other path at 2
			local n = tonumber(part)
			if first[1] == nil then table.insert(alts, { n, nil }) else table.insert(alts, { nil, n }) end
		else
			return nil
		end
	end
	for _, alt in ipairs(alts) do
		if (alt[1] or 0) > 20 or (alt[2] or 0) > 20 then return nil end
	end
	return #alts > 0 and alts or nil
end
function GD.SpecText(spec)
	if not spec then return "" end
	local out = {}
	for _, alt in ipairs(spec) do table.insert(out, tostring(alt[1] or "x") .. "-" .. tostring(alt[2] or "x")) end
	return table.concat(out, " or ")
end
function GD.Meets(lv, spec)
	for _, alt in ipairs(spec) do
		if (alt[1] == nil or (lv[1] or 0) >= alt[1]) and (alt[2] == nil or (lv[2] or 0) >= alt[2]) then return true end
	end
	return false
end
-- all of a guide's text -> steps, meta, problems { { Line, Why } }
function GD.Parse(text, loadout)
	text = string.sub(tostring(text or ""), 1, GD.MAX_TEXT)
	local steps, meta, problems = {}, {}, {}
	local n = 0
	for line in string.gmatch(text .. "\n", "([^\n]*)\n") do
		n += 1
		local ok, s, m, why = pcall(GD.ParseLine, line, meta.Loadout or loadout)
		if not ok then
			table.insert(problems, { Line = n, Why = "couldn't read this line" })
		else
			if m then
				for k, v in pairs(m) do meta[k] = v end
			end
			if s and #steps < GD.MAX_STEPS then
				s.Line = n
				table.insert(steps, s)
				if why then table.insert(problems, { Line = n, Why = why }) end
			end
		end
	end
	return steps, meta, problems
end
function GD.Describe(s)
	local n = (s.Count or 1) > 1 and (s.Count .. "× ") or ""
	local t = tostring(s.Tower or "?")
	local lv = s.Spec and GD.SpecText(s.Spec) or nil
	if s.K == "place" then return "Place " .. n .. t .. (lv and (" at " .. lv) or "") end
	if s.K == "upgrade" then return "Upgrade " .. (s.All and "all " or n) .. t .. " to " .. (lv or "?") end
	if s.K == "sell" then return "Remove " .. (s.All and "all " or n) .. t end
	if s.K == "ability" then return "Use " .. (s.Tower and (t .. (s.Text and (": " .. s.Text) or "'s ability")) or tostring(s.Text or "an ability")) end
	return tostring(s.Text or "")
end
-- saved guides
function GD.Load()
	if GD.Loaded then return end
	GD.Loaded = true
	if not (Store.Can and isfile(GD.File)) then return end
	local ok, data = pcall(function() return S.HttpService:JSONDecode(readfile(GD.File)) end)
	if ok and type(data) == "table" and type(data.Guides) == "table" then
		for _, g in ipairs(data.Guides) do
			if type(g) == "table" and type(g.Name) == "string" then
				g.Text = type(g.Text) == "string" and g.Text or ""
				g.Loadout = type(g.Loadout) == "table" and g.Loadout or {}
				g.Id = type(g.Id) == "string" and g.Id or GD.NewId()
				GD.Refresh(g)
				table.insert(GD.List, g)
			end
		end
	elseif not ok then
		Con.Log("WARN", "couldn't read " .. GD.File .. ": " .. tostring(data))
	end
end
function GD.Write()
	if not Store.Can then return false end
	local out = {}
	for _, g in ipairs(GD.List) do
		table.insert(out, { Id = g.Id, Name = g.Name, Map = g.Map or "", Mode = g.Mode or "", Loadout = g.Loadout or {}, Text = g.Text or "",
			Created = g.Created, Updated = g.Updated, Imported = g.Imported })
	end
	local ok, err = pcall(function() writefile(GD.File, S.HttpService:JSONEncode({ Version = 1, Guides = out })) end)
	if not ok then Con.Log("WARN", "couldn't save " .. GD.File .. ": " .. tostring(err)) end
	return ok
end
function GD.NewId()
	GD.IdN = (GD.IdN or 0) + 1
	return string.format("g%x%x%x", os.time(), math.random(0, 0xfffff), GD.IdN)
end
-- re-read a guide's text: its steps, and the loadout / map / mode lines in it
function GD.Refresh(g)
	local steps, meta, problems = GD.Parse(g.Text, g.Loadout)
	g.Steps, g.Problems = steps, problems
	if meta.Loadout and #meta.Loadout > 0 then g.Loadout = meta.Loadout end
	if meta.Map and meta.Map ~= "" then g.Map = SR.CanonMap(meta.Map) or meta.Map end
	if meta.Mode and meta.Mode ~= "" then g.Mode = meta.Mode end
	return g
end
function GD.New(name)
	GD.Load()
	local g = { Id = GD.NewId(), Name = name or "New guide", Map = "", Mode = "", Loadout = {}, Text = "", Created = os.date("%Y-%m-%d %H:%M") }
	g.Updated = g.Created
	GD.Refresh(g)
	table.insert(GD.List, 1, g)
	GD.Write()
	return g
end
function GD.Save(g)
	g.Name = string.sub(GD.Trim(g.Name), 1, 40)
	if g.Name == "" then g.Name = "Guide" end
	g.Text = string.sub(tostring(g.Text or ""), 1, GD.MAX_TEXT)
	g.Updated = os.date("%Y-%m-%d %H:%M")
	GD.Refresh(g)
	GD.Write()
	GD.Rev = (GD.Rev or 0) + 1
end
function GD.Delete(g)
	if GD.Run and GD.Run.G == g then GD.End() end
	local i = table.find(GD.List, g)
	if i then table.remove(GD.List, i) GD.Write() end
	GD.Rev = (GD.Rev or 0) + 1
end
function GD.Find(id)
	GD.Load()
	for _, g in ipairs(GD.List) do if g.Id == id then return g end end
	return nil
end
-- which of the loadout towers you have equipped: list of { Name, Have }, missing count (nil if your loadout can't be read)
function GD.LoadoutCheck(g)
	local mine = AR.LoadoutFromSlots(LP)
	local out, missing = {}, 0
	for _, name in ipairs(g.Loadout or {}) do
		local have = nil
		if mine then
			have = false
			for _, m in ipairs(mine) do if GD.Same(m, name) then have = true break end end
			if not have then missing += 1 end
		end
		table.insert(out, { Name = name, Have = have })
	end
	return out, mine and missing or nil
end
-- your towers right now, by type: { [key] = { Count, Levels = { {p1, p2}, ... } } }
function GD.Mine()
	local out = {}
	for _, e in ipairs(Reg.List) do
		if e.Mine and not e.Blocked then
			local k = GD.Key(e.Name)
			local t = out[k] or { Count = 0, Levels = {} }
			t.Count += 1
			table.insert(t.Levels, AR.ParseLevel(e.Level) or { 0, 0 })
			out[k] = t
		end
	end
	return out
end
-- what the guide's towers of one kind should look like after step i. One entry per tower: the levels it can be at (more
-- than one for "2-x/x-2"). A step you skipped with Next counts for nothing
function GD.PlanAt(t, spec)
	for _, lv in ipairs(t) do if not GD.Meets(lv, spec) then return false end end
	return true
end
function GD.Plan(g, i, key)
	local R, list, placed = GD.Run, {}, false
	local skipped = R and R.G == g and R.Skipped or {}
	local function lift(t, spec)
		local out, seen = {}, {}
		for _, lv in ipairs(t) do
			for _, alt in ipairs(GD.Meets(lv, spec) and { lv } or spec) do
				local new = { math.max(lv[1], alt[1] or 0), math.max(lv[2], alt[2] or 0) }
				local id = new[1] .. "-" .. new[2]
				if not seen[id] then
					seen[id] = true
					table.insert(out, new)
				end
			end
		end
		return out
	end
	-- the entry that's lowest by a score
	local function lowest(score)
		local best, low
		for n, t in ipairs(list) do
			local v = score(t)
			if v and (not low or v < low) then best, low = n, v end
		end
		return best
	end
	for j = 1, i do
		local x = g.Steps[j]
		if x.Tower and GD.Key(x.Tower) == key then
			local n, spec = x.Count or 1, not skipped[j] and x.Spec or nil
			if x.K == "place" then
				placed = true
				for _ = 1, n do table.insert(list, spec and lift({ { 0, 0 } }, spec) or { { 0, 0 } }) end
			elseif x.K == "sell" then
				-- nobody says which one you sold: most likely the lowest
				for _ = 1, x.All and #list or math.min(n, #list) do
					table.remove(list, lowest(function(t) return t[1][1] + t[1][2] end))
				end
			elseif x.K == "upgrade" and spec then
				local open = 0
				for _, t in ipairs(list) do if not GD.PlanAt(t, spec) then open += 1 end end
				if x.All then n = open end
				-- a guide that upgrades towers it never placed means ones you already had
				for _ = 1, n - (placed and #list or open) do table.insert(list, { { 0, 0 } }) end
				for _ = 1, n do
					local at = lowest(function(t)
						if GD.PlanAt(t, spec) then return nil end
						local low
						for _, lv in ipairs(t) do
							for _, alt in ipairs(spec) do
								local miss, extra = GD.Missing(lv, alt, 3)
								local v = miss and miss * 100 + extra or 1e6
								if not low or v < low then low = v end
							end
						end
						return low
					end)
					if not at then break end
					list[at] = lift(list[at], spec)
				end
			end
		end
	end
	return list
end
-- the numbers behind step i: how many of its tower you have and should have after it, and how many are at its level
-- and should be (the last two only for a step with a level)
function GD.Counts(g, i, mine)
	local s = g.Steps[i]
	local k = GD.Key(s.Tower)
	local have = mine[k] or { Count = 0, Levels = {} }
	-- how many of this tower you should have after this step
	local want = 0
	for j = 1, i do
		local x = g.Steps[j]
		if x.Tower and GD.Key(x.Tower) == k then
			if x.K == "place" then want += x.Count or 1
			elseif x.K == "sell" then want = x.All and 0 or math.max(0, want - (x.Count or 1)) end
		end
	end
	if not s.Spec then return have.Count, want end
	-- at the level: every tower the guide has at that level or above it by then. After "place 2 3-x farm", the step
	-- "place 2 1-x farm" wants four at 1-x, or the two new ones would never get theirs
	local need = 0
	if s.All then
		need = math.max(1, have.Count)
	else
		for _, t in ipairs(GD.Plan(g, i, k)) do if GD.PlanAt(t, s.Spec) then need += 1 end end
	end
	local n = 0
	for _, lv in ipairs(have.Levels) do if GD.Meets(lv, s.Spec) then n += 1 end end
	return have.Count, want, n, need
end
-- how far step i is, judging by your towers: done?, have, need (for the window: "2 of 4 placed")
function GD.Status(g, i, mine)
	local s = g.Steps[i]
	if not s or not s.Tower or (s.K ~= "place" and s.K ~= "upgrade" and s.K ~= "sell") then return false end
	local have, want, n, need = GD.Counts(g, i, mine)
	if s.K == "sell" then return have <= want, have, want end
	if s.K == "place" and have < want then return false, have, want, "placed" end
	if not s.Spec then return s.K == "place", have, want, "placed" end
	return n >= need, n, need, "at " .. GD.SpecText(s.Spec)
end
-- is step i done? (abilities and notes never are by themselves: you press Next)
function GD.Done(g, i, mine)
	return (GD.Status(g, i, mine)) == true
end
-- start following a guide. In the lobby it shows your loadout, and carries on in your next match
function GD.Begin(g, at)
	if not g or #g.Steps == 0 then return false, "this guide has no steps yet" end
	GD.Run = { G = g, I = math.clamp(at or 1, 1, #g.Steps + 1), Manual = {}, Skipped = {}, Started = os.clock() }
	GD.SaveRun()
	Con.Log("INFO", "guide: " .. g.Name .. " (" .. #g.Steps .. " steps)")
	return true
end
function GD.End()
	GD.Run = nil
	Cfg.GuideRun = false
	pcall(Store.Save)
end
function GD.SaveRun()
	local R = GD.Run
	if not R then return end
	Cfg.GuideRun = { Id = R.G.Id, I = R.I, At = os.time(), Job = game.JobId, Lobby = Live.Lobby and true or false }
	pcall(Store.Save)
end
-- after a restart in the same match, or the match after you pressed Begin in the lobby
function GD.Resume()
	local r = Cfg.GuideRun
	if type(r) ~= "table" or type(r.Id) ~= "string" then return false end
	local g = GD.Find(r.Id)
	local fresh = type(r.At) == "number" and os.time() - r.At < 20 * 60
	if not g or not fresh then GD.End() return false end
	local at = (r.Job == game.JobId and type(r.I) == "number") and r.I or 1
	if r.Lobby and not Live.Lobby then at = 1 end
	GD.Begin(g, at)
	return true
end
function GD.Next()
	local R = GD.Run
	if not R then return end
	if R.I <= #R.G.Steps then
		local okD, done = pcall(GD.Done, R.G, R.I, GD.Mine())
		R.Manual[R.I], R.Skipped[R.I] = true, okD and not done or nil
		R.I += 1
	end
	R.Hold = nil
	R.Rev = (R.Rev or 0) + 1
	GD.SaveRun()
end
function GD.Back()
	local R = GD.Run
	if not R or R.I <= 1 then return end
	R.I -= 1
	R.Manual[R.I], R.Skipped[R.I] = nil, nil
	R.Hold = R.I   -- stay on it even if it looks done, until Next
	R.Rev = (R.Rev or 0) + 1
	GD.SaveRun()
end
-- every tick: move past steps that are done
function GD.Step()
	local R = GD.Run
	if not R or Live.Lobby then return nil end
	local g = R.G
	local moved = 0
	local mine = GD.Mine()
	while R.I <= #g.Steps and R.Hold ~= R.I and (R.Manual[R.I] or GD.Done(g, R.I, mine)) do
		R.I += 1
		moved += 1
	end
	if moved > 0 then
		R.Rev = (R.Rev or 0) + 1
		R.MovedAt = os.clock()
		GD.SaveRun()
	end
	return moved
end
-- UPGRADES BOUGHT FOR YOU  (off until you switch it on)
-- While you follow a guide, the step you're on can buy its own levels: "upgrade 4 3-x oil derrick", or the 2-x in
-- "place 4 2-x oil derrick", each tower as soon as you placed it. One level at a time, from UQ.Loop, so nothing else is
-- ever bought in the same moment. Auto-replace and your own upgrade queue go first. Placing, selling, abilities and notes
-- stay yours.
GD.Auto = { Bought = 0, Tries = {}, Bad = {} }   -- Why: what it's waiting for, shown on the guide card
-- how far a tower is from one way of meeting a level: levels missing, and levels it has that weren't asked for.
-- nil when the game can't do it: only one path goes past the lock level
function GD.Missing(lv, alt, lock)
	local miss, extra, high = 0, 0, 0
	for p = 1, 2 do
		local have = lv[p] or 0
		if alt[p] then miss += math.max(0, alt[p] - have) else extra += have end
		if lock and math.max(have, alt[p] or 0) >= lock then high += 1 end
	end
	if high > 1 then return nil end
	return miss, extra
end
-- the tower to upgrade next for a step, and the path: the one that's closest to the level, then the one with the
-- fewest levels on the other path (two 2-x Snipers stay 2-x when the step wants two x-2). Or nil + why not.
-- A place step means the towers you place for it: ones an earlier step already has at their level come last, and
-- of two that are the same, the newest goes first
function GD.UpPick(g, i, bad)
	local s = g.Steps[i]
	local key, best, path, bo = GD.Key(s.Tower), nil, nil, nil
	local placing, earlier = s.K == "place", {}
	for j = 1, i - 1 do
		local x = g.Steps[j]
		if placing and x.Spec and x.Tower and GD.Key(x.Tower) == key and (x.K == "place" or x.K == "upgrade") then table.insert(earlier, x.Spec) end
	end
	local function before(a, b)
		for n = 1, #a do if a[n] ~= b[n] then return a[n] < b[n] end end
		return false
	end
	local seen, unread, refused = false, false, false
	for _, e in ipairs(Reg.List) do
		if e.Mine and not e.Blocked and e.Hash ~= nil and GD.Key(e.Name) == key then
			local lv = AR.ParseLevel(e.Level)
			if not lv then unread = true
			elseif not GD.Meets(lv, s.Spec) then
				seen = true
				local okL, lock = pcall(function() return rawget(e.Obj.LevelHandler, "PathLockLevel") end)
				local taken, at = 0, 0
				for _, spec in ipairs(earlier) do if GD.Meets(lv, spec) then taken = 1 end end
				if placing then at = (AR.Spots[tostring(e.Hash)] or {}).At or 0 end
				for _, alt in ipairs(s.Spec) do
					local miss, extra = GD.Missing(lv, alt, okL and tonumber(lock) or nil)
					if miss then
						local go
						for p = 2, 1, -1 do
							if alt[p] and (lv[p] or 0) < alt[p] then
								if bad[tostring(e.Hash) .. "/" .. p] then refused = true else go = p end
							end
						end
						local order = { taken, miss, extra, -at }
						if go and (not best or before(order, bo)) then best, path, bo = e, go, order end
					end
				end
			end
		end
	end
	if best then return best, path end
	if refused then return nil, "the game won't take it, so upgrade this one yourself" end
	if unread then return nil, "can't read its level" end
	return nil, seen and "none of them can still get there" or ("place another " .. tostring(s.Tower) .. " first")
end
-- does the step you're on have a level to buy right now? While you're still placing, only for the towers that are there
function GD.UpDue()
	local R = GD.Run
	if not (R and Cfg.GuideUpgrade) or Live.Lobby then return false end
	local s = R.G.Steps[R.I]
	if not s or not s.Spec or not s.Tower or (s.K ~= "upgrade" and s.K ~= "place") then return false end
	local wave = App.Data and App.Data.Wave
	if s.Wave and type(wave) == "number" and wave < s.Wave then return false end
	local have, want, n, need = GD.Counts(R.G, R.I, GD.Mine())
	if s.K == "place" then need -= math.max(0, want - have) end
	return n < need
end
-- one step, when the upgrade queue has nothing to do. Returns how long to wait before the next one
function GD.UpStep()
	local R, A = GD.Run, GD.Auto
	A.Why, A.Warn = nil, nil
	if not GD.UpDue() then return nil end
	local i = R.I
	local s = R.G.Steps[i]
	local at = table.concat({ R.G.Id, i, tostring(R.G.Updated) }, ":")
	if A.At ~= at then A.At, A.N, A.Told = at, 0, nil table.clear(A.Tries) table.clear(A.Bad) end
	-- a tower that just died is missing from the count: wait for it to be back instead of upgrading another one
	if AR.Busy() then A.Why = "auto-replace goes first" return 0.5 end
	local e, path = GD.UpPick(R.G, i, A.Bad)
	if not e then
		A.Why, A.Warn = path, true
		if next(A.Bad) ~= nil and not A.Told then
			A.Told = true
			App.Flash("Guide: the game won't take an upgrade on " .. s.Tower .. ". Do that one yourself.", T.Warn)
		end
		return 1
	end
	local can, why = AR.UpCheck(e.Obj, e.Name, path)
	if can == false then A.Why = why return 0.5 end   -- the game would refuse it: nothing is sent
	A.Why = "buying one now"
	local id = tostring(e.Hash) .. "/" .. path
	if AR.BuyOne(e, path, "guide") then
		A.Tries[id] = nil
		A.Bought += 1
		A.N += 1
		AR.NoteUpgrade(e.Hash, path)
		if SR.Recording then pcall(SR.OnUpgrade, e.Hash, path, 1) end   -- part of your plan, like the upgrade queue
		local after = AR.FindByHash(e.Hash)
		Con.Log("HASH", string.format("guide step %d: %s #%s path %d -> %s", i, e.Name, tostring(e.Hash), path, after and tostring(after.Level) or "?"))
		if GD.Done(R.G, i, GD.Mine()) then Con.Event("upgraded", "Guide: " .. GD.Describe(s) .. "  ·  bought " .. U.Plural(A.N, "level")) end
		return 0.1
	end
	if not AR.FindByHash(e.Hash) or (can and AR.UpCheck(e.Obj, e.Name, path) == false) then return 0.5 end   -- it died, or the cash went elsewhere
	A.Tries[id] = (A.Tries[id] or 0) + 1
	if can then
		-- the game's own checks passed and it still said no: a few tries, then the next tower
		if A.Tries[id] >= 3 then A.Bad[id] = true return 0.1 end
		A.Why = "the game didn't take it, trying again"
		return 2
	end
	A.Why = "waiting for cash"
	return math.min(2 + A.Tries[id], 8)
end
-- a saved macro as a guide: its towers become the loadout, its steps the lines ("place 2 2-0 farm")
function GD.FromMacro(rec)
	local loadout, seen, list = {}, {}, {}
	local lv = {}   -- [place step] = { p1, p2 }
	local function same(a, b) return (a == nil and b == nil) or (a ~= nil and b ~= nil and a[1] == b[1] and a[2] == b[2]) end
	-- each line keeps the wave it was done on ("W5 place 2 farm"), and lines only join up within a wave
	-- (waves only go up, so one that's higher than a later one was misread: that line gets no wave)
	local real, top = {}, math.huge
	for i = #(rec.Steps or {}), 1, -1 do
		local w = rec.Steps[i].Wave
		if type(w) == "number" and w <= top then real[rec.Steps[i]], top = math.floor(w), w end
	end
	local function wv(x) return real[x] end
	for _, s in ipairs(rec.Steps or {}) do
		local last = list[#list]
		local w = wv(s)
		if s.K == "place" then
			local t = tostring(s.Tower)
			if not seen[GD.Key(t)] and #loadout < 10 then seen[GD.Key(t)] = true table.insert(loadout, t) end
			lv[s.I] = { 0, 0 }
			table.insert(list, { K = "place", Tower = t, Count = 1, Refs = { s.I }, Wave = w })
		elseif s.K == "upgrade" then
			local p = rec.Steps[s.Ref]
			local l = lv[s.Ref]
			if p and l then
				l[s.Path == 2 and 2 or 1] += 1
				local now = { l[1], l[2] }
				if last and last.K == "place" and #last.Refs == 1 and last.Refs[1] == s.Ref and last.Wave == w then last.Lv = now   -- straight after its place: "place 1 2-0 farm"
				elseif last and last.K == "upgrade" and last.Ref == s.Ref and last.Wave == w then last.Lv = now
				else table.insert(list, { K = "upgrade", Tower = tostring(p.Tower), Ref = s.Ref, Count = 1, Lv = now, Wave = w }) end
			end
		elseif s.K == "sell" then
			local p = rec.Steps[s.Ref]
			if p then table.insert(list, { K = "sell", Tower = tostring(p.Tower), Count = 1, Wave = w }) end
		end
	end
	-- the same line again straight after, in the same wave: one line with a bigger number
	local merged = {}
	for _, e in ipairs(list) do
		local m = merged[#merged]
		if m and m.Wave == e.Wave and m.K == e.K and m.Tower == e.Tower and same(m.Lv, e.Lv) and e.K ~= "upgrade" then
			m.Count += e.Count
		elseif m and m.Wave == e.Wave and m.K == "upgrade" and e.K == "upgrade" and m.Tower == e.Tower and same(m.Lv, e.Lv) and m.Ref ~= e.Ref then
			m.Count += 1
			m.Ref = e.Ref
		else
			table.insert(merged, { K = e.K, Tower = e.Tower, Count = e.Count, Lv = e.Lv, Ref = e.Ref, Wave = e.Wave })
		end
	end
	local lines = {}
	for _, e in ipairs(merged) do
		local lvt = e.Lv and (" " .. e.Lv[1] .. "-" .. e.Lv[2]) or ""
		local at = e.Wave and ("W" .. e.Wave .. " ") or ""
		if e.K == "place" then table.insert(lines, at .. "place " .. e.Count .. lvt .. " " .. e.Tower)
		elseif e.K == "upgrade" then table.insert(lines, at .. "upgrade " .. e.Count .. lvt .. " " .. e.Tower)
		else table.insert(lines, at .. "remove " .. e.Count .. " " .. e.Tower) end
	end
	GD.Load()
	local g = { Id = GD.NewId(), Name = string.sub(tostring(rec.Name or "Macro"), 1, 40), Map = (rec.Map and rec.Map ~= SR.UNKNOWN) and rec.Map or "", Mode = "",
		Loadout = loadout, Text = table.concat(lines, "\n"), Created = os.date("%Y-%m-%d %H:%M") }
	g.Updated = g.Created
	GD.Refresh(g)
	table.insert(GD.List, 1, g)
	GD.Write()
	GD.Rev = (GD.Rev or 0) + 1
	-- the recording remembers its guide, so its Guide button opens that one instead of making another
	rec.GuideId = g.Id
	pcall(SR.Write)
	return g
end
-- a recording's guide: the one made from it if it's still there, else a new one
function GD.ForMacro(rec)
	local g = rec.GuideId and GD.Find(rec.GuideId)
	if g then return g, false end
	return GD.FromMacro(rec), true
end
-- share codes, like macros
function GD.Export(g)
	local data = { v = 1, n = g.Name, m = g.Map or "", o = g.Mode or "", l = g.Loadout or {}, t = g.Text or "" }
	return GD.CODE_PREFIX .. SR.B64(S.HttpService:JSONEncode(data))
end
function GD.Import(code)
	code = tostring(code or "")
	local at = string.find(code, GD.CODE_PREFIX, 1, true)
	if not at then return nil, "that isn't an Eleven guide code (they start with " .. GD.CODE_PREFIX .. ")" end
	local raw = SR.UnB64((string.gsub(string.sub(code, at + #GD.CODE_PREFIX), "%s", "")))
	if not raw then return nil, "the code is damaged (was all of it copied?)" end
	local ok, data = pcall(function() return S.HttpService:JSONDecode(raw) end)
	if not ok or type(data) ~= "table" then return nil, "the code is damaged (was all of it copied?)" end
	if data.v ~= 1 then return nil, "this code is from a newer Eleven - update Eleven first" end
	local function text(v, max)
		if type(v) ~= "string" then return "" end
		return string.sub((string.gsub(v, "[%z\1-\9\11-\31]", "")), 1, max)
	end
	local g = { Id = GD.NewId(), Name = text(data.n, 40), Map = text(data.m, 40), Mode = text(data.o, 30), Loadout = {}, Text = text(data.t, GD.MAX_TEXT),
		Created = os.date("%Y-%m-%d %H:%M"), Imported = true }
	if g.Name == "" then g.Name = "Imported guide" end
	if type(data.l) == "table" then
		for _, n in ipairs(data.l) do
			if type(n) == "string" and #g.Loadout < 10 then table.insert(g.Loadout, text(n, 40)) end
		end
	end
	g.Updated = g.Created
	GD.Refresh(g)
	if #g.Steps == 0 then return nil, "the code has no steps" end
	GD.Load()
	table.insert(GD.List, 1, g)
	GD.Write()
	GD.Rev = (GD.Rev or 0) + 1
	return g
end

--// ----------------------------------------------------------
--// AUTO SKIP  (votes to skip waves for you)
--// ----------------------------------------------------------
-- Three ways: every wave, only the waves you list, or every wave except the ones you list. "The wave" is the wave
-- number on your screen when the skip vote comes up. When the game shows a skip button, Eleven votes the moment it
-- appears; with no button found it votes a few seconds into the wave, and twice more 10s apart in case the vote
-- wasn't open yet. The vote itself is learned from your own click on the game's skip button (kept in Eleven.json);
-- until then Eleven tries the game's remote with "skip" in its name.
VS.Votes, VS.Done, VS.YouVoted, VS.Why = 0, {}, {}, "off"
VS.MODES = { "all", "only", "except" }
-- "1-10, 15, 30+" -> { {1,10}, {15,15}, {30,inf} }, plus the bits that weren't understood
function VS.Parse(str)
	local ranges, bad = {}, {}
	local s = string.gsub(tostring(str or ""), "%s*%-%s*", "-")
	for tok in string.gmatch(s, "[^,;%s]+") do
		local a, b = string.match(tok, "^(%d+)%-(%d+)$")
		local one = string.match(tok, "^(%d+)$")
		local up = string.match(tok, "^(%d+)%+$")
		if a then
			a, b = tonumber(a), tonumber(b)
			if a > b then a, b = b, a end
			table.insert(ranges, { a, b })
		elseif one then
			table.insert(ranges, { tonumber(one), tonumber(one) })
		elseif up then
			table.insert(ranges, { tonumber(up), math.huge })
		else
			table.insert(bad, tok)
		end
	end
	table.sort(ranges, function(x, y) return x[1] < y[1] end)
	return ranges, bad
end
function VS.Text(ranges)
	local out = {}
	for _, r in ipairs(ranges) do
		if r[2] == math.huge then table.insert(out, r[1] .. "+")
		elseif r[1] == r[2] then table.insert(out, tostring(r[1]))
		else table.insert(out, r[1] .. "-" .. r[2]) end
	end
	return table.concat(out, ", ")
end
function VS.Listed(w)
	local ranges = VS.Parse(Cfg.SkipWaves)
	for _, r in ipairs(ranges) do if w >= r[1] and w <= r[2] then return true end end
	return false
end
-- should wave w be skipped?
function VS.Wants(w)
	local mode = Cfg.SkipMode
	if mode == "only" then return w ~= nil and VS.Listed(w) end
	if mode == "except" then return w ~= nil and not VS.Listed(w) end
	return true
end
-- the skip buttons / panels on your screen (anything named or labelled "skip" in the game's own GUI)
function VS.Prompts()
	local now = os.clock()
	if VS.PromptList and now - (VS.PromptAt or 0) < (#VS.PromptList > 0 and 15 or 5) then return VS.PromptList end
	VS.PromptAt = now
	local out = {}
	local pg = LP:FindFirstChildOfClass("PlayerGui")
	if pg then
		for _, d in ipairs(pg:GetDescendants()) do
			if d:IsA("GuiObject") then
				local hit = string.find(string.lower(d.Name), "skip", 1, true) ~= nil
				if not hit and (d:IsA("TextLabel") or d:IsA("TextButton")) then
					local ok, t = pcall(function() return d.Text end)
					hit = ok and type(t) == "string" and #t < 40 and string.find(string.lower(t), "skip", 1, true) ~= nil
				end
				if hit then table.insert(out, d) end
			end
		end
	end
	VS.PromptList = out
	return out
end
function VS.Shown(gui)
	if not gui.Parent then return false end
	local o = gui
	while o and not o:IsA("LayerCollector") do
		if o:IsA("GuiObject") and not o.Visible then return false end
		o = o.Parent
	end
	if not o or (o:IsA("ScreenGui") and not o.Enabled) then return false end
	return gui.AbsoluteSize.X > 0 and gui.AbsoluteSize.Y > 0
end
function VS.PromptUp(list)
	for _, g in ipairs(list) do if VS.Shown(g) then return true end end
	return false
end
-- the skip vote call: learned from your click, else a remote with "skip" in its name (no arguments)
function VS.Call()
	local t = VS.Tpl
	if t and t.Remote.Parent then return t, "learned from your click" end
	local fmt = Cfg.SkipFormat
	if type(fmt) == "table" and type(fmt.Remote) == "string" then
		local inst = game
		for part in string.gmatch(fmt.Remote, "[^%.]+") do inst = inst and inst:FindFirstChild(part) end
		if inst and (inst:IsA("RemoteFunction") or inst:IsA("RemoteEvent")) then
			local args = { n = tonumber(fmt.N) or 0 }
			for i = 1, args.n do
				local e = type(fmt.Args) == "table" and (fmt.Args[i] or fmt.Args[tostring(i)])
				if type(e) == "table" then args[i] = AR.Dec(e) end
			end
			VS.Tpl = { Remote = inst, Method = fmt.Method, Args = args }
			return VS.Tpl, "learned from your click"
		end
	end
	local now = os.clock()
	if not VS.GuessAt or now - VS.GuessAt > 30 or (VS.Guess and not VS.Guess.Remote.Parent) then
		VS.GuessAt, VS.Guess = now, nil
		local rem = S.ReplicatedStorage:FindFirstChild("Remotes")
		for _, d in ipairs((rem or S.ReplicatedStorage):GetDescendants()) do
			if (d:IsA("RemoteEvent") or d:IsA("RemoteFunction")) and string.find(string.lower(d.Name), "skip", 1, true) then
				VS.Guess = { Remote = d, Method = d:IsA("RemoteFunction") and "InvokeServer" or "FireServer", Args = { n = 0 } }
				break
			end
		end
	end
	if VS.Guess then return VS.Guess, "guessed: " .. VS.Guess.Remote.Name end
	return nil, "not found"
end
-- from the remote hook: you clicked the game's skip button. Learn the call, and don't vote again this wave
function VS.OnRemote(remote, method, args)
	local hit = string.find(string.lower(remote.Name), "skip", 1, true) ~= nil
	local n = args.n or #args
	if not hit then
		for i = 1, n do
			local v = args[i]
			if type(v) == "string" and string.find(string.lower(v), "skip", 1, true) then hit = true break end
		end
	end
	if not hit then return end
	local copy, enc, saveable = { n = n }, {}, true
	for i = 1, n do
		copy[i] = args[i]
		enc[i] = AR.Enc(args[i])
		if typeof(args[i]) == "Instance" then saveable = false end
	end
	local first = VS.Tpl == nil
	VS.Tpl = { Remote = remote, Method = method, Args = copy }
	local w = tonumber((App.Data or {}).Wave)
	if w then VS.YouVoted[w] = true end
	if first then Con.Log("INFO", "auto skip learned the skip vote from " .. remote.Name) end
	local sig = remote:GetFullName() .. "|" .. method .. "|" .. n
	if saveable and sig ~= VS.Sig then
		VS.Sig = sig
		Cfg.SkipFormat = { Remote = remote:GetFullName(), Method = method, N = n, Args = enc }
		Store.Save()
	end
end
function VS.Send(w)
	local t, from = VS.Call()
	if not t then
		VS.Why = "no skip vote found yet - press the game's skip button once"
		return false
	end
	local args = table.clone(t.Args)
	local fn = t.Method == "InvokeServer" and t.Remote.InvokeServer or t.Remote.FireServer
	VS.Votes += 1
	VS.Last = w
	VS.Why = w and ("voted to skip wave " .. w) or "voted to skip"
	Con.Log("INFO", "auto skip: voted to skip wave " .. tostring(w) .. " (" .. from .. ")")
	task.spawn(function()
		Perf.Sent()
		AR.MarkOwn(t.Remote, args, "skip")
		local ok, err = pcall(fn, t.Remote, table.unpack(args, 1, args.n or 0))
		AR.Own = nil
		if not ok then Con.Log("WARN", "auto skip: " .. tostring(err)) end
	end)
	return true
end
-- called every tick (twice a second)
function VS.Step()
	if not Cfg.AutoSkip then VS.Why = "off" return end
	local w = tonumber((App.Data or {}).Wave)
	if w == nil and Cfg.SkipMode ~= "all" then VS.Why = "can't read the wave number" return end
	local now = os.clock()
	if w ~= VS.Wave then VS.Wave, VS.WaveAt, VS.Tries, VS.PromptWas = w, now, 0, false end
	if w and not VS.Wants(w) then VS.Why = "not skipping wave " .. w return end
	if (w and (VS.Done[w] or VS.YouVoted[w])) then VS.Why = "voted to skip wave " .. w return end
	local prompts = VS.Prompts()
	if #prompts > 0 then
		local up = VS.PromptUp(prompts)
		if up and not VS.PromptWas then
			if VS.Send(w) and w then VS.Done[w] = true end
		elseif not up then
			VS.Why = "waiting for the skip vote" .. (w and (" (wave " .. w .. ")") or "")
		end
		VS.PromptWas = up
		return
	end
	-- no skip button on screen to go by: a few seconds into the wave, then twice more
	if VS.Tries < 3 and now - VS.WaveAt >= 3 + VS.Tries * 10 then
		VS.Tries += 1
		VS.Send(w)
		if VS.Tries >= 3 and w then VS.Done[w] = true end
	elseif VS.Tries == 0 then
		VS.Why = "voting in a moment" .. (w and (" (wave " .. w .. ")") or "")
	end
end

--// ----------------------------------------------------------
--// REMOTE CALLS AS JSON  (aimed abilities keep the call the game sent this way)
--// ----------------------------------------------------------
-- any value a remote call can carry, as JSON (tables nested up to 4 deep, instances by path). You (your player,
-- name and UserId) are saved as "you", and a value an earlier call handed back (refs) as "what call N returned".
function RC.Enc(v, depth, refs)
	depth = depth or 0
	local t = typeof(v)
	if t == "Instance" and v == LP then return { t = "me" } end
	if t == "number" and v == LP.UserId and v >= 1000 then return { t = "myid" } end
	if t == "string" and v == LP.Name then return { t = "myname" } end
	if refs and (t == "string" or t == "number") and refs[v] then return refs[v] end
	if t == "table" then
		if depth >= 4 then return nil end
		local out = {}
		for k, x in pairs(v) do
			local ek, ex = RC.Enc(k, depth + 1), RC.Enc(x, depth + 1, refs)
			if not (ek and ex) then return nil end
			table.insert(out, { ek, ex })
		end
		return { t = "tbl", k = out }
	end
	if t == "Instance" then return { t = "inst", p = v:GetFullName() } end
	if t == "EnumItem" then return { t = "enum", e = tostring(v) } end
	return AR.Enc(v)
end
-- ctx: what each earlier call of this run returned (for refs)
function RC.Dec(e, ctx)
	if type(e) ~= "table" then return nil end
	if e.t == "nil" then return nil end
	if e.t == "me" then return LP end
	if e.t == "myid" then return LP.UserId end
	if e.t == "myname" then return LP.Name end
	if e.t == "ref" then
		local r = ctx and ctx[tonumber(e.s) or 0]
		if e.k ~= nil then r = type(r) == "table" and r[RC.Dec(e.k)] or nil end
		return r
	end
	if e.t == "tbl" then
		local out = {}
		for _, kv in ipairs(e.k or {}) do
			local k = RC.Dec(kv[1], ctx)
			if k ~= nil then out[k] = RC.Dec(kv[2], ctx) end
		end
		return out
	end
	if e.t == "inst" then
		local inst = game
		for part in string.gmatch(tostring(e.p), "[^%.]+") do inst = inst and inst:FindFirstChild(part) end
		return inst
	end
	if e.t == "enum" then
		local ok, v = pcall(function()
			local _, kind, item = string.match(e.e, "^(Enum)%.([%w_]+)%.([%w_]+)$")
			return Enum[kind][item]
		end)
		return ok and v or nil
	end
	return AR.Dec(e)
end
function RC.EncArgs(args, refs)
	local enc = {}
	for i = 1, args.n or #args do
		local e = RC.Enc(args[i], 0, refs)
		if e == nil and args[i] ~= nil then return nil end
		enc[i] = e or { t = "nil" }
	end
	return enc
end
function RC.ArgsOf(s, ctx)
	local args = { n = tonumber(s.N) or 0 }
	for i = 1, args.n do
		local e = type(s.Args) == "table" and (s.Args[i] or s.Args[tostring(i)])
		args[i] = RC.Dec(e, ctx)
	end
	return args
end

function RC.FindRemote(path)
	local inst = game
	for part in string.gmatch(tostring(path), "[^%.]+") do inst = inst and inst:FindFirstChild(part) end
	if inst and (inst:IsA("RemoteFunction") or inst:IsA("RemoteEvent")) then return inst end
	return nil
end

function AR.Flat(a, b) return Vector2.new(a.X - b.X, a.Z - b.Z).Magnitude end
function AR.Hooked() return Hash.Stats.Spy == "armed" end
-- the ground under a tower, as the game measures it (PlacementHandler.GetGroundHeight); the bottom of
-- the model is only a fallback - it can sit a little under the ground, and the game refuses those spots
function AR.Ground(m)
	local p = D.Pivot(m)
	local g = AR.Game()
	if p and g and g.PH and type(g.PH.GetGroundHeight) == "function" then
		local okG, v = pcall(g.PH.GetGroundHeight, p)
		if okG and typeof(v) == "Vector3" then return v end
	end
	local ok, cf, size = pcall(function()
		if m:IsA("Model") then return m:GetBoundingBox() end
		return m.CFrame, m.Size
	end)
	if ok and cf and size then return Vector3.new(cf.Position.X, cf.Position.Y - size.Y / 2, cf.Position.Z) end
	return D.Pivot(m)
end
function Hash.Health(obj, m)
	if obj then
		for _, k in ipairs({ "Health", "HP", "CurrentHealth" }) do
			local v = rawget(obj, k)
			if type(v) == "number" then return v, rawget(obj, "MaxHealth") end
		end
		for k, v in next, obj do
			if type(k) == "string" and type(v) == "table" and string.find(string.lower(k), "health", 1, true) then
				local okf, f = pcall(function() return v.GetHealth end)
				if okf and type(f) == "function" then
					local ok, hp = pcall(f, v)
					if ok and type(hp) == "number" then
						local max
						local okm, mf = pcall(function() return v.GetMaxHealth end)
						if okm and type(mf) == "function" then
							local ok2, mx = pcall(mf, v)
							if ok2 and type(mx) == "number" then max = mx end
						end
						return hp, max
					end
				end
				local hv = rawget(v, "Health") or rawget(v, "CurrentHealth")
				if type(hv) == "number" then return hv, rawget(v, "MaxHealth") end
			end
		end
	end
	if m then
		local a = m:GetAttribute("Health") or m:GetAttribute("HP")
		if type(a) == "number" then return a, m:GetAttribute("MaxHealth") end
		local hum = m:FindFirstChildOfClass("Humanoid")
		if hum then return hum.Health, hum.MaxHealth end
	end
	return nil
end

-- called from the remote hook (cheap; only sell + place calls matter here)
function AR.OnRemote(remote, method, args)
	if AR.IsOwn(remote, args) then return end
	local l = string.lower(remote.Name)
	local now = os.clock()
	if string.find(l, "upgrade", 1, true) then
		local hIdx, pIdx
		local n = args.n or #args
		for i = 1, n do
			if not hIdx and Hash.Looks(args[i]) then
				hIdx = i
			elseif hIdx and not pIdx and type(args[i]) == "number" and args[i] >= 1 and args[i] <= 3 then
				pIdx = i
			end
		end
		if hIdx and pIdx then
			local copy = { n = n }
			for i = 1, n do copy[i] = args[i] end
			if not AR.UpTpl then Con.Log("INFO", "auto-replace learned the upgrade format from " .. remote.Name) end
			AR.UpTpl = { Remote = remote, Method = method, Args = copy, Hash = hIdx, Path = pIdx }
			local key = tostring(args[hIdx])
			AR.Hist[key] = AR.Hist[key] or {}
			-- a max-upgrade buys several levels in one call (the number after the path): count each one
			local levels = tonumber(args[pIdx + 1])
			levels = levels and math.clamp(math.floor(levels), 1, 10) or 1
			for _ = 1, levels do table.insert(AR.Hist[key], args[pIdx]) end
			if SR.Recording then pcall(SR.OnUpgrade, args[hIdx], args[pIdx], levels) end
		end
		return
	end
	if string.find(l, "sell", 1, true) then
		if Hash.Looks(args[1]) then
			if SR.Recording then pcall(SR.OnSell, args[1]) end
			pcall(AR.LearnSell, remote, method, args)
			AR.Sold[tostring(args[1])] = now
		else
			AR.LastSell = now   -- sell call without a recognisable hash: fall back to timing
		end
	elseif string.find(l, "place", 1, true) then
		local n = args.n or #args
		local nameIdx, posIdx, timeIdx, rotIdx
		for i = 1, n do
			local v = args[i]
			if not nameIdx and type(v) == "string" then
				nameIdx = i
			elseif not posIdx and (typeof(v) == "Vector3" or typeof(v) == "CFrame") then
				posIdx = i
			elseif type(v) == "number" then
				if not posIdx and not timeIdx then timeIdx = i elseif posIdx and not rotIdx then rotIdx = i end
			end
		end
		if not (nameIdx and posIdx) then return end
		local copy = { n = n }
		for i = 1, n do copy[i] = args[i] end
		local first = AR.Tpl == nil
		AR.Tpl = { Args = copy, Name = nameIdx, Pos = posIdx, Time = timeIdx, Rot = rotIdx, Remote = remote, Method = method }
		if timeIdx then AR.TimeOffset = copy[timeIdx] - os.clock() end
		AR.TplSaved = false
		if first then
			Con.Log("INFO", "auto-replace learned the placement format from " .. remote.Name)
			Con.Event("info", "Auto-replace learned how to place towers")
		end
		pcall(AR.SaveTpl)
		local raw = copy[posIdx]
		if SR.Recording then pcall(SR.OnPlace, copy[nameIdx], raw, rotIdx and copy[rotIdx] or nil) end
		table.insert(AR.Pending, {
			Name = copy[nameIdx], Raw = raw, Pos = typeof(raw) == "CFrame" and raw.Position or raw,
			Rot = rotIdx and copy[rotIdx] or nil, T = now,
		})
	end
end

-- remember the placement format between loads (saved in Eleven.json).
-- TDX sends PlaceTower:InvokeServer(os.clock(), towerName, position, rotation): the first
-- argument is just the client clock, so a saved format stays valid in later sessions.
function AR.Enc(v)
	local t = typeof(v)
	if v == nil then return { t = "nil" } end
	if t == "number" or t == "string" or t == "boolean" then return { t = "v", v = v } end
	if t == "Vector3" then return { t = "v3", x = v.X, y = v.Y, z = v.Z } end
	if t == "CFrame" then return { t = "cf", c = { v:GetComponents() } } end
	return nil
end
function AR.Dec(e)
	if e.t == "v" then return e.v end
	if e.t == "v3" then return Vector3.new(e.x, e.y, e.z) end
	if e.t == "cf" then return CFrame.new(table.unpack(e.c)) end
	return nil
end
function AR.SaveTpl()
	local tpl = AR.Tpl
	if not tpl or not tpl.Remote then return end
	-- only a clock-based time argument can be reused later (offset ~0 means it is os.clock())
	if tpl.Time and math.abs(AR.TimeOffset or 0) > 1 then return end
	local args = {}
	for i = 1, tpl.Args.n do
		local e = AR.Enc(tpl.Args[i])
		if not e then return end
		args[i] = e
	end
	local fmt = {
		Remote = tpl.Remote:GetFullName(), Method = tpl.Method, N = tpl.Args.n,
		Name = tpl.Name, Pos = tpl.Pos, Time = tpl.Time or 0, Rot = tpl.Rot or 0, Args = args,
	}
	local sig = table.concat({ fmt.Remote, fmt.Method, fmt.N, fmt.Name, fmt.Pos, fmt.Time, fmt.Rot }, "|")
	if sig == AR.TplSig then return end
	AR.TplSig = sig
	Cfg.PlaceFormat = fmt
	Store.Save()
end
function AR.LoadTpl()
	local fmt = Cfg.PlaceFormat
	if type(fmt) ~= "table" or type(fmt.Remote) ~= "string" or type(fmt.Args) ~= "table" then return false end
	local inst = game
	for part in string.gmatch(fmt.Remote, "[^%.]+") do
		inst = inst and inst:FindFirstChild(part)
	end
	if not (inst and (inst:IsA("RemoteFunction") or inst:IsA("RemoteEvent"))) then return false end
	local args = { n = fmt.N }
	for i = 1, fmt.N do
		local e = fmt.Args[i] or fmt.Args[tostring(i)]
		if type(e) ~= "table" then return false end
		args[i] = AR.Dec(e)
	end
	AR.Tpl = {
		Args = args, Name = fmt.Name, Pos = fmt.Pos, Time = (fmt.Time or 0) > 0 and fmt.Time or nil,
		Rot = (fmt.Rot or 0) > 0 and fmt.Rot or nil, Remote = inst, Method = fmt.Method,
	}
	AR.TimeOffset = 0
	AR.TplSaved = true
	AR.TplSig = table.concat({ fmt.Remote, fmt.Method, fmt.N, fmt.Name, fmt.Pos, fmt.Time or 0, fmt.Rot or 0 }, "|")
	return true
end

-- runs after every list rebuild
function AR.Track()
	local now = os.clock()
	local current = {}
	for i = #AR.Pending, 1, -1 do if now - AR.Pending[i].T > 8 then table.remove(AR.Pending, i) end end
	local listOk = Hash.Stats.Live > 0
	-- (current also has every hash, as "#123": an upgrade swaps a tower's model, and the new one isn't a new tower)
	for _, e in ipairs(Reg.List) do
		-- a model written off as gone that the game lists alive again (it rebuilt): track it again
		if AR.Gone[e.M] and type(e.Obj) == "table" then
			local okA, alive = pcall(rawget, e.Obj, "IsAlive")
			local okD, dead = pcall(rawget, e.Obj, "Destroyed")
			if okA and alive == true and not (okD and dead == true) then AR.Gone[e.M] = nil end
		end
		-- a model the game's tower list no longer points at (an old upgrade model or a dying tower fading out
		-- in the folder) is not a live tower, even though it still stands there
		local stale = listOk and e.Obj == nil and (AR.Known[e.M] ~= nil and AR.Known[e.M].Obj ~= nil or AR.Limbo[e.M] ~= nil)
		if e.Mine and not AR.Gone[e.M] and not stale then
			current[e.M] = true
			local pos = D.Pivot(e.M)
			local k = AR.Known[e.M]
			if not k and AR.Limbo[e.M] then
				-- it dropped out of the list for a moment but it's back: not dead
				k = AR.Limbo[e.M]
				AR.Limbo[e.M] = nil
				k.Left, k.Before = nil, nil
				AR.Known[e.M] = k
			end
			if not k then
				k = {}
				AR.Known[e.M] = k
				-- the model an upgrade swapped in: the tower was placed where its old model was
				local spot = e.Hash ~= nil and AR.Spots[tostring(e.Hash)]
				if spot then k.PlaceName, k.Raw, k.PlacePos, k.Rot = spot.PlaceName, spot.Raw, spot.PlacePos, spot.Rot end
				-- adopt the exact placement (name / spot / rotation) of your recent PlaceTower call for this
				-- tower: the nearest one of the same type (a call for a neighbouring tower never counts)
				local bi, bd
				if pos and not spot then
					for i, p in ipairs(AR.Pending) do
						local d = AR.Flat(p.Pos, pos)
						if d < 4 and (AR.Key(p.Name) == AR.Key(e.Name) or d < 1.5) and (not bd or d < bd) then bi, bd = i, d end
					end
				end
				if bi then
					local p = table.remove(AR.Pending, bi)
					k.PlaceName, k.Raw, k.PlacePos, k.Rot = p.Name, p.Raw, p.Pos, p.Rot
				end
			end
			k.M = e.M
			-- never lose what the game told us: a folder-only read has no hash and a rougher name
			if e.Obj ~= nil or not k.Name then k.Name = e.Name end
			if e.Hash ~= nil then k.Hash = e.Hash end
			local okA, alive = pcall(rawget, e.Obj, "IsAlive")
			if not okA then alive = nil end
			if k.Hash ~= nil then
				current["#" .. tostring(k.Hash)] = true
				if e.Obj ~= nil and alive ~= false then AR.Dead[tostring(k.Hash)] = nil end   -- back in the game's list: it can die again
			end
			-- a replacement keeps the old tower's target and stays claimed even after an upgrade swapped its model
			local tg = k.Hash ~= nil and AR.Targets[tostring(k.Hash)]
			if tg then
				k.Target, k.THist = k.Target or tg.Target, k.THist or tg.THist
				AR.Ours[e.M] = true
			end
			k.Pos = pos or k.Pos
			k.PlacePos = k.PlacePos or AR.Ground(e.M)
			k.PlaceName = k.PlaceName or e.Name
			if k.Hash ~= nil and not AR.Spots[tostring(k.Hash)] then
				AR.Spots[tostring(k.Hash)] = { PlaceName = k.PlaceName, Raw = k.Raw, PlacePos = k.PlacePos, Rot = k.Rot, At = now }
			end
			if e.Level then
				k.Level = e.Level
				if k.Hash ~= nil then AR.SeeLevel(k.Hash, e.Level, e.Obj ~= nil and alive ~= false) end
			end
			local okH, hp, max = pcall(Hash.Health, e.Obj, e.M)
			if okH and hp then k.Hp, k.Max = hp, max end
			if type(e.Obj) == "table" then
				k.Obj = e.Obj
				-- TDX keeps a dead tower around (IsAlive = false) while it plays its death, or while it waits to rebuild
				if alive == false then
					k.DeadAt = k.DeadAt or now
					local okR, rb = pcall(rawget, e.Obj, "CanRebuild")
					k.Rebuilds = okR and rb == true
				elseif alive == true then
					k.DeadAt, k.Rebuilds = nil, nil
				end
			end
		end
	end
	local gone = {}
	for m, k in pairs(AR.Known) do
		if not current[m] then
			AR.Known[m] = nil
			k.Left = now
			k.Before = current   -- your towers that already existed when this one left
			-- TDX takes a tower off its list first and lets the model play its death / fade out for a while,
			-- so a model that's still there doesn't mean the tower is alive: wait for it in limbo
			if AR.IsGone(m, k) then table.insert(gone, k) else AR.Limbo[m] = k end
		end
	end
	for m, k in pairs(AR.Limbo) do
		if AR.IsGone(m, k) then
			AR.Limbo[m] = nil
			table.insert(gone, k)
		elseif now - (k.Left or now) > 30 then
			-- still standing 30s after leaving the list and the game never said it died: not a death.
			-- If the game's list still doesn't have it, it's a leftover model: stop tracking it (it comes back if listed)
			AR.Limbo[m] = nil
			if listOk then AR.Gone[m] = true end
		end
	end
	for _, k in ipairs(gone) do if k.M then AR.Gone[k.M] = true end end
	-- (none of them really gone yet: the game's list just couldn't be read for a moment)
	if next(current) == nil and #gone > 0 and #gone + AR.Count(AR.Limbo) >= 3 then
		-- every tower you have vanished at once. Ones the game showed dying are still replaced;
		-- if none of them died, the match ended (or you left) and nothing is replaced
		local died = {}
		for _, k in ipairs(gone) do if k.DeadAt then table.insert(died, k) end end
		if #died == 0 then
			table.clear(AR.Limbo)
			AR.Queue = {}
			-- another round can use the same hashes again
			for k in pairs(AR.Judging) do k.Pos = nil end   -- old models still waiting to be judged: not deaths either
			for _, t in ipairs({ AR.Targets, AR.LastLv, AR.Hist, AR.Dead, AR.Spots }) do table.clear(t) end
			Con.Log("INFO", "all " .. #gone .. " of your towers vanished at once without dying (match end?) - not replacing")
			return
		end
		gone = died
	end
	for _, k in ipairs(gone) do
		k.Gone = k.Left or now   -- when it left the list, so a sell just before still matches
		k.Before = k.Before or current
		AR.Judging[k] = true
		task.delay(2.5, AR.Judge, k)
	end
end
function AR.Count(t)
	local n = 0
	for _ in pairs(t) do n += 1 end
	return n
end
-- a tower that left the game's list is really gone once its model is destroyed, or once TDX
-- has destroyed the tower itself (Destroyed = true), or it was last seen dead with no rebuild coming
function AR.IsGone(m, k)
	if not (m.Parent and m:IsDescendantOf(workspace)) then return true end
	local obj = k.Obj
	if type(obj) == "table" then
		local okA, alive = pcall(rawget, obj, "IsAlive")
		if okA and alive == false then
			k.DeadAt = k.DeadAt or os.clock()
			local okR, rb = pcall(rawget, obj, "CanRebuild")
			k.Rebuilds = okR and rb == true
		end
		local ok, d = pcall(rawget, obj, "Destroyed")
		if ok and d == true then return true end
	end
	return k.DeadAt ~= nil and not k.Rebuilds
end
function AR.Judge(k)
	AR.Judging[k] = nil
	if not Live.Alive or not k.Pos then return end
	local key = k.Hash ~= nil and tostring(k.Hash) or nil
	if key and AR.Dead[key] then return end   -- an older model of a tower that was judged already: it died once, not twice
	-- 1) sold by you? (replaced anyway only when "Replace towers I sell" is on)
	local sold = k.Hash ~= nil and AR.Sold[tostring(k.Hash)]
	-- a tower the game showed as dead wasn't sold, even if you sold something else around then
	local wasSold = (sold and math.abs(sold - k.Gone) < 5) or (k.DeadAt == nil and math.abs(AR.LastSell - k.Gone) < 3)
	if wasSold then
		AR.Stats.Sold += 1
		if key then AR.Dead[key] = os.clock() end
		if not (Cfg.AutoReplace and Cfg.ReplaceSold) then
			if k.Hash ~= nil then AR.Hist[tostring(k.Hash)] = nil end
			Con.Log("INFO", k.Name .. " was sold - not replacing")
			Con.Event("sold", k.Name .. " was sold")
			return
		end
	end
	-- 2) upgraded / swapped model? TDX gives every tower a hash and keeps it through upgrades, so with a hash only the hash counts:
	-- a tower placed next to it (say, another dead tower's replacement) is never mistaken for it
	local swapped
	if k.Hash ~= nil then
		for _, e in ipairs(Reg.List) do
			if e.Mine and e.M ~= k.M and not AR.Gone[e.M] and Hash.Same(e.Hash, k.Hash) then swapped = e break end
		end
	else
		swapped = AR.NewNear(k.Pos, k.Before, 2, k.Name)
	end
	-- towers can't overlap, so a live tower of yours standing right on that spot means nothing is missing
	-- (an upgrade that swapped the model in the same moment, or a hash Eleven couldn't read)
	swapped = swapped or AR.Occupant(k.Pos, 1.5, k.M)
	if swapped then
		local nk = AR.Known[swapped.M]
		if nk then
			nk.PlaceName, nk.Raw, nk.PlacePos, nk.Rot = k.PlaceName, k.Raw, k.PlacePos, k.Rot
			nk.Target, nk.THist = nk.Target or k.Target, nk.THist or k.THist
		end
		if AR.Ours[k.M] then AR.Ours[swapped.M] = true end
		return
	end
	-- the game never said it died: it may be between two models. Look twice more before it counts as dead
	if not wasSold and k.DeadAt == nil and (k.Looks or 0) < 2 then
		k.Looks = (k.Looks or 0) + 1
		AR.Judging[k] = true
		task.delay(0.5, AR.Judge, k)
		return
	end
	if key then AR.Dead[key] = os.clock() end
	-- 3) died. Without the hook we can't see sells, so require evidence of death (low health)
	if not Cfg.AutoReplace then
		if k.DeadAt then Con.Event("died", k.Name .. " died") end
		return
	end
	local lowHp = k.DeadAt ~= nil or (k.Hp ~= nil and k.Max ~= nil and k.Max > 0 and k.Hp <= k.Max * 0.05)
	if not wasSold and not AR.Hooked() and not lowHp and not Cfg.ReplaceSold then
		Con.Log("WARN", k.Name .. " disappeared, but this executor can't show sells - not replacing to be safe")
		return
	end
	local how = wasSold and "was sold" or "died"
	if not wasSold then AR.Stats.Died += 1 end
	if not AR.Allowed(k.PlaceName) or not AR.Allowed(k.Name) then
		Con.Log("INFO", k.Name .. " " .. how .. " - turned off in your loadout list, not replacing")
		return
	end
	if not AR.Tpl then
		Con.Log("WARN", k.Name .. " " .. how .. " - place one tower by hand so auto-replace can learn the placement format")
		Con.Event("warn", k.Name .. " " .. how .. "  ·  place one tower by hand so auto-replace learns how")
		App.Flash(k.Name .. " " .. how .. ". Place one tower by hand once so auto-replace can learn how.", T.Yellow)
		return
	end
	local spot = k.PlacePos or k.Pos
	for _, q in ipairs(AR.Queue) do
		if AR.Key(q.Name) == AR.Key(k.Name) and AR.Flat(q.Pos, spot) < 1 then return end   -- already waiting
	end
	-- an upgrade from its last moments may not have been noted yet: ask the tower itself once more
	local okL, last = pcall(Hash.ObjLevel, k.Obj)
	if key and okL and last then AR.SeeLevel(k.Hash, last, false) end
	-- a replacement that dies again keeps the old tower's full target, not the level it had climbed back to
	local levels = AR.MaxLevels(AR.MaxLevels(AR.ParseLevel(key and AR.LastLv[key] or nil), AR.ParseLevel(k.Level)), k.Target)
	local hist = key and AR.Hist[key] or nil
	if k.THist and #k.THist > #(hist or {}) then hist = k.THist end
	table.insert(AR.Queue, {
		Name = k.Name, PlaceName = k.PlaceName, Pos = spot, Raw = k.Raw, Rot = k.Rot,
		Since = os.clock(), Next = 0, Tries = 0, Before = k.Before or AR.Snapshot(), Old = k.M, OldHash = k.Hash,
		Levels = levels, Hist = hist and table.clone(hist) or nil,
	})
	Con.Log("PLACE", string.format("%s #%s %s at %s - queued for replacement", k.Name, tostring(k.Hash), how, levels and table.concat(levels, " | ") or "an unknown level"))
	Con.Event(wasSold and "sold" or "died", k.Name .. " " .. how .. "  ·  replacing it")
	App.Flash(k.Name .. " " .. how .. " - replacing it", T.Yellow)
end
function AR.NewNear(pos, before, radius, name)
	local best, bd
	for _, e in ipairs(Reg.List) do
		local tag = e.Hash ~= nil and tostring(e.Hash)
		-- a hash that was there before, or that belongs to another replacement: an old tower with a new model
		local old = before and (before[e.M] or (tag and before["#" .. tag])) or (tag and AR.Targets[tag] ~= nil)
		if e.Mine and not old and not AR.Ours[e.M] and not AR.Gone[e.M]
			and (name == nil or AR.Key(e.Name) == AR.Key(name)) then
			local p = D.Pivot(e.M)
			local d = p and AR.Flat(p, pos)
			if d and d < radius and (not bd or d < bd) then best, bd = e, d end
		end
	end
	return best
end
-- the tower a queue entry produced: a new tower of yours of the same type, nearest to the spot
function AR.FindPlaced(q, before, radius)
	return AR.NewNear(q.Pos, before, radius, q.Name) or (AR.Key(q.PlaceName) ~= AR.Key(q.Name) and AR.NewNear(q.Pos, before, radius, q.PlaceName)) or nil
end
-- a queue entry got its tower: claim it, hand it this spot's placement info and the old target, re-upgrade
function AR.Adopt(q, e, how)
	local idx = table.find(AR.Queue, q)
	if idx then table.remove(AR.Queue, idx) end
	AR.Ours[e.M] = true
	local k = AR.Known[e.M]
	if not k then
		k = { M = e.M }
		AR.Known[e.M] = k
	end
	k.PlaceName, k.Raw, k.PlacePos, k.Rot = q.PlaceName, q.Raw, q.Pos, q.Rot
	local was = q.OldHash ~= nil and AR.Spots[tostring(q.OldHash)]
	local claim = { Name = q.Name, Old = q.OldHash, Spot = { PlaceName = q.PlaceName, Raw = q.Raw, PlacePos = q.Pos, Rot = q.Rot, At = was and was.At } }
	-- an entry you cleared from the waiting list while it was being placed keeps its tower, without spending more
	if not q.Cancelled then claim.Target, claim.THist = q.Levels, q.Hist end
	k.Target, k.THist = claim.Target, claim.THist
	if e.Hash ~= nil then AR.Claim(e.Hash, claim) end
	AR.Stats.Replaced += 1
	Con.Log("HASH", string.format("replaced %s #%s with #%s%s", q.Name, tostring(q.OldHash), tostring(e.Hash), how and (" (" .. how .. ")") or ""))
	Con.Event("replaced", "Replaced " .. q.Name)
	App.Flash("Replaced " .. q.Name, T.Green)
	if not q.Cancelled then AR.Reupgrade(e, claim) end
end
-- a live tower of yours on this spot (not a model fading out, not one written off as gone)
function AR.Occupant(pos, radius, skip)
	if not pos then return nil end
	local listOk = Hash.Stats.Live > 0
	local best, bd
	for _, e in ipairs(Reg.List) do
		if e.Mine and e.M ~= skip and not AR.Gone[e.M] and not AR.Limbo[e.M] and (e.Obj ~= nil or not listOk) then
			local p = D.Pivot(e.M)
			local d = p and AR.Flat(p, pos)
			if d and d < radius and (not bd or d < bd) then best, bd = e, d end
		end
	end
	return best
end
function AR.Snapshot()
	local set = {}
	for _, e in ipairs(Reg.List) do
		if e.Mine then
			set[e.M] = true
			if e.Hash ~= nil then set["#" .. tostring(e.Hash)] = true end
		end
	end
	return set
end
function AR.Occupied(pos)
	for _, e in ipairs(Reg.List) do
		local p = D.Pivot(e.M)
		if p and AR.Flat(p, pos) < 2.5 then return e end
	end
	return nil
end
-- where to place: the exact spot you clicked when Eleven saw it, else the game's own ground height there
function AR.Spot(q)
	if typeof(q.Raw) == "Vector3" then return q.Raw end
	if typeof(q.Raw) == "CFrame" then return q.Raw.Position end
	local g = AR.Game()
	if g and g.PH and type(g.PH.GetGroundHeight) == "function" then
		local ok, v = pcall(g.PH.GetGroundHeight, q.Pos)
		if ok and typeof(v) == "Vector3" then return v end
	end
	return q.Pos
end
-- the game's own placement check (PlacementHandler.Check, the one the server runs): true / false, nil if it can't be asked
function AR.SpotOk(q, pos)
	local g = AR.Game()
	if not (g and g.PH and g.RM and type(g.PH.Check) == "function") then return nil end
	local ok, res = pcall(function() return g.PH.Check(pos, g.RM.GetTowerConfig(q.PlaceName)) end)
	if ok then return res == true end
	return nil
end
-- TDX's own placement call, PlaceTower:InvokeServer(os.clock(), towerName, position, rotation). Nothing places
-- with it now (auto-replace waits to learn the real one from you); the report still says whether it exists
function AR.DefaultTpl()
	local rem = S.ReplicatedStorage:FindFirstChild("Remotes")
	local r = rem and rem:FindFirstChild("PlaceTower")
	if not (r and (r:IsA("RemoteFunction") or r:IsA("RemoteEvent"))) then return nil end
	return { Remote = r, Method = r:IsA("RemoteFunction") and "InvokeServer" or "FireServer", Args = { n = 4, 0, "", Vector3.zero, 0 }, Time = 1, Name = 2, Pos = 3, Rot = 4 }
end
-- the sell call: learned from your own sells (and kept in Eleven.json), else the game's remote with "sell" in its name
function AR.SellCall()
	local t = AR.SellTpl
	if t and t.Remote.Parent then return t end
	local fmt = Cfg.SellFormat
	if type(fmt) == "table" and type(fmt.Remote) == "string" then
		local inst = game
		for part in string.gmatch(fmt.Remote, "[^%.]+") do inst = inst and inst:FindFirstChild(part) end
		if inst and (inst:IsA("RemoteFunction") or inst:IsA("RemoteEvent")) then
			local args = { n = tonumber(fmt.N) or 1 }
			for i = 1, args.n do
				local e = type(fmt.Args) == "table" and (fmt.Args[i] or fmt.Args[tostring(i)])
				if type(e) == "table" then args[i] = AR.Dec(e) end
			end
			AR.SellTpl = { Remote = inst, Method = fmt.Method, Args = args, Hash = tonumber(fmt.Hash) or 1 }
			return AR.SellTpl
		end
	end
	local rem = S.ReplicatedStorage:FindFirstChild("Remotes")
	local r = rem and rem:FindFirstChild("SellTower")
	if not r then
		for _, d in ipairs((rem or S.ReplicatedStorage):GetDescendants()) do
			if (d:IsA("RemoteEvent") or d:IsA("RemoteFunction")) and string.find(string.lower(d.Name), "sell", 1, true) then r = d break end
		end
	end
	if not r then return nil end
	return { Remote = r, Method = r:IsA("RemoteFunction") and "InvokeServer" or "FireServer", Args = { n = 1 }, Hash = 1 }
end
function AR.LearnSell(remote, method, args)
	local n = args.n or #args
	local copy, enc = { n = n }, {}
	for i = 1, n do
		copy[i] = args[i]
		enc[i] = AR.Enc(args[i])
	end
	AR.SellTpl = { Remote = remote, Method = method, Args = copy, Hash = 1 }
	local sig = remote:GetFullName() .. "|" .. method .. "|" .. n
	if sig ~= AR.SellSig then
		AR.SellSig = sig
		Cfg.SellFormat = { Remote = remote:GetFullName(), Method = method, N = n, Hash = 1, Args = enc }
		Store.Save()
	end
end
-- sell one of your towers (auto-replace is told first, so it never puts a sold tower back)
function AR.Sell(h, who)
	local t = AR.SellCall()
	if not t then return false, "sell remote not found" end
	local args = table.clone(t.Args)
	args[t.Hash] = h
	if (args.n or 0) < t.Hash then args.n = t.Hash end
	AR.Sold[tostring(h)] = os.clock()
	local fn = t.Method == "InvokeServer" and t.Remote.InvokeServer or t.Remote.FireServer
	Perf.Sent()
	AR.MarkOwn(t.Remote, args, who)
	local res = table.pack(pcall(fn, t.Remote, table.unpack(args, 1, args.n)))
	AR.Own = nil
	return table.unpack(res, 1, res.n)
end
function AR.Place(q)
	local tpl = AR.Tpl
	local r = tpl and tpl.Remote
	if not r or not r.Parent then return false, "placement remote missing" end
	local args = table.clone(tpl.Args)
	args[tpl.Name] = q.PlaceName
	local spot = AR.Spot(q)
	if typeof(tpl.Args[tpl.Pos]) == "CFrame" then
		args[tpl.Pos] = (typeof(q.Raw) == "CFrame" and q.Raw) or CFrame.new(spot)
	else
		args[tpl.Pos] = spot
	end
	if tpl.Time then args[tpl.Time] = os.clock() + (AR.TimeOffset or 0) end
	if tpl.Rot and q.Rot ~= nil then args[tpl.Rot] = q.Rot end
	local fn = tpl.Method == "InvokeServer" and r.InvokeServer or r.FireServer
	Perf.Sent()
	AR.MarkOwn(r, args, q.For or "replace")
	local res = table.pack(pcall(fn, r, table.unpack(args, 1, args.n)))
	AR.Own = nil
	return table.unpack(res, 1, res.n)
end
-- runs once a second. Replacements go one at a time, oldest first, so two placements can never
-- be mixed up, and each one waits for the game's own checks (cash, tower limits) before it is sent.
-- Nothing is ever dropped for taking too long: an entry only leaves the queue when its tower is back,
-- when you put a different tower on that spot, when you switch it off, or when auto-replace is turned off.
function AR.Step()
	if not Cfg.AutoReplace then
		if #AR.Queue > 0 then AR.Queue = {} end
		return
	end
	AR.CatchUp()
	-- while a placement is in flight its new tower isn't claimed yet: don't let another entry take it
	if AR.Placing then return end
	for i = #AR.Queue, 1, -1 do
		local q = AR.Queue[i]
		do
			if not AR.Allowed(q.PlaceName) or not AR.Allowed(q.Name) then
				table.remove(AR.Queue, i)
				Con.Log("INFO", "dropped " .. q.Name .. " from the replace queue (turned off in your loadout list)")
			else
				-- the same tower is back on its spot (a slow answer from an earlier try, or you placed it): done
				local back = AR.FindPlaced(q, q.Before, 2.5)
				if back then
					AR.Adopt(q, back, "it showed up")
				else
					-- something of yours already stands on the spot (the tower never really died, or you put
					-- another one there): nothing to place
					local other = AR.Occupant(q.Pos, 1.5)
					if other then
						table.remove(AR.Queue, i)
						Con.Log("INFO", other.Name .. " is standing where " .. q.Name .. " was - not replacing it")
					end
				end
			end
		end
	end
	local now = os.clock()
	for _, q in ipairs(AR.Queue) do
		if now >= q.Next then
			-- the dead tower's model still stands there playing its death (the game won't let anything be
			-- placed on it): wait until it's gone, up to 10s
			local old = q.Old
			if old and old.Parent and old:IsDescendantOf(workspace) and now - q.Since < 10 then
				q.Why = "waiting for its death animation"
			elseif AR.SpotOk(q, AR.Spot(q)) == false then
				-- the game's own check says no (another tower overlaps it, or its model hasn't cleared):
				-- don't send anything, look again next second
				q.Why = "spot taken - waiting for it to clear"
			else
				local ok, why = AR.CanPlace(q.PlaceName)
				if ok then
					AR.Placing = q
					task.spawn(AR.PlaceOne, q)
					return
				end
				q.Why = why
			end
		end
	end
end
function AR.PlaceOne(q)
	local ok, err = pcall(function()
		if not (Live.Alive and Cfg.AutoReplace) or q.Cancelled then return end
		q.Tries += 1
		local before = AR.Snapshot()
		local isEvent = AR.Tpl and AR.Tpl.Method == "FireServer"
		local answered, okP, res = false, nil, nil
		task.spawn(function()
			okP, res = AR.Place(q)
			-- a RemoteEvent never answers: count a call that went out as accepted and wait for the tower to show up
			if okP and isEvent then res = true end
			answered = true
		end)
		-- wait for the game's answer (up to 10s) and for the new tower to show up
		local t0, placed = os.clock(), nil
		while true do
			task.wait(0.25)
			pcall(Reg.Rebuild)
			placed = AR.FindPlaced(q, before, 2.5)
			if placed then break end
			local waited = os.clock() - t0
			if answered and not (okP and res) then break end
			if answered and waited > 5 then break end
			if waited > 10 then break end
		end
		if placed then
			AR.Placing = nil   -- done placing: its re-upgrade can start straight away
			AR.Adopt(q, placed)
			return
		end
		local why
		if not answered then
			why = "no answer from the game yet"
		elseif not okP then
			why = "error: " .. tostring(res)
		elseif res then
			why = "placed, waiting for it to show up"
		else
			local can, reason = AR.CanPlace(q.PlaceName)
			why = can and "the game refused it (spot blocked?)" or reason
			if can then
				-- the game's own checks pass and it still says no: usually the old tower's model is still
				-- playing its death there. Only a live tower of yours on the spot ends the entry; otherwise
				-- keep trying, a little slower each time (never forgotten)
				q.Refused = (q.Refused or 0) + 1
				local blocker = AR.Occupant(q.Pos, 1.5)
				if blocker then
					local idx = table.find(AR.Queue, q)
					if idx then table.remove(AR.Queue, idx) end
					Con.Log("INFO", blocker.Name .. " is standing where " .. q.Name .. " was - not replacing it")
					return
				end
				why = "spot still blocked - trying again"
			end
		end
		q.Why = why
		-- the game said yes but the tower hasn't shown up: give it time before placing again (no doubles)
		q.Next = os.clock() + ((answered and okP and res) and 20 or (q.Refused and math.min(2 + q.Refused, 8)) or (q.Tries <= 2 and 1.5 or 3))
		if q.Tries == 1 then Con.Log("INFO", "couldn't replace " .. q.Name .. " yet (" .. why .. ") - will keep trying") end
	end)
	AR.Placing = nil
	if not ok then
		q.Why = "error: " .. tostring(err)
		q.Next = os.clock() + 3
		Con.Log("WARN", "auto-replace placement: " .. tostring(err))
	end
end

--// ----------------------------------------------------------
--// LOADOUT  (which towers you brought, and which of them auto-replace may re-place)
--// Sources, best first: your player data in memory -> folders/values on you -> the hotbar
--// on your screen -> towers you've placed this match. Names you add by hand are kept too.
--// ----------------------------------------------------------
AR.Loadout, AR.LoadoutFrom, AR.LoadoutScanAt = {}, "not scanned yet", -math.huge
AR.LOADOUT_KEYS = { loadout = true, equipped = true, equippedtowers = true, towerloadout = true, hotbar = true, deck = true, slots = true, towerslots = true, equippedunits = true }
function AR.Key(name) return (string.gsub(string.lower(tostring(name or "")), "[^%w]", "")) end
function AR.Allowed(name)
	local key = AR.Key(name)
	for _, n in ipairs(Cfg.ARSkip) do if AR.Key(n) == key then return false end end
	return true
end
function AR.SetAllowed(name, on)
	local key = AR.Key(name)
	for i = #Cfg.ARSkip, 1, -1 do if AR.Key(Cfg.ARSkip[i]) == key then table.remove(Cfg.ARSkip, i) end end
	if not on then table.insert(Cfg.ARSkip, name) end
	Store.Save()
end
-- every tower name the game could mean: tower model folders, towers on the map, objects in memory
function AR.KnownNames()
	local known = {}
	local function add(n) if type(n) == "string" and n ~= "" and #n < 40 then known[AR.Key(n)] = n end end
	-- the game's tower folders are found once (ReplicatedStorage is huge), then just read
	local fresh = AR.TowerFolders ~= nil
	for _, f in ipairs(AR.TowerFolders or {}) do if not f.Parent then fresh = false end end
	if not fresh then
		local list = {}
		Tele.Walk(S.ReplicatedStorage, function(o)
			if o:IsA("Folder") and string.match(string.lower(o.Name), "^towers?$") then table.insert(list, o) end
		end, 6)
		AR.TowerFolders = list
	end
	for _, o in ipairs(AR.TowerFolders) do
		local kids = o:GetChildren()
		if #kids >= 2 and #kids <= 300 then for _, c in ipairs(kids) do add(c.Name) end end
	end
	for _, e in ipairs(Reg.List) do add(e.Name) end
	for _, k in pairs(AR.Known) do add(k.PlaceName) add(k.Name) end
	for _, n in ipairs(Cfg.LoadoutExtra) do add(n) end
	return known
end
-- a table that looks like a loadout: 1-10 tower names (strings, or small tables with a name)
function AR.ReadSlots(t, known, needKnown)
	local names, total, hits = {}, 0, 0
	for _, v in next, t do
		total += 1
		if total > 12 then return nil end
		local n = v
		if type(v) == "table" then
			n = rawget(v, "Name") or rawget(v, "Tower") or rawget(v, "TowerName") or rawget(v, "Type") or rawget(v, "Id")
		elseif typeof(v) == "Instance" and v:IsA("StringValue") then
			n = v.Value
		end
		if type(n) == "string" and n ~= "" and #n < 40 then
			table.insert(names, n)
			if known[AR.Key(n)] then hits += 1 end
		end
	end
	if #names == 0 then return nil end
	if needKnown and hits < math.max(1, math.ceil(#names / 2)) then return nil end
	return names, hits
end
function AR.LoadoutFromMemory(known)
	if typeof(getgc) ~= "function" then return nil end
	-- a full memory walk is heavy: at most once a minute unless you press Refresh
	if AR.MemAt and os.clock() - AR.MemAt < 60 then return AR.MemLast end
	AR.MemAt = os.clock()
	local ok, gc = pcall(getgc, true)
	if not (ok and type(gc) == "table") then return nil end
	local best, bestScore
	for i, v in ipairs(gc) do
		if type(v) == "table" then
			for k, slots in next, v do
				if type(k) == "string" and type(slots) == "table" and AR.LOADOUT_KEYS[string.lower(k)] then
					local names, hits = AR.ReadSlots(slots, known, true)
					if names then
						-- prefer the table that belongs to you (other players' loadouts can be in memory too)
						local mine = rawget(v, "Player") == LP or rawget(v, "UserId") == LP.UserId or rawget(v, "Owner") == LP
						local score = hits + (mine and 100 or 0)
						if not best or score > bestScore then best, bestScore = names, score end
					end
				end
			end
		end
		if i % 2000 == 0 then task.wait() end
		if not Live.Alive then return nil end
	end
	AR.MemLast = best
	return best
end
-- TDX keeps each player's loadout on their Player as attributes: LoadoutSlot1 = "Refractor", LoadoutSlot2 = "EDJ", ...
-- (set when they join, before any tower is placed; LoadoutLoaded turns true once they are filled in)
function AR.LoadoutFromSlots(plr)
	local slots = {}
	for k, v in pairs((plr or LP):GetAttributes()) do
		local i = tonumber(string.match(k, "^LoadoutSlot(%d+)$"))
		if i and type(v) == "string" and v ~= "" then table.insert(slots, { I = i, Name = v }) end
	end
	if #slots == 0 then return nil end
	table.sort(slots, function(a, b) return a.I < b.I end)
	local names = {}
	for _, x in ipairs(slots) do table.insert(names, x.Name) end
	return names
end
function AR.LoadoutFromPlayer(known)
	for _, o in ipairs(LP:GetDescendants()) do
		if not o:IsDescendantOf(LP:FindFirstChildOfClass("PlayerGui") or o) and AR.LOADOUT_KEYS[string.lower(o.Name)] then
			if o:IsA("StringValue") and o.Value ~= "" then
				local okj, arr = pcall(function() return S.HttpService:JSONDecode(o.Value) end)
				local names = okj and type(arr) == "table" and AR.ReadSlots(arr, known, false)
				if names then return names end
			elseif #o:GetChildren() > 0 then
				local names = {}
				for _, c in ipairs(o:GetChildren()) do
					local n = (c:IsA("StringValue") and c.Value ~= "" and c.Value) or c.Name
					table.insert(names, n)
				end
				if #names <= 10 then return names end
			end
		end
	end
	for k, v in pairs(LP:GetAttributes()) do
		if AR.LOADOUT_KEYS[string.lower(k)] and type(v) == "string" then
			local okj, arr = pcall(function() return S.HttpService:JSONDecode(v) end)
			local names = okj and type(arr) == "table" and AR.ReadSlots(arr, known, false)
			if names then return names end
			names = {}
			for n in string.gmatch(v, "[^,;|]+") do table.insert(names, (string.gsub(n, "^%s*(.-)%s*$", "%1"))) end
			if #names > 0 and #names <= 10 then return names end
		end
	end
	return nil
end
-- the tower buttons on your screen: buttons whose name or text is a known tower name
function AR.LoadoutFromScreen(known)
	local pg = LP:FindFirstChildOfClass("PlayerGui")
	if not pg or next(known) == nil then return nil end
	local found, seen = {}, {}
	for _, b in ipairs(pg:GetDescendants()) do
		if b:IsA("GuiButton") and not App.Own(b) and Tele.Visible(b) then
			local hit = known[AR.Key(b.Name)]
			if not hit then
				for _, d in ipairs(b:GetDescendants()) do
					if d:IsA("TextLabel") then hit = known[AR.Key(d.ContentText)] or known[AR.Key(d.Name)] end
					if hit then break end
				end
			end
			if hit and not seen[AR.Key(hit)] then
				seen[AR.Key(hit)] = true
				table.insert(found, { Name = hit, X = b.AbsolutePosition.X })
			end
		end
	end
	if #found == 0 or #found > 10 then return nil end
	table.sort(found, function(a, b) return a.X < b.X end)
	local names = {}
	for _, x in ipairs(found) do table.insert(names, x.Name) end
	return names
end
function AR.ScanLoadout()
	if AR.LoadoutBusy then return end
	local ok, err = pcall(AR.ScanLoadoutRun)
	AR.LoadoutBusy = false
	if not ok then Con.Log("WARN", "loadout scan failed: " .. tostring(err)) end
end
function AR.ScanLoadoutRun()
	if AR.LoadoutBusy then return end
	AR.LoadoutBusy = true
	AR.LoadoutScanAt = os.clock()
	local names, from
	local okL, slots = pcall(AR.LoadoutFromSlots)
	if okL and slots then names, from = slots, "your loadout slots" end
	-- every tower name the game knows: only needed when the slots didn't answer
	local known = names and {} or AR.KnownNames()
	local okP, p
	if not names then okP, p = pcall(AR.LoadoutFromPlayer, known) end
	if okP and p then names, from = p, "your player data" end
	if not names then
		local okM, m = pcall(AR.LoadoutFromMemory, known)
		if okM and m then names, from = m, "game memory" end
	end
	if not names then
		local okS, sc = pcall(AR.LoadoutFromScreen, known)
		if okS and sc then names, from = sc, "your hotbar" end
	end
	local list, seen = {}, {}
	local function add(n)
		if type(n) == "string" and n ~= "" and not seen[AR.Key(n)] then
			seen[AR.Key(n)] = true
			table.insert(list, n)
		end
	end
	for _, n in ipairs(names or {}) do add(n) end
	-- towers you've actually placed (catches anything the scan missed)
	local placed = 0
	for _, e in ipairs(Reg.List) do
		if e.Mine and e.Name and not seen[AR.Key(e.Name)] then add(e.Name) placed += 1 end
	end
	for _, n in ipairs(Cfg.LoadoutExtra) do add(n) end
	if not names then from = #list > 0 and "towers you've placed" or "not found yet" end
	AR.Loadout, AR.LoadoutFrom = list, from
	AR.LoadoutBusy = false
	local sig = table.concat(list, "|")
	if sig ~= AR.LoadoutSig then
		AR.LoadoutSig = sig
		Con.Log("INFO", "loadout (" .. from .. "): " .. (#list > 0 and table.concat(list, ", ") or "none"))
		if #list > 0 then Con.Event("info", "Loadout found: " .. table.concat(list, ", ")) end
		if App.RenderLoadout then pcall(App.RenderLoadout) end
	end
end

--// ----------------------------------------------------------
--// TOWER STATS + ABILITIES  (read straight from the game's own tower objects)
--// TDX tower objects keep DamageDealt / CashEarned / HealingDealt, and
--// AbilityHandler.Abilities[name] = ability with CanUse(), CanAfford() and Use().
--// ----------------------------------------------------------
AB.Used = 0
AB.Busy = setmetatable({}, { __mode = "k" })
AB.AIM_KEYS = {
	"IsManualAimRetargeting", "IsManualAimAtPath", "IsManualAimAtGround", "IsManualAimAtGroundDirectional",
	"IsManualRelocation", "IsManualAimAtTower", "IsManualAimAtEnemy", "IsManualRotation", "IsDirectControl",
}
function AB.Num(obj, k)
	local v = type(obj) == "table" and rawget(obj, k)
	return type(v) == "number" and v or nil
end
function AB.StatText(obj)
	local c, h, d = AB.Num(obj, "CashEarned"), AB.Num(obj, "HealingDealt"), AB.Num(obj, "DamageDealt")
	if c and c > 0 then return "$" .. U.Short(c) .. " earned" end
	if h and h > 0 then return U.Short(h) .. " healed" end
	if d then return U.Short(d) .. " dmg" end
	return "–"
end
-- the abilities of one tower object. Passive and game-triggered ones are left out; ones that need
-- aiming are listed but never fired automatically.
function AB.List(obj)
	local out = {}
	local h = type(obj) == "table" and rawget(obj, "AbilityHandler")
	local abs = type(h) == "table" and rawget(h, "Abilities")
	if type(abs) ~= "table" then return out end
	for key, ab in pairs(abs) do
		if type(ab) == "table" and not rawget(ab, "Passive") and not rawget(ab, "CustomTriggered") then
			local aim = AA.KindOf(ab)
			local name = rawget(ab, "DisplayName") or rawget(ab, "Name") or key
			table.insert(out, { Name = tostring(name), Ab = ab, Auto = aim == nil, Aim = aim, Key = key })
		end
	end
	table.sort(out, function(a, b) return a.Name < b.Name end)
	return out
end
function AB.Cooldown(ab)
	local v = rawget(ab, "CooldownRemaining")
	return type(v) == "number" and v or 0
end
function AB.Ready(ab)
	local okU, can = pcall(function() return ab:CanUse() end)
	return okU and can == true
end
function AB.Key(tower, ability) return tostring(tower) .. " · " .. tostring(ability) end
function AB.Allowed(key)
	for _, n in ipairs(Cfg.AbilityOff) do if n == key then return false end end
	return true
end
function AB.SetAllowed(key, on)
	for i = #Cfg.AbilityOff, 1, -1 do if Cfg.AbilityOff[i] == key then table.remove(Cfg.AbilityOff, i) end end
	if not on then table.insert(Cfg.AbilityOff, key) end
	Store.Save()
end
-- every ability on your towers, grouped by tower type + ability name
function AB.Collect()
	local groups, order = {}, {}
	for _, e in ipairs(Reg.List) do
		if e.Mine and e.Obj and not e.Blocked then
			for _, a in ipairs(AB.List(e.Obj)) do
				local key = AB.Key(e.Name, a.Name)
				local g = groups[key]
				if not g then
					g = { Key = key, Tower = e.Name, Name = a.Name, Auto = a.Auto, Aim = a.Aim, AbKey = a.Key, Items = {}, Owners = {} }
					groups[key] = g
					table.insert(order, g)
				end
				table.insert(g.Items, a.Ab)
				table.insert(g.Owners, e)
			end
		end
	end
	table.sort(order, function(a, b) return a.Key < b.Key end)
	return order
end
-- Ability chaining: several towers with the same ability (three Commanders' Call to Arms) take turns, one every
-- cooldown ÷ towers, so the effect never drops. Without it they all fire together and then nothing happens for
-- the whole cooldown. The full cooldown is read from the ability if the game has it there, else learned from the
-- countdown right after a use.
AB.FullCd, AB.ChainLast = {}, {}
AB.CD_KEYS = { "Cooldown", "MaxCooldown", "CooldownTime", "CooldownDuration", "CooldownLength" }
function AB.FullCooldown(g)
	local best = AB.FullCd[g.Key] or 0
	for _, ab in ipairs(g.Items) do
		for _, k in ipairs(AB.CD_KEYS) do
			local v = rawget(ab, k)
			if type(v) == "number" and v > best and v < 900 then best = v end
		end
		local r = AB.Cooldown(ab)
		if r > best and r < 900 then best = r end
	end
	AB.FullCd[g.Key] = best
	return best
end
-- seconds between two uses in a chained group, or nil when the group isn't chained
function AB.ChainGap(g)
	if not Cfg.ChainAbilities or #g.Items < 2 then return nil end
	local cd = AB.FullCooldown(g)
	if cd > 0 then return cd / #g.Items end
	return 3   -- cooldown not known yet: one at a time until it shows (right after the first use)
end
-- runs twice a second: fire every ready, affordable, allowed ability that needs no aiming
function AB.Step()
	local okT, done, msg = pcall(AA.TeachStep)
	if okT and done ~= nil then pcall(App.AimTaught, done, msg) end
	if not Cfg.AutoAbility then return end
	for _, g in ipairs(AB.Collect()) do
		if g.Aim and g.Aim ~= "manual" then
			local okS, errS = pcall(AA.StepGroup, g)
			if not okS then Con.Log("WARN", "aimed ability: " .. tostring(errS)) end
		end
		local gap = g.Auto and AB.ChainGap(g)
		local last = AB.ChainLast[g.Key]
		local wait = gap and last and os.clock() - last < gap
		if g.Auto and AB.Allowed(g.Key) and not wait then
			local fired = false
			for i, ab in ipairs(g.Items) do
				-- the game takes no upgrade while an ability runs: a replacement getting its levels back goes first
				local claim = AR.Targets[tostring(g.Owners[i].Hash)]
				local hold = claim and claim.Job and claim.Job.Ability
				if not fired and not hold and not AB.Busy[ab] and AB.Ready(ab) then
					local okA, afford = pcall(function() return ab:CanAfford() end)
					if not okA and not AB.AffordErr then
						AB.AffordErr = true
						Con.Log("WARN", "auto-ability can't check ability cost: " .. tostring(afford))
					end
					if okA and afford then
						AB.Busy[ab] = true
						if gap then
							fired = true   -- chained: one per turn
							AB.ChainLast[g.Key] = os.clock()
						end
						task.spawn(function()
							Perf.Sent()
							local ok, res = pcall(function() return ab:Use() end)
							if ok and res ~= false then
								AB.Used += 1
								AB.LastUsed = os.clock()
								Con.Log("INFO", "used " .. g.Name .. " (" .. g.Tower .. ")")
								Con.Event("ability", "Used " .. g.Name .. "  ·  " .. g.Tower)
							elseif not ok then
								Con.Log("WARN", "couldn't use " .. g.Name .. ": " .. tostring(res))
							end
							task.wait(1)
							AB.Busy[ab] = nil
						end)
					end
				end
			end
		end
	end
end
--// ----------------------------------------------------------
--// AIMED ABILITIES  (Goo Gunner, airstrikes: aimed at the path, the ground, an enemy or a tower)
--// Taught once: you use the ability by hand, and Eleven keeps the call the game sent, with where the tower's hash,
--// the spot and the clock are in it. After that it sends that call again with a new spot. If the game's call can't
--// be seen (no remote hook), it keeps the spot you clicked, and later presses the ability and clicks for you.
--// ----------------------------------------------------------
AA.KINDS = {
	IsManualAimAtPath = "path", IsManualAimAtGround = "ground", IsManualAimAtGroundDirectional = "ground",
	IsManualAimAtEnemy = "enemy", IsManualAimAtTower = "tower",
}
-- where each kind can aim: { saved key, label }. The first one is used until you pick another
AA.MODES = {
	path = { { "group", "Biggest group" }, { "first", "First enemy" }, { "spot", "Same spot" } },
	ground = { { "group", "Biggest group" }, { "first", "First enemy" }, { "spot", "Same spot" } },
	enemy = { { "group", "Biggest group" }, { "first", "First enemy" }, { "strong", "Strongest" } },
	tower = { { "tower", "Same tower" } },
}
AA.ENEMY_DIRS = { enemies = true, enemy = true, mobs = true, mob = true, npcs = true, zombies = true, bosses = true, enemyfolder = true, enemymodels = true, cliententities = true }
AA.PATH_WORDS = { path = true, paths = true, waypoints = true, nodes = true, track = true, route = true, routes = true, pathnodes = true, enemypath = true, enemypaths = true, checkpoints = true }
AA.PROG_KEYS = { "Progress", "PathProgress", "DistanceTraveled", "TraveledDistance", "Traveled", "DistanceAlongPath", "NodeProgress" }
AA.RANGE_KEYS = { "Range", "MaxRange", "AimRange", "AbilityRange", "TargetRange" }
AA.RADIUS_KEYS = { "Radius", "AoeRadius", "AOERadius", "BlastRadius", "AreaRadius", "EffectRadius", "SplashRadius" }
AA.NOISE = { "chat", "mouse", "camera", "input", "ping", "emote", "sound", "effect", "log", "replicat" }
AA.Fails, AA.Broken, AA.Why, AA.Shots = {}, {}, {}, 0
AA.SeenAt = setmetatable({}, { __mode = "k" })
AA.NextAt = setmetatable({}, { __mode = "k" })
-- what an ability needs to be aimed at, or nil if it needs no aiming ("manual": moving / turning a tower, never automatic)
function AA.KindOf(ab)
	for _, k in ipairs(AB.AIM_KEYS) do
		if rawget(ab, k) then return AA.KINDS[k] or "manual" end
	end
	return nil
end
function AA.Field(t, k)
	if type(t) ~= "table" then return nil end
	local ok, v = pcall(function() return t[k] end)
	return ok and v or nil
end
function AA.NumIn(t, keys)
	for _, k in ipairs(keys) do
		local v = AA.Field(t, k)
		if type(v) == "number" and v > 0 and v < 2000 then return v end
	end
	return nil
end
function AA.PosOf(v)
	local t = typeof(v)
	if t == "Vector3" then return v end
	if t == "CFrame" then return v.Position end
	if t == "Instance" then
		if v:IsA("BasePart") then return v.Position end
		if v:IsA("Model") then
			local ok, cf = pcall(function() return v:GetPivot() end)
			return ok and cf.Position or nil
		end
		if v:IsA("Attachment") then return v.WorldPosition end
	end
	return nil
end
function AA.Flat(v) return math.sqrt(v.X * v.X + v.Z * v.Z) end

-- the game's own enemy list, like its tower list: a GetEnemies()-style module function (looked for in the background)
function AA.ScanEnemySource()
	AA.SrcBusy = true
	local ps = LP:FindFirstChildOfClass("PlayerScripts")
	for _, m in ipairs(ps and ps:GetDescendants() or {}) do
		if AA.EnemySrc or not Live.Alive then break end
		local l = string.lower(m.Name)
		if m:IsA("ModuleScript") and (string.find(l, "enem", 1, true) or string.find(l, "mob", 1, true)) then
			local ok, mod = Hash.Require(m)
			if ok and type(mod) == "table" then
				for k, f in pairs(mod) do
					local lk = type(k) == "string" and string.lower(k) or ""
					if type(f) == "function" and (string.match(lk, "^get%a*enemies$") or string.match(lk, "^get%a*mobs$")) then
						local self = nil
						local ok2, list = Hash.Timed(1, f)
						if not (ok2 and type(list) == "table") then ok2, list = Hash.Timed(1, f, mod) self = mod end
						if ok2 and type(list) == "table" then
							AA.EnemySrc = { Fn = f, Self = self, Name = m:GetFullName() .. "." .. k .. "()" }
							Con.Log("SCAN", "enemy list found: " .. AA.EnemySrc.Name)
							break
						end
					end
				end
			end
		end
	end
	AA.SrcBusy = false
end
-- folders the enemies' models are in (workspace, two folders deep, and the camera)
function AA.EnemyDirs()
	if AA.Dirs and os.clock() - AA.DirsAt < 10 then return AA.Dirs end
	local out = {}
	local function walk(node, depth)
		for _, c in ipairs(node:GetChildren()) do
			if c:IsA("Folder") or c:IsA("Model") then
				if AA.ENEMY_DIRS[string.lower(c.Name)] then
					table.insert(out, c)
				elseif depth < 2 and c:IsA("Folder") then
					walk(c, depth + 1)
				end
			end
		end
	end
	pcall(walk, workspace, 0)
	if workspace.CurrentCamera then pcall(walk, workspace.CurrentCamera, 1) end
	AA.Dirs, AA.DirsAt = out, os.clock()
	return out
end
-- every enemy on the map: { Pos, Hp, Prog (the game's own progress, if it keeps one), Age (seconds seen), Model, Obj, Id }
function AA.Enemies()
	if AA.EnCache and os.clock() - AA.EnAt < 0.2 then return AA.EnCache end
	local out, seen, now = {}, {}, os.clock()
	local function add(model, obj)
		local key = model or obj
		if key == nil or seen[key] then return end
		local pos = obj and (AA.PosOf(AA.Field(obj, "Position")) or AA.PosOf(AA.Field(obj, "CFrame")))
		pos = pos or AA.PosOf(model)
		if not pos then return end
		local hp
		if obj then
			local hh = AA.Field(obj, "HealthHandler")
			if type(hh) == "table" then
				local ok, v = pcall(function() return hh:GetHealth() end)
				if ok and type(v) == "number" then hp = v end
			end
			if not hp and type(AA.Field(obj, "Health")) == "number" then hp = AA.Field(obj, "Health") end
		end
		if not hp and model then
			local hum = model:FindFirstChildOfClass("Humanoid")
			if hum then hp = hum.Health end
			local a = model:GetAttribute("Health")
			if not hp and type(a) == "number" then hp = a end
		end
		if hp and hp <= 0 then return end
		local prog
		for _, k in ipairs(AA.PROG_KEYS) do
			local v = (obj and AA.Field(obj, k)) or (model and model:GetAttribute(k))
			if type(v) == "number" then prog = v break end
		end
		seen[key] = true
		AA.SeenAt[key] = AA.SeenAt[key] or now
		table.insert(out, { Pos = pos, Hp = hp or 0, Prog = prog, Age = now - AA.SeenAt[key], Model = model, Obj = obj, Id = obj and Hash.KeyOf(obj) or nil })
	end
	if not AA.EnemySrc and not AA.SrcBusy and os.clock() - (AA.SrcTry or -99) > 20 then
		AA.SrcTry = os.clock()
		task.spawn(AA.ScanEnemySource)
	end
	local src = AA.EnemySrc
	if src then
		local ok, list = pcall(src.Fn, src.Self)
		if ok and type(list) == "table" then
			local n = 0
			for _, obj in pairs(list) do
				n += 1
				if n > 400 then break end
				if type(obj) == "table" and AA.Field(obj, "IsAlive") ~= false and not AA.Field(obj, "Destroyed") and not AA.Field(obj, "IsDead") then
					local okM, m = pcall(Hash.ModelIn, obj)
					add(okM and m or nil, obj)
				end
			end
		end
	end
	for _, dir in ipairs(AA.EnemyDirs()) do
		if dir.Parent then
			for _, c in ipairs(dir:GetChildren()) do
				if c:IsA("Model") or c:IsA("BasePart") then add(c, nil) end
			end
		end
	end
	AA.EnCache, AA.EnAt = out, now
	return out
end
-- the map's path(s), each a list of points in walking order. Path folders hold parts or attachments numbered
-- 1, 2, 3 ("Node4", "Waypoint 7"...); Start / Spawn go first and End / Base last
function AA.Paths()
	if AA.PathCache and os.clock() - AA.PathAt < (#AA.PathCache > 0 and 30 or 5) then return AA.PathCache end
	local found, count = {}, 0
	local function nodesOf(f)
		local pts = {}
		for _, c in ipairs(f:GetChildren()) do
			local p = (c:IsA("BasePart") or c:IsA("Attachment")) and AA.PosOf(c)
			if p then
				local l = string.lower(c.Name)
				local n = tonumber(string.match(l, "(%d+)%s*$"))
				if not n and (l == "start" or l == "spawn") then n = -1 end
				if not n and (l == "end" or l == "finish" or l == "base" or l == "exit") then n = 1e6 end
				if n then table.insert(pts, { N = n, P = p }) end
			end
		end
		if #pts < 2 then return nil end
		table.sort(pts, function(a, b) return a.N < b.N end)
		local line, len = {}, 0
		for i, x in ipairs(pts) do
			table.insert(line, x.P)
			if i > 1 then len += (x.P - pts[i - 1].P).Magnitude end
		end
		return { P = line, Len = len, Name = f:GetFullName() }
	end
	local function look(node, depth)
		for _, c in ipairs(node:GetChildren()) do
			count += 1
			if count > 5000 then return end
			if c:IsA("Folder") or c:IsA("Model") then
				local l = string.lower(c.Name)
				if AA.PATH_WORDS[l] or string.match(l, "^path%s*%d+$") or string.match(l, "^route%s*%d+$") then
					local line = nodesOf(c)
					if line then
						table.insert(found, line)
					else
						for _, s in ipairs(c:GetChildren()) do
							if s:IsA("Folder") or s:IsA("Model") then
								local l2 = nodesOf(s)
								if l2 then table.insert(found, l2) end
							end
						end
					end
				elseif depth < 3 and not D.Containers[c] and not c:FindFirstChildOfClass("Humanoid") then
					look(c, depth + 1)
				end
			end
		end
	end
	pcall(look, workspace, 0)
	AA.PathCache, AA.PathAt = found, os.clock()
	return found
end
-- where p is on the path: the closest point on it, how far off it is, and the distance still to go to its end
function AA.Along(p)
	local best
	for _, line in ipairs(AA.Paths()) do
		local walked = 0
		for i = 1, #line.P - 1 do
			local a, b = line.P[i], line.P[i + 1]
			local d = b - a
			local len = d.Magnitude
			if len > 0 then
				local t = math.clamp((p - a):Dot(d) / (len * len), 0, 1)
				local q = a + d * t
				local off = AA.Flat(p - q)
				if not best or off < best.Off then best = { Off = off, Point = q, Left = line.Len - (walked + len * t) } end
			end
			walked += len
		end
	end
	return best
end
function AA.OnPath(kind, p)
	if kind ~= "path" then return p end
	local a = AA.Along(p)
	return (a and a.Off < 60) and a.Point or p
end

-- saved per ability (shared by every profile): the call, or the spot to click
function AA.Tpl(key)
	local all = type(Cfg.AimCalls) == "table" and Cfg.AimCalls or nil
	local tpl = all and all[key]
	if type(tpl) ~= "table" then return nil end
	if tpl.Click then return type(tpl.Spot) == "table" and tpl or nil end
	if type(tpl.Remote) ~= "string" or type(tpl.Args) ~= "table" then return nil end
	return tpl
end
function AA.Save(key, tpl)
	local all = type(Cfg.AimCalls) == "table" and table.clone(Cfg.AimCalls) or {}
	all[key] = tpl
	Cfg.AimCalls = all
	AA.Broken[key], AA.Fails[key], AA.Why[key] = nil, 0, nil
	Store.Save()
end
function AA.Forget(key)
	if type(Cfg.AimCalls) ~= "table" then return end
	local all = table.clone(Cfg.AimCalls)
	all[key] = nil
	Cfg.AimCalls = next(all) and all or false
	AA.Broken[key] = nil
	Store.Save()
end
-- where you picked for it to aim (per profile)
function AA.ModeOf(key, kind)
	local m = type(Cfg.AimMode) == "table" and Cfg.AimMode[key]
	local modes = AA.MODES[kind] or {}
	for _, x in ipairs(modes) do if x[1] == m then return m end end
	return modes[1] and modes[1][1]
end
function AA.SetMode(key, mode)
	local all = type(Cfg.AimMode) == "table" and table.clone(Cfg.AimMode) or {}
	all[key] = mode
	Cfg.AimMode = all
	Store.Save()
end
function AA.ModeLabel(kind, mode)
	for _, x in ipairs(AA.MODES[kind] or {}) do if x[1] == mode then return x[2] end end
	return tostring(mode)
end

-- teaching: you use the ability by hand once
AA.CLOCKS = {
	clock = function() return os.clock() end, server = function() return workspace:GetServerTimeNow() end,
	tick = function() return tick() end, unix = function() return os.time() end,
}
function AA.ClockOf(v)
	if type(v) ~= "number" or v < 10 then return nil end
	for name, f in pairs(AA.CLOCKS) do
		local ok, now = pcall(f)
		if ok and type(now) == "number" and math.abs(now - v) < 3 then return name end
	end
	return nil
end
-- every value in a call with where it is (argument number, then keys inside tables, 3 deep)
function AA.Walk(args, fn)
	local function go(v, path, depth)
		fn(v, path)
		if type(v) == "table" and depth < 3 then
			local n = 0
			for k, x in pairs(v) do
				n += 1
				if n > 32 then break end
				if type(k) == "string" or type(k) == "number" then
					local p = table.clone(path)
					table.insert(p, k)
					go(x, p, depth + 1)
				end
			end
		end
	end
	for i = 1, args.n or #args do go(args[i], { i }, 0) end
end
function AA.GetAt(args, path)
	local v = args
	for _, k in ipairs(path) do
		if type(v) ~= "table" then return nil end
		v = v[k]
	end
	return v
end
function AA.SetAt(args, path, value)
	local v = args
	for i = 1, #path - 1 do v = type(v) == "table" and v[path[i]] or nil end
	if type(v) == "table" then v[path[#path]] = value end
end
function AA.Teach(g)
	if not g or not g.Aim or g.Aim == "manual" then return false, "This ability can't be aimed by Eleven." end
	AA.StopTeach()
	local hashes, models, prev, all = {}, {}, {}, {}
	for _, e in ipairs(Reg.List) do if e.Hash ~= nil then all[tostring(e.Hash)] = true end end
	for i, e in ipairs(g.Owners) do
		if e.Hash ~= nil then hashes[tostring(e.Hash)] = e end
		if e.M then models[e.M] = e end
		prev[i] = AB.Cooldown(g.Items[i])
	end
	AA.Teaching = {
		Key = g.Key, Name = g.Name, AbKey = g.AbKey, Tower = g.Tower, Kind = g.Aim, Items = g.Items, Owners = g.Owners,
		Hashes = hashes, Models = models, AllHashes = all, Prev = prev, Calls = {}, Started = os.clock(),
	}
	AA.TeachWhy = nil
	G.ElevenAimTeach = true
	return true
end
function AA.StopTeach(why)
	if AA.Teaching then AA.TeachWhy = why end
	AA.Teaching = nil
	G.ElevenAimTeach = nil
end
-- a call while teaching (from the remote hook)
function AA.OnCall(remote, method, args)
	local t = AA.Teaching
	if not t or #t.Calls >= 80 then return end
	local copy = { n = args.n or #args }
	for i = 1, copy.n do copy[i] = args[i] end
	table.insert(t.Calls, { Remote = remote, Method = method, Args = copy, T = os.clock() })
end
-- a click on the map while teaching: the spot in the world under the mouse
function AA.OnClick(screen)
	local t = AA.Teaching
	local cam = workspace.CurrentCamera
	if not (t and cam) then return end
	local ray = cam:ScreenPointToRay(screen.X, screen.Y)
	local params = RaycastParams.new()
	pcall(function()
		params.FilterType = Enum.RaycastFilterType.Exclude
		params.FilterDescendantsInstances = { LP.Character }
	end)
	local hit = workspace:Raycast(ray.Origin, ray.Direction * 1000, params)
	if hit then t.Click = { Pos = hit.Position, T = os.clock() } end
end
-- how much a call looks like "use this ability here"
function AA.Score(t, c)
	local s, info = 0, {}
	local rn = string.lower(c.Remote.Name)
	if string.find(rn, "abil", 1, true) then s += 3 end
	for _, w in ipairs(AA.NOISE) do if string.find(rn, w, 1, true) then s -= 8 end end
	local names = { string.lower(t.Name) }
	if t.AbKey then table.insert(names, string.lower(tostring(t.AbKey))) end
	local towerHits = {}
	AA.Walk(c.Args, function(v, path)
		local tv = typeof(v)
		if (type(v) == "number" or type(v) == "string") and t.Hashes[tostring(v)] and not info.Hash then
			info.Hash, info.HashType = path, "id"
		elseif tv == "Instance" and t.Models[v] and not info.Hash then
			info.Hash, info.HashType = path, "model"
		elseif (type(v) == "number" or type(v) == "string") and t.AllHashes[tostring(v)] then
			table.insert(towerHits, path)
		end
		if (tv == "Vector3" or tv == "CFrame") and not info.Pos then info.Pos, info.PosType = path, tv end
		if not info.Time and AA.ClockOf(v) then info.Time, info.Clock = path, AA.ClockOf(v) end
		if type(v) == "string" then
			for _, n in ipairs(names) do if string.lower(v) == n then info.Named = true end end
		end
		if t.Kind == "enemy" and not info.Enemy and tv == "Instance" and v:IsA("Model") then
			for _, en in ipairs(AA.Enemies()) do if en.Model == v then info.Enemy, info.EnemyType = path, "model" end end
		end
		if t.Kind == "enemy" and not info.Enemy and (type(v) == "number" or type(v) == "string") and not t.Hashes[tostring(v)] then
			for _, en in ipairs(AA.Enemies()) do if en.Id ~= nil and tostring(en.Id) == tostring(v) then info.Enemy, info.EnemyType = path, "id" end end
		end
	end)
	if t.Kind == "tower" then
		for _, p in ipairs(towerHits) do
			if not info.Hash or table.concat(p, ".") ~= table.concat(info.Hash, ".") then info.Target = p break end
		end
	end
	if info.Hash then s += 4 end
	if info.Named then s += 3 end
	local aimed = (t.Kind == "path" or t.Kind == "ground") and info.Pos or (t.Kind == "enemy" and (info.Enemy or info.Pos)) or (t.Kind == "tower" and info.Target)
	if aimed then s += 3 end
	if t.Used and math.abs(c.T - t.Used) < 2.5 then s += 2 end
	info.Aimed = aimed and true or false
	return s, info
end
function AA.FinishTeach()
	local t = AA.Teaching
	if not t then return end
	local best, bestS, bestInfo
	for _, c in ipairs(t.Calls) do
		local s, info = AA.Score(t, c)
		if info.Aimed and (info.Hash or info.Named) and s >= 7 and (not best or s > bestS) then best, bestS, bestInfo = c, s, info end
	end
	AA.StopTeach()
	if best then
		local enc = RC.EncArgs(best.Args)
		if enc then
			local tpl = {
				V = 1, Kind = t.Kind, Remote = best.Remote:GetFullName(), Method = best.Method, N = best.Args.n, Args = enc,
				Hash = bestInfo.Hash, HashType = bestInfo.HashType, Pos = bestInfo.Pos, PosType = bestInfo.PosType,
				Enemy = bestInfo.Enemy, EnemyType = bestInfo.EnemyType, Target = bestInfo.Target, Time = bestInfo.Time, Clock = bestInfo.Clock, At = os.time(),
			}
			local spot = bestInfo.Pos and AA.PosOf(AA.GetAt(best.Args, bestInfo.Pos))
			if spot then tpl.Spot = { spot.X, spot.Y, spot.Z } end
			if t.Cd and t.Cd > 0 and t.Cd < 900 then tpl.Cd = t.Cd end
			-- how far from the tower you aimed: a safe range when the game doesn't say what the real one is
			local own = t.Owners[t.UsedIdx or 1]
			local here = own and own.M and AA.PosOf(own.M)
			if spot and here then tpl.Dist = AA.Flat(spot - here) end
			AA.Save(t.Key, tpl)
			Con.Log("INFO", "aimed ability learned: " .. t.Key .. " via " .. best.Remote.Name)
			return true, "Learned " .. t.Name .. " (" .. best.Remote.Name .. ")."
		end
	end
	if t.Used and t.Click then
		AA.Save(t.Key, { V = 1, Kind = t.Kind, Click = true, Spot = { t.Click.Pos.X, t.Click.Pos.Y, t.Click.Pos.Z }, At = os.time() })
		Con.Log("INFO", "aimed ability learned as clicks: " .. t.Key)
		return true, "Learned " .. t.Name .. ". The game's call couldn't be seen, so Eleven will press it and click for you."
	end
	if t.Used then return false, "Saw you use " .. t.Name .. ", but not where you aimed it. Try again and click on the map to aim." end
	return false, "Didn't see you use " .. t.Name .. ". Press Teach and use it again."
end
-- every refresh while teaching: did you use it? (its cooldown started)
function AA.TeachStep()
	local t = AA.Teaching
	if not t then return nil end
	for i, ab in ipairs(t.Items) do
		local cd = AB.Cooldown(ab)
		if cd > (t.Prev[i] or 0) + 0.5 and not t.Used then t.Used, t.UsedIdx, t.Cd = os.clock(), i, cd end
		t.Prev[i] = cd
	end
	-- or a call that's clearly it (some abilities show no cooldown)
	if not t.Used and not t.Sure then
		for _, c in ipairs(t.Calls) do
			local s, info = AA.Score(t, c)
			if s >= 10 and info.Aimed then t.Sure = os.clock() break end
		end
	end
	local at = t.Used or t.Sure
	if at and os.clock() - at > 0.8 then return AA.FinishTeach() end
	if os.clock() - t.Started > 90 then
		AA.StopTeach("timeout")
		return false, "Teaching " .. t.Name .. " timed out. Press Teach to try again."
	end
	return nil
end

-- the ground under a point, like a real click would hit. An enemy's position is its model's centre, in the air:
-- the game checks an aimed spot (on the path, in range) and refuses one that isn't on the ground
function AA.Ground(p)
	if typeof(p) ~= "Vector3" then return p end
	local skip = {}
	for _, d in ipairs(AA.EnemyDirs()) do table.insert(skip, d) end
	for c in pairs(D.Containers or {}) do if typeof(c) == "Instance" then table.insert(skip, c) end end
	for _, pl in ipairs(S.Players:GetPlayers()) do if pl.Character then table.insert(skip, pl.Character) end end
	if workspace.CurrentCamera then table.insert(skip, workspace.CurrentCamera) end
	local ok, hit = pcall(function()
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Exclude
		params.FilterDescendantsInstances = skip
		return workspace:Raycast(p + Vector3.new(0, 30, 0), Vector3.new(0, -150, 0), params)
	end)
	return (ok and hit) and hit.Position or p
end
-- the tower's range: from the ability, the tower object or the model, else a bit past where you aimed when teaching
function AA.RangeOf(tpl, owner, ab)
	local r = AA.NumIn(ab, AA.RANGE_KEYS) or (owner and AA.NumIn(owner.Obj, AA.RANGE_KEYS))
	if not r and owner and owner.M then
		for _, k in ipairs(AA.RANGE_KEYS) do
			local ok, v = pcall(function() return owner.M:GetAttribute(k) end)
			if ok and type(v) == "number" and v > 0 and v < 2000 then r = v break end
		end
	end
	if not r and type(tpl.Dist) == "number" then r = math.max(tpl.Dist * 1.25, 20) end
	return r
end
-- where to aim this tower's ability: a position (and the enemy, for abilities aimed at one), or nil + why not
function AA.Pick(g, tpl, owner, ab)
	local list = AA.Enemies()
	if #list == 0 then return nil, "no enemies on the map" end
	local mode = AA.ModeOf(g.Key, g.Aim)
	if mode == "spot" then
		local s = tpl.Spot
		if type(s) ~= "table" then return nil, "no spot saved - teach it again" end
		return Vector3.new(s[1], s[2], s[3])
	end
	if mode == "tower" then return true end   -- the call keeps the tower you aimed it at
	-- only enemies in this tower's range, when the game says what it is
	local here = owner and owner.M and AA.PosOf(owner.M)
	local range = AA.RangeOf(tpl, owner, ab)
	local cands = {}
	for _, en in ipairs(list) do
		if not (range and here) or AA.Flat(en.Pos - here) <= range then table.insert(cands, en) end
	end
	if #cands == 0 then return nil, "no enemies in range" end
	-- how far each still has to go: along the path if Eleven found it, else the game's own progress, else the longest alive
	for _, en in ipairs(cands) do
		local a = AA.Along(en.Pos)
		en.Left = a and a.Left or (en.Prog and -en.Prog) or -en.Age
	end
	local best
	if mode == "first" then
		for _, en in ipairs(cands) do if not best or en.Left < best.Left then best = en end end
	elseif mode == "strong" then
		for _, en in ipairs(cands) do if not best or en.Hp > best.Hp or (en.Hp == best.Hp and en.Left < best.Left) then best = en end end
	else
		local r = AA.NumIn(ab, AA.RADIUS_KEYS) or 10
		local bestN = 0
		for _, en in ipairs(cands) do
			local n = 0
			for _, o in ipairs(list) do if AA.Flat(o.Pos - en.Pos) <= r then n += 1 end end
			if not best or n > bestN or (n == bestN and en.Left < best.Left) then best, bestN = en, n end
		end
		if g.Aim ~= "enemy" then
			local sum, n = Vector3.new(0, 0, 0), 0
			for _, o in ipairs(list) do
				if AA.Flat(o.Pos - best.Pos) <= r then
					sum += o.Pos
					n += 1
				end
			end
			local centre = sum / n
			-- the middle of a group can be just outside the range even when its enemies aren't
			if range and here and AA.Flat(centre - here) > range then centre = best.Pos end
			return AA.Ground(AA.OnPath(g.Aim, centre)), best
		end
	end
	if g.Aim == "enemy" then return best.Pos, best end
	return AA.Ground(AA.OnPath(g.Aim, best.Pos)), best
end
-- the backup: press the ability (the game starts aiming), then click the spot on the screen
function AA.Click(ab, pos)
	local cam = workspace.CurrentCamera
	if not cam then return false, "no camera" end
	local v, onScreen = cam:WorldToViewportPoint(pos)
	if not onScreen or v.Z <= 0 then return false, "the spot is off the screen" end
	local inset = Vector2.new(0, 0)
	pcall(function() inset = S.GuiService:GetGuiInset() end)
	if App.OverEleven and App.OverEleven(Vector2.new(v.X, v.Y - inset.Y)) then return false, "the spot is behind Eleven's window" end
	local okU, err = pcall(function() return ab:Use() end)
	if not okU then return false, tostring(err) end
	task.wait(0.2)
	local ok, e2 = pcall(function()
		local vim = game:GetService("VirtualInputManager")
		vim:SendMouseButtonEvent(v.X, v.Y, 0, true, game, 1)
		task.wait(0.05)
		vim:SendMouseButtonEvent(v.X, v.Y, 0, false, game, 1)
	end)
	if not ok then return false, "can't click on this executor (" .. tostring(e2) .. ")" end
	Perf.Sent()
	return true
end
-- send the learned call with this tower and this spot
function AA.Fire(tpl, owner, ab, pos, enemy)
	if tpl.Click then return AA.Click(ab, typeof(pos) == "Vector3" and pos or Vector3.new(tpl.Spot[1], tpl.Spot[2], tpl.Spot[3])) end
	local remote = RC.FindRemote(tpl.Remote)
	if not remote then return false, "the game's " .. tostring(tpl.Remote) .. " isn't there" end
	local args = RC.ArgsOf(tpl)
	-- Eleven keeps hashes as text: send it as the type the game itself sent when you taught it (a number,
	-- usually). "123" where the game wants 123 is a different tower to the server, so it refused every shot
	local function sameType(path, v)
		local old = AA.GetAt(args, path)
		if type(old) == "number" then return tonumber(v) or v end
		if type(old) == "string" and v ~= nil then return tostring(v) end
		return v
	end
	if tpl.Hash then AA.SetAt(args, tpl.Hash, tpl.HashType == "model" and owner.M or sameType(tpl.Hash, owner.Hash)) end
	if tpl.Pos and typeof(pos) == "Vector3" then
		local val = pos
		if tpl.PosType == "CFrame" then
			local old = AA.GetAt(args, tpl.Pos)
			local okR, cf = pcall(function() return CFrame.new(pos) * old.Rotation end)
			val = okR and cf or CFrame.new(pos)
		end
		AA.SetAt(args, tpl.Pos, val)
	end
	if tpl.Enemy and type(enemy) == "table" then AA.SetAt(args, tpl.Enemy, tpl.EnemyType == "model" and enemy.Model or sameType(tpl.Enemy, enemy.Id)) end
	if tpl.Time and AA.CLOCKS[tpl.Clock] then
		local okC, now = pcall(AA.CLOCKS[tpl.Clock])
		if okC then AA.SetAt(args, tpl.Time, now) end
	end
	local fn = tpl.Method == "InvokeServer" and remote.InvokeServer or remote.FireServer
	Perf.Sent()
	AR.MarkOwn(remote, args, "ability")
	local res = table.pack(pcall(fn, remote, table.unpack(args, 1, args.n)))
	AR.Own = nil
	if not res[1] then return false, tostring(res[2]) end
	AA.LastArgs = args
	if tpl.Method == "InvokeServer" then
		local r1, r2 = res[2], res[3]
		AA.LastReply = tostring(r1) .. (res.n > 2 and (", " .. tostring(r2)) or "")
		if r1 == false then return false, "the game said no" .. (r2 ~= nil and (" (" .. tostring(r2) .. ")") or "") end
		return true, nil, r1 == true or type(r1) == "table"
	end
	return true
end
-- one refresh of one aimed ability: fire it at the best spot when it's ready
function AA.StepGroup(g)
	if not AB.Allowed(g.Key) or AA.Broken[g.Key] or AA.Teaching then return end
	local tpl = AA.Tpl(g.Key)
	if not tpl then return end
	local gap = AB.ChainGap(g)
	local last = AB.ChainLast[g.Key]
	if gap and last and os.clock() - last < gap then return end
	for i, ab in ipairs(g.Items) do
		local owner = g.Owners[i]
		if owner and not AB.Busy[ab] and AB.Ready(ab) and os.clock() >= (AA.NextAt[ab] or 0) then
			local okA, afford = pcall(function() return ab:CanAfford() end)
			if okA and afford then
				local pos, extra = AA.Pick(g, tpl, owner, ab)
				if pos == nil then
					AA.Why[g.Key] = extra
					return
				end
				AA.Why[g.Key] = nil
				AB.Busy[ab] = true
				AB.ChainLast[g.Key] = os.clock()
				task.spawn(function()
					local ok, why, sure = AA.Fire(tpl, owner, ab, pos, extra)
					task.wait(1.5)
					if ok and (sure or AB.Cooldown(ab) > 0 or not AB.Ready(ab)) then
						-- a call Eleven sends itself doesn't always start the cooldown the game shows you: wait it out
						-- anyway, or the next shot goes out while the server still has it cooling down and is refused
						local cd = math.max(AB.Cooldown(ab), tpl.Cd or 0, AB.FullCooldown(g))
						AA.NextAt[ab] = os.clock() + math.max(cd - 1.5, 1)
						AA.Fails[g.Key] = 0
						AA.Shots += 1
						AB.Used += 1
						AB.LastUsed = os.clock()
						Con.Log("INFO", "aimed " .. g.Name .. " (" .. g.Tower .. ")" .. (typeof(pos) == "Vector3" and (" at " .. U.Fmt(pos)) or ""))
						Con.Event("ability", "Aimed " .. g.Name .. "  ·  " .. g.Tower)
					else
						AA.Fails[g.Key] = (AA.Fails[g.Key] or 0) + 1
						AA.LastErr = ok and "the game didn't use it" or tostring(why)
						Con.Log("WARN", "aimed " .. g.Name .. " didn't go through: " .. AA.LastErr)
						-- the spot can be the problem (off screen, behind the window): only stop after it fails twice in a row
						if AA.Fails[g.Key] >= 2 and not (why and string.find(why, "screen", 1, true)) and not (why and string.find(why, "window", 1, true)) then
							AA.Broken[g.Key] = AA.LastErr
							App.Flash("Stopped aiming " .. g.Name .. ": " .. AA.LastErr .. ". Teach it again in Automation > Abilities.", T.Warn)
						end
					end
					AB.Busy[ab] = nil
				end)
				return   -- one aimed shot per refresh, so the next one aims at where enemies are then
			end
		end
	end
end

-- "ready" / "12s" / "needs aiming" for a group of the same ability
function AB.Status(g)
	if g.Aim and g.Aim ~= "manual" and not AA.Tpl(g.Key) then return "needs aiming - teach it on the Abilities page" end
	if not g.Auto and not g.Aim or g.Aim == "manual" then return "needs aiming - use it yourself" end
	local ready, soonest = 0, math.huge
	for _, ab in ipairs(g.Items) do
		if AB.Ready(ab) then ready += 1 else soonest = math.min(soonest, AB.Cooldown(ab)) end
	end
	local n = #g.Items
	local towers = n .. (n == 1 and " tower" or " towers")
	if ready > 0 then return towers .. "  ·  ready" end
	if soonest < math.huge and soonest > 0 then return towers .. "  ·  ready in " .. math.ceil(soonest) .. "s" end
	return towers .. "  ·  not usable right now"
end

--// ==========================================================
--// APP ROOT
--// ==========================================================
App.Guis = {}
-- true for anything inside Eleven's own screens (so a "Wave 37" or "$12.5k" Eleven shows is never read back as the game's)
function App.Own(o)
	for _, g in ipairs(App.Guis) do
		if o == g or o:IsDescendantOf(g) then return true end
	end
	return false
end
App.Host = App.Parent()
do
	local OLD = { Eleven = 1, ElevenLobby = 1, ElevenHud = 1, ElevenToasts = 1, ElevenGuide = 1, ElevenEdit = 1, ElevenWorld = 1, ElevenTag = 1, PrismHolo = 1, PrismHoloWorld = 1, PrismTag = 1, PrismHUD = 1 }
	for _, old in ipairs(App.Host:GetChildren()) do if OLD[old.Name] then pcall(function() old:Destroy() end) end end
end
-- three layers: the overlay on the game, the window, and what goes over both (notifications, tips, the loading screen)
do
	local function screen(name, order) return U.New("ScreenGui", { Name = name, ResetOnSpawn = false, IgnoreGuiInset = true, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = order }) end
	App.Hud, App.Root, App.Top = screen("ElevenHud", 59), screen("Eleven", 60), screen("ElevenToasts", 62)
end
App.World = U.New("Folder", { Name = "ElevenWorld" })
App.Guis = { App.Hud, App.Root, App.Top }
local Hud, Root, Top = App.Hud, App.Root, App.Top
App.Tags, App.Lights, App.LightSeen = {}, {}, {}
App.Pages, App.Nav, App.NavList, App.Index, App.Sigs = {}, {}, {}, {}, {}
App.Open, App.Mode, App.Frame = false, nil, 0   -- Open: is the window showing?
App.Booting = true   -- until everything is loaded (and the loading screen is gone)
App.Data = {}   -- what the game shows right now: Wave, Cash, Hp, Max (refreshed twice a second)

--// ----------------------------------------------------------
--// KIT  (the building blocks of the window and the overlay)
--// A dark gradient window, see-through cards with a hairline that's brighter along the top, and one accent colour
--// for the main action, what's picked and what's on. Everything that moves uses the timings in M.
--// ----------------------------------------------------------
local M = {}
do
	local function info(t, style, dir) return TweenInfo.new(t, Enum.EasingStyle[style], Enum.EasingDirection[dir or "Out"]) end
	M.Press, M.Fast, M.Base, M.Enter = info(0.08, "Quad"), info(0.12, "Quad"), info(0.18, "Quint"), info(0.24, "Quint")
	M.Open, M.Exit, M.Slide, M.Pop = info(0.3, "Quint"), info(0.16, "Quad", "In"), info(0.35, "Back"), info(0.28, "Back")
	M.Drift, M.Rise, M.Leave, M.Life, M.Long = info(0.5, "Quint"), info(0.6, "Quint"), info(0.35, "Quad"), info(4, "Linear"), info(8, "Linear")
end
local HALF = Vector2.new(0.5, 0.5)
local FX = { Spin = {}, Shine = {}, Flow = {}, Breath = {}, Steps = {} }   -- everything that keeps moving runs from one loop (further down)
local New, Frame, Label, Paint = U.New, U.Frame, U.Text, Theme.Paint
local function Fill(o, v)
	if type(v) == "table" then o.BackgroundColor3, o.BackgroundTransparency = v[1], v[2] else o.BackgroundColor3 = v end
end
local function Round(o, r) New("UICorner", { Parent = o, CornerRadius = r == "full" and UDim.new(1, 0) or UDim.new(0, r or 8) }) return o end
local function Stroke(o, tr, col) return New("UIStroke", { Parent = o, Color = col or T.Lift, Transparency = tr or 0.87, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }) end
-- a hairline that's brighter along the top, like light catching the edge
local function Edge(o, tr)
	local st = Stroke(o, tr or 0.84)
	New("UIGradient", { Parent = st, Rotation = 90, Transparency = NumberSequence.new(0, 0.55) })
	return st
end
-- an accent gradient that follows the accent colour
local function Shade(o, kind, rot)
	local g = New("UIGradient", { Parent = o, Rotation = rot or 0 })
	Paint(g, function() g.Color = T.Seq[kind] end)
	return g
end
local function Pad(o, t, r, b, l)
	return New("UIPadding", { Parent = o, PaddingTop = UDim.new(0, t), PaddingRight = UDim.new(0, r or t), PaddingBottom = UDim.new(0, b or t), PaddingLeft = UDim.new(0, l or r or t) })
end
local function Stack(o, gap) return New("UIListLayout", { Parent = o, Padding = UDim.new(0, gap or 0), SortOrder = Enum.SortOrder.LayoutOrder }) end
local function Line(o, gap, right)
	return New("UIListLayout", {
		Parent = o, Padding = UDim.new(0, gap or 8), SortOrder = Enum.SortOrder.LayoutOrder, FillDirection = Enum.FillDirection.Horizontal,
		VerticalAlignment = Enum.VerticalAlignment.Center, HorizontalAlignment = right and Enum.HorizontalAlignment.Right or Enum.HorizontalAlignment.Left,
	})
end
local function Grid(o, cell, gap) return New("UIGridLayout", { Parent = o, CellSize = cell, CellPadding = UDim2.fromOffset(gap, gap), SortOrder = Enum.SortOrder.LayoutOrder }) end
local function Click(props)
	props.Class = "TextButton"
	props.Text = props.Text or ""
	return Label(props)
end
-- how: one of M, or seconds. With Reduce motion on, things just jump to where they're going
local function Tween(o, how, props)
	if Cfg.Calm then
		for k, v in pairs(props) do o[k] = v end
		return nil
	end
	local tw = S.TweenService:Create(o, type(how) == "number" and TweenInfo.new(how, Enum.EasingStyle.Quint, Enum.EasingDirection.Out) or how, props)
	tw:Play()
	return tw
end
local function Clear(o) for _, c in ipairs(o:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end end
-- draw a list again only when what it shows has changed (so nothing flickers while you point at it). True when it drew
local function Redraw(holder, sig, draw)
	if App.Sigs[holder] == sig then return false end
	App.Sigs[holder] = sig
	Clear(holder)
	draw(holder)
	return true
end
local function Say(o, text) if o.Text ~= text then o.Text = text end end

function U.Initials(name)
	name = tostring(name or "?")
	local a, b = string.match(name, "^(%w)%w*%s+(%w)")
	if a then return string.upper(a .. b) end
	return string.upper(string.sub(name, 1, 1)) .. string.lower(string.sub(name, 2, 2))
end
-- a rounded tile with letters on it (tower pictures sit on top of one)
function U.Avatar(parent, text, size, props)
	props = props or {}
	props.Parent, props.BackgroundColor3, props.Size = parent, T.Raised, UDim2.fromOffset(size, size)
	local f = Round(Frame(props), math.max(4, math.floor(size * 0.22)))
	local l = Label({ Parent = f, Text = text, Font = T.Bold, TextSize = math.max(8, math.floor(size * 0.38)), TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.fromScale(1, 1), TextTruncate = Enum.TextTruncate.None })
	return f, l
end
function U.HealthColor(f)
	f = tonumber(f) or 0
	if f > 0.6 then return T.Good end
	if f > 0.3 then return T.Warn end
	return T.Bad
end

-- Eleven's own icons: icons/sheet.png on GitHub, 4 x 4 white icons of 64 px (drawn from icons/src/*.svg), which travel
-- inside this script and are recoloured here. Until the sheet is there, or if the executor can't show it, the same
-- icons drawn from frames stand in; a few small ones (minimise, zoom...) are always drawn.
App.ICON_INDEX = {
	home = 0, towers = 1, auto = 2, abilities = 3, queue = 4, strategy = 5, macro = 6, match = 7,
	profiles = 8, settings = 9, skip = 10, close = 11, check = 12, alert = 13, info = 14, search = 15,
}
App.ICON_CELL, App.ICON_COLS = 64, 4
-- x, y, w, h, corner, outline thickness (nil = filled), rotation
App.ICONS = {
	home = { { 0, 0, 7, 7, 2 }, { 9, 0, 7, 7, 2 }, { 0, 9, 7, 7, 2 }, { 9, 9, 7, 7, 2 } },
	towers = { { 1, 8, 4, 8, 1 }, { 6, 1, 4, 15, 1 }, { 11, 5, 4, 11, 1 } },
	auto = { { 1, 1, 14, 14, 7, 1.6 }, { 5, 5, 6, 6, 3 } },
	strategy = { { 2, 1, 12, 14, 3, 1.6 }, { 5, 4.5, 6, 1.6, 0 }, { 5, 7.5, 6, 1.6, 0 }, { 5, 10.5, 4, 1.6, 0 } },
	match = { { 2, 0, 2, 16, 1 }, { 5, 1, 10, 7, 2 } },
	settings = { { 0, 2, 16, 2, 1 }, { 0, 7, 16, 2, 1 }, { 0, 12, 16, 2, 1 }, { 3, 0.5, 5, 5, 2.5 }, { 9, 5.5, 5, 5, 2.5 }, { 4, 10.5, 5, 5, 2.5 } },
	search = { { 1, 1, 10, 10, 5, 1.6 }, { 9.5, 11.5, 6, 2, 1, nil, 45 } },
	min = { { 3, 7, 10, 2, 1 } },
	zoom = { { 3, 3, 10, 10, 2, 1.6 } },
	close = { { 2, 7, 12, 2, 1, nil, 45 }, { 2, 7, 12, 2, 1, nil, -45 } },
	x = { { 2, 7, 12, 2, 1, nil, 45 }, { 2, 7, 12, 2, 1, nil, -45 } },   -- the drawn one, next to the other drawn window buttons
	layout = { { 1, 1, 14, 14, 3, 1.6 }, { 1, 5, 14, 1.6, 0 }, { 6, 5, 1.6, 10, 0 } },
	check = { { 1.5, 8, 6, 2, 1, nil, 45 }, { 4.75, 6.6, 10.3, 2, 1, nil, -45 } },
	info = { { 1, 1, 14, 14, 7, 1.6 }, { 7, 4.2, 2, 2, 1 }, { 7, 7.2, 2, 5, 1 } },
	alert = { { 1, 1, 14, 14, 7, 1.6 }, { 7, 3.8, 2, 5.2, 1 }, { 7, 10.4, 2, 2, 1 } },
	exit = { { 1, 1, 9, 14, 2, 1.6 }, { 7, 7, 8, 2, 1 }, { 10.6, 5.2, 5, 2, 1, nil, 45 }, { 10.6, 8.8, 5, 2, 1, nil, -45 } },
	clock = { { 1, 1, 14, 14, 7, 1.6 }, { 7.2, 4, 1.6, 4.8, 0.8 }, { 7.2, 7.2, 4.4, 1.6, 0.8 } },
	coin = { { 1, 1, 14, 14, 7, 1.6 }, { 7.2, 3.8, 1.6, 8.4, 0.8 }, { 5, 5.4, 6, 1.6, 0.8 }, { 5, 9, 6, 1.6, 0.8 } },
	look = { { 1, 1, 14, 14, 7, 1.6 }, { 4.2, 5, 2.6, 2.6, 1.3 }, { 9.2, 5, 2.6, 2.6, 1.3 }, { 6.7, 9.4, 2.6, 2.6, 1.3 } },
	keys = { { 1, 3, 14, 10, 3, 1.6 }, { 4, 6, 1.8, 1.8, 0.9 }, { 7.1, 6, 1.8, 1.8, 0.9 }, { 10.2, 6, 1.8, 1.8, 0.9 }, { 5, 9.4, 6, 1.6, 0.8 } },
	power = { { 2, 2.6, 12, 12, 6, 1.6 }, { 7.1, 0.4, 1.8, 7, 0.9 } },
}
App.IconWaits = {}
-- cb(sheet) once the sheet is there (now, if it already is)
function App.OnIcons(cb)
	if App.IconSheet then pcall(cb, App.IconSheet) return end
	if App.IconsCan and App.IconsCan() then table.insert(App.IconWaits, cb) end
end
-- a 16 x 16 icon. Returns set(colour)
local function Icon(kind, parent, pos, z)
	local box = Frame({ Parent = parent, Name = "Icon", Size = UDim2.fromOffset(16, 16), Position = pos or UDim2.new(), ZIndex = z or 1 })
	local color, idx, img, parts = T.Sub, App.ICON_INDEX[kind], nil, {}
	if idx then
		local cell = App.ICON_CELL
		img = New("ImageLabel", {
			Parent = box, Name = "Sheet", BackgroundTransparency = 1, BorderSizePixel = 0, AnchorPoint = HALF, Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromScale(1.25, 1.25),
			Image = App.IconSheet or "", ImageColor3 = color, ZIndex = box.ZIndex, ScaleType = Enum.ScaleType.Stretch,
			ImageRectOffset = Vector2.new((idx % App.ICON_COLS) * cell, math.floor(idx / App.ICON_COLS) * cell), ImageRectSize = Vector2.new(cell, cell),
		})
	end
	if not (img and App.IconSheet) then
		for _, p in ipairs(App.ICONS[kind] or App.ICONS.info) do
			local f = Frame({ Parent = box, BackgroundColor3 = color, Position = UDim2.fromOffset(p[1], p[2]), Size = UDim2.fromOffset(p[3], p[4]), Rotation = p[7] or 0 })
			if p[5] > 0 then Round(f, p[5]) end
			if p[6] then
				f.BackgroundTransparency = 1
				local st = Stroke(f, 0, color)
				st.Thickness = p[6]
				table.insert(parts, { f, st, "Color" })
			else
				table.insert(parts, { f, f, "BackgroundColor3" })
			end
		end
	end
	if img and not App.IconSheet then
		App.OnIcons(function(id)
			if not img.Parent then return end
			img.Image = id
			for _, p in ipairs(parts) do p[1]:Destroy() end
			parts = {}
		end)
	end
	return function(c)
		color = c
		if img then img.ImageColor3 = c end
		for _, p in ipairs(parts) do p[2][p[3]] = c end
	end
end
local function Picture(parent, name, size, props, dim) return (App.TowerIcon(parent, name, size, props, dim)) end
local function Face(parent, size, pos, userId)
	return Round(New("ImageLabel", {
		Parent = parent, BackgroundColor3 = T.Raised, BorderSizePixel = 0, Position = pos or UDim2.new(), Size = UDim2.fromOffset(size, size),
		Image = "rbxthumb://type=AvatarHeadShot&id=" .. tostring(userId or LP.UserId) .. "&w=150&h=150",
	}), "full")
end
-- a slow spinning accent outline
local function Ring(o, thick)
	local st = Stroke(o, 0, T.White)
	st.Thickness = thick
	table.insert(FX.Spin, { Shade(st, "Hub"), 80 })
	return st
end
-- Eleven's mark: a dark gem with two bars and the spinning outline
local function Logo(parent, size, pos, order)
	local f = Round(Frame({ Parent = parent, Name = "Gem", BackgroundColor3 = T.White, Position = pos or UDim2.new(), Size = UDim2.fromOffset(size, size), LayoutOrder = order or 0 }), math.floor(size * 0.3))
	New("UIGradient", { Parent = f, Color = ColorSequence.new(rgb(28, 23, 40), rgb(13, 10, 20)), Rotation = 150 })
	for i = 0, 1 do
		local bar = Round(Frame({ Parent = f, BackgroundColor3 = T.White, Position = UDim2.fromScale(0.3 + i * 0.25, 0.27), Size = UDim2.fromScale(0.15, 0.46) }), math.max(1, math.floor(size * 0.05)))
		New("UIGradient", { Parent = bar, Color = ColorSequence.new(rgb(252, 251, 255), rgb(203, 189, 236)), Rotation = 90 })
	end
	Ring(f, math.max(1, math.floor(size / 20 + 0.5)))
	return f
end
-- ELEVEN in white, TDX in the accent
local function Wordmark(parent, size, props)
	props.Parent, props.AutomaticSize = parent, Enum.AutomaticSize.X
	local f = Frame(props)
	Line(f, math.floor(size * 0.35))
	for i, word in ipairs({ "ELEVEN", "TDX" }) do
		local l = Label({ Parent = f, Text = word, Font = T.Wide, TextSize = size, TextColor3 = i == 1 and T.Text or T.White, Size = UDim2.new(0, 0, 1, 0), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = i })
		if i == 2 then Shade(l, "Hub", 90) end
	end
	return f
end
-- a soft colour drifting through a title
local function Flow(label, phase)
	local key = ColorSequenceKeypoint.new
	local seq = ColorSequence.new({ key(0, T.Text), key(0.35, rgb(210, 196, 255)), key(0.5, rgb(178, 205, 255)), key(0.65, rgb(214, 190, 250)), key(1, T.Text) })
	label.TextColor3 = T.White
	table.insert(FX.Flow, { New("UIGradient", { Parent = label, Color = seq, Rotation = 8 }), phase or 0 })
end
-- buttons dip a little while they're held
local function Press(b, to)
	local sc = New("UIScale", { Parent = b, Name = "Press" })
	b.MouseButton1Down:Connect(function() Tween(sc, M.Press, { Scale = to or 0.97 }) end)
	b.MouseButton1Up:Connect(function() Tween(sc, M.Fast, { Scale = 1 }) end)
	b.MouseLeave:Connect(function() Tween(sc, M.Fast, { Scale = 1 }) end)
end
-- the highlight behind a picked page or tab
local function Mark(parent, r)
	local m = Round(Frame({ Parent = parent, Name = "Mark", BackgroundColor3 = T.Accent, Visible = false }), r)
	New("UIGradient", { Parent = m, Transparency = NumberSequence.new(0.74, 0.96) })
	local st = Stroke(m, 0.68, T.Accent)
	Paint(m, function() m.BackgroundColor3, st.Color = T.Accent, T.Accent end)
	return m
end
-- makes a highlight glide to whichever button is picked: add(button), pick(button). high = the host's height
local function Glide(host, high, mark, how)
	local cur, tw
	local function place(b, anim)
		local k = host.AbsoluteSize.Y / high
		if not b or b.AbsoluteSize.X <= 0 or k <= 0 then return end
		local pos = UDim2.new(0, (b.AbsolutePosition.X - host.AbsolutePosition.X) / k, mark.Position.Y.Scale, mark.Position.Y.Offset)
		local size = UDim2.new(0, b.AbsoluteSize.X / k, mark.Size.Y.Scale, mark.Size.Y.Offset)
		if tw then tw:Cancel() tw = nil end
		if anim and mark.Visible then tw = Tween(mark, how, { Position = pos, Size = size }) else mark.Position, mark.Size = pos, size end
		mark.Visible = true
	end
	local function add(b)
		for _, prop in ipairs({ "AbsoluteSize", "AbsolutePosition" }) do
			b:GetPropertyChangedSignal(prop):Connect(function() if cur == b then place(b) end end)
		end
	end
	return add, function(b) cur = b place(b, true) end
end
-- press and move: begin() returns what to do with the distance moved since, and (if you like) what to do at the end.
-- over: wins from whatever is under it (a corner dot on a box)
local function Pressed(i) return i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch end
local function Draggable(handle, begin, over)
	handle.InputBegan:Connect(function(i)
		if not Pressed(i) or (App.Drag and not over) then return end
		local move, done = begin()
		App.Drag = { From = Vector2.new(i.Position.X, i.Position.Y), Move = move, Done = done }
	end)
end
On(S.UserInputService.InputChanged, function(i)
	local d = App.Drag
	if d and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
		U.Safe("drag", d.Move, Vector2.new(i.Position.X, i.Position.Y) - d.From)
	end
end)
On(S.UserInputService.InputEnded, function(i)
	local d = App.Drag
	if d and Pressed(i) then
		App.Drag = nil
		if d.Done then U.Safe("drag", d.Done) end
	end
end)
-- copy a code, or put it in a box when the executor can't copy
function App.CopyOr(code, box, what)
	local f = (typeof(setclipboard) == "function" and setclipboard) or (typeof(toclipboard) == "function" and toclipboard)
	if f and pcall(f, code) then
		App.Flash("Code for " .. what .. " copied", T.Good)
	elseif box then
		box.Text = code
		App.Flash("Your executor can't copy: the code is in the box, select it and press Ctrl+C", T.Warn)
	end
end

--// ----------------------------------------------------------
--// TOWER PICTURES  (towers/<name>.png on GitHub, downloaded once into the executor's workspace)
--// ----------------------------------------------------------
App.IMG_BASE = "https://raw.githubusercontent.com/ElevenSoul/ElevenTDX/main/towers/"
App.IMG_DIR = "Eleven/towers1"   -- bump the number when the pictures change, so everyone downloads them again
App.IMG_KEYS = {}
for _, k in ipairs(string.split([[
aaturret,armoredfactory,artillery,aviator,barracks,behemothfactory,bubbleblower,chickenhouse,
combatdrone,combatmedic,commander,commando,cryoblaster,cryohelicopter,cryomortar,cryoranger,edj,
farm,flametrooper,goldenjuggernaut,goldenminelayer,goldenmobster,goldenranger,goldenwarship,googunner,
grenadier,helicopter,icebreaker,jettrooper,john,juggernaut,lasergunner,machinegunner,medic,
minelayer,missiletrooper,mlrs,mobster,noobtuber,oilderrick,operator,patrolboat,phaser,psychoslayer,
railgunner,ranger,refractor,relic,scarecrow,scout,scouthelicopter,sentry,shieldtower,shocktrooper,
shotgunner,slammerbase,sniper,stinger,toxicnator,trolltower,voidtraitor,warmachinefactory,warship,
xwm,zed
]], ",")) do
	k = string.gsub(k, "%s", "")
	if k ~= "" then App.IMG_KEYS[k] = true end
end
App.Img = { Cache = {}, Wait = {}, Pending = {}, Busy = 0, Got = 0, Failed = 0 }
-- "Cryo Blaster" -> "cryoblaster"; "Slammer" -> "slammerbase", "Shield Tower" -> "shieldtower", "XWM Turret" -> "xwm",
-- a shortened name like "Cryo Heli" -> "cryohelicopter" (only when one picture starts with it)
function App.ImgKey(name)
	local k = string.gsub(string.lower(tostring(name or "")), "[^%w]", "")
	if k == "" then return nil end
	if App.IMG_KEYS[k] then return k end
	for _, suf in ipairs({ "tower", "base", "factory", "turret" }) do
		if App.IMG_KEYS[k .. suf] then return k .. suf end
		if #k > #suf and string.sub(k, -#suf) == suf and App.IMG_KEYS[string.sub(k, 1, -#suf - 1)] then return string.sub(k, 1, -#suf - 1) end
	end
	if #k >= 4 then
		local hit
		for key in pairs(App.IMG_KEYS) do
			if string.sub(key, 1, #k) == k then
				if hit then return nil end
				hit = key
			end
		end
		return hit
	end
	return nil
end
function App.AssetFn()
	if typeof(getcustomasset) == "function" then return getcustomasset end
	local f = G.getsynasset
	return typeof(f) == "function" and f or nil
end
-- the icon sheet travels inside this script (base64), so it never has to be downloaded
-- ICON SHEET BEGIN (written by icons/embed.py from icons/sheet.png, 16288 bytes)
App.ICON_PNG = [[
iVBORw0KGgoAAAANSUhEUgAAAQAAAAEACAYAAABccqhmAAAQAElEQVR4nOydCdxtU/nHn9MkokTKEG4DIeWax7iZ5+mGEC6SFDJrQGT2l6GuKTLPU66Za7go
UzJdLiJepVBEMqTk/H8/+3lz7rGftdfee+199nnP+n4+65737r322msP69lreIb3SSQSGVjeJ5FIZGCJAiASGWCiAIhEeky73Z4OaWmkz0jNRAEQifQQNPrV
8PMC0u1IT+L/VyF9WGoiCoBIpEegoc+Pn2uRpu3YvCbSrlITH5BIJFI7+pW/yNg9j9REzwQAxz342Zh/Il3YarXekEhkcDgK6YvGvv9KTfRkCIDGPzd+7kM6
Del0pLt1WyQy4sG7vh5+dnBk+bvURO09AFz8ovi5BmmWjs0LIv0W+1ZBT+ABaSio3/fxsyXS/B7Zn0e6Hmkv/f8RSKsifaqi48gjSGfiHh4mFYL7MGtHvcg7
9cV5n3McMwd+FkeaHWm2jl/2BNkLfBrpYaTJSL9BWf+UEYjeh9Mzsr0kNdGSGsHFc4KD457pjCyvIW2Mh3+1NAzUfUP8XCL5OV9/vy75KHocGYt7eKlUBO4F
67ZJ1+YLcM6vp+RdCT/bI20k+bhbkgmyE1yCpZ/AvWB7uxNpiYys38Y1nyQ1UNsQABe/NX6uELvxk48wj+ZtGitLMXjc2pKfoseRlaRaVsrahmf4HaQp+PMG
yd/4CRvJfkjPopzTkD4r/c/+kt34SW09gFoEAB7ewfg51fN8zHMqjjlQmsUnpBg8bnrJT9HjyCxSLZ+wtuG5zYf0IP48TvyGSj6MQ5qMcr8rfQrqvix+9vHM
PjIEAC76A0hn488fSn724bFIUVehT8Cz2l2SeYgvSXjYcxyPc0xE+qj0Eajvx/Bzsfi3t9omAStrXLjoGfBzHdLmUhwee42WFWk+R0r1cGh0C96JGaV/OBdp
1hz5a+sBVLIKoLPEHPt90ZGNUm41rcNVSDMZ+TjTfAcnkzAx8rz0DmvClJOW7yh0oI5tyVMgKHkc9SgukP7hISSu8nDGfwjpKaS3kPhFXwZpaUnGyFmqsKOR
btN34q/SYFDHHSXR7stD/woAXPC8+LkR6dOObHwBVsTDe1KP4fLQTUiWLgAFyT36wH8vkX6DX8Dj8ex+48hz+fAfeM5L4ufbkoz9Lbh0zJ7AmB5/GExQN9bx
55ITXE9/zgHggpeXZPnG1fjvR1psuPET/Xsx3WfBMqkwtJRE+gUu482B57t5RuOfCuS9C4krQXMhHYv0LyPrfJL0BOaQhqGqvq6l2OOM7bU1fhJMAOCCvyZJ
t/9jjmxUAFoGD/eF7h26bRktw4JlT9JzNZEXC+YtelyTYfeeRi7n4nldjXQAUq7VCbwTf0LaBX8ujPQPIxv15s+V5jFebJ1+fiSPNvbVNgFIgggAPFhqrV2I
9EFHNi4DruXS+dd9q2lei2l4Lp1xrpO3je2d43eX8OpmYoDjrLmDXHMKFUHb9hU0rSHJmv7teG7vl5zgvXgUPysivWJkWZ5apNIQUJf18bOtsZsajlQqsyYx
X5YaKSUAqNmEdDz+PFzcWoX74iFui5T5YiLP28yLP3/syoZ0pJ67SfBrxa/R3xx5OF49U/OWPa7f+Lwk6sC5wTtxryQTwq8bWf5PGoAOR850ZNkS1/Jn/H7c
2F/rEKDwJCAulF/iX0ki3S1o1cQLzt1FwzE/wTmekORmWl+NHZCHOuWcif+3VIslLP8n+FRlNfeyZ9HjxBa6lal443772CS4KLx8x7kB7W2OT9m9ENW1q1SB
zkJ7Nzy/tWx9Mup3mf7dCAFQqAeAC2Xlfy3uxs+uzmpFGv8weiyHBK87stGyapLWqUosE81edrffzrm9NDrj/roUg/V6UMpxApK1EnSw6tv3Cmq8Wqq+jyPt
1PF/a9m72T0A3GDOzHLJ7nOObPyiccluipQEZdyIc3JykDPKljIF149pTcilxT9KNVi9kENx3tvqXorSL/Ghxu6qtSe3kWTIkuc8byL9APfpL1ICDhFx7bvh
zytTdnNVgCq3v5aaUaOnvY3dXMVYH3V/s2Ob1ROagUubkh9+oO7FOV7Lc1AuAWCY8nbzmCSN/88SCJoI49xcJqR+wReMbBRI91RoUmxZpHFcy6Wo5euyWlNF
q1v13GlUWg9c5wWoAz8CNI/mTD9ntYcch7DHMDmU0xeUQ795N+PPr6bsHiU1CwDUhXYQZzmy7JbyMbQEwKaaitblVJ1D88K7u4SCV5dkzO/S0roFaV1U4BWp
ANUBZ09gaUe217UON0rYc7MX4lrLZhevciHQ0fhdbqOWRD3ulhEM7gOvv3sowK/fvGV7GQXqQn8I1irEZajPBinH/AI/20k1/BDnPNQno1cXTs1zqa7ravxU
6Vy5qsZPtOwx4h7j0mjkutAmxTg3vbauK8l1psEXcoJUiI5vLxe78bNu6470xk9wjRS49D/wiG6i3ckaPWj8dOBpNf4/IVnvYVFLTx/W8M2YKQBymPJ+ADf/
LakYne3PqgvH6zQpPkDCnpv+DLiGa13nEhVrKi4n9jIa67Sh1nEg4FAEaYFWwupIt0mN4FkvIolvP4tNUSdrXf9ZqY57fDM6GxLHE1LMlLcp7IdrOFkC4iEE
5pTqmM3YPnCNv9eoU9uLHFl+nKH+fI5Uw6uSQyfCnATEBe4pdveln/gmruVhPIxjJBBsaCiT7sE2Sdld5bKgNfS5JDb+2uEY3vJSxFWhnziOfUexSXuLW0my
euG7ovIpzW8xDmV79y5cqwAby8iBLqmCCQDFWhasch36fTm3RyoADZeOYS3FLXb5vVygUbEJP3eJJzgvVe1d8zsnosxcfitdL86Qsf0paS5DxvanJRIJgLqv
P8GRZbMKdUI43zDa2EePyrnVxF0CgGP/btfM9OW/pDQX1q3bpJgrB76+2CIRE/0CU5XXcmw7Ho3/GqkANTDa0djNpe9uRSMvTAGgyyy05Jokyfo+u9A05f2b
NBT1DkMdgZ9JUmcqi6zQ6XsgEikBjd5GO/bv2M7HFKS9s06qvY4zHFm2wzv+hBTAqQmIQvnF/6r0Eagz1S6/J5FIQNRLUeignfSafBjKfjzDiIlu3yxHqKeW
sbeJk0eRiB9V+p8w4zhAONDRqjXsphJUKVfpMTpwJOJH0bgQPkyTtrGdRNJyCZ6vaY+3MJX3AHARKyDReePr/kOjd/LymOVlhMIJJaTRSAu2E98KfQHq+mmk
i5D+ivQQ0lgZDMZLdQx1b+B9xs/ZjmO2DmFtW3VgEDpGoH48G/K0OQ6dVo+Z0B5BMQFwLdOyS4f0B0lMRDnHwmCYFHhPIP0f80hDaSfebuiZhz4ZaRFKb81n
YftnZISjY3Ra2VURxn4oZRvjL1o+Ls5DfU6XAFQ9BKDe+sekODSZpBnwzdLnoJFwMpXh0NNcn1MQ05x5D6SNkHeLuvXaPaFzlm5TcAosumbzNkDJQoUgowu5
4kgyD+8pLQLPxf0q6qTEG5yDqvGnSkFwXQwMmjaeH+rKd4gkfg3S4Oqct7lvFlULgBDjpirHXrXQTkyJaZ7soyVIAcHhz1daOVxp18QfjO2rt5OYDaVNsNuJ
sw82gDzDopNw3Hdx/hOl2Ywytg8N/4HroPPT7xv5aAi3fii/CiSuAlQMHigjHp8n+VSEmfccPbYx4MWjbsVkY/cRUpJ24t+Rhix550T4Hv9MGozO86T5U3wL
9/UZzcP9XPKz3pVdQ4z7O4kCoHoY2GIuyQ97AnXE2suLpY22CF7gMnEgyUJS/J3kpOpM0lwsw6F3XNi1E18PDCBq9Xh/hcYf3At2rwTARa0uJLn4EQUeKodY
2ziyUPK7XKfRkrFRQhqPit6IrjR2H9dOwmEVpZRPfNSt1qAaORllbB/SX8ZNWM6RZ0upgNgDqBbOjlvdOboPmxOJyz3WBBoFSJX+BYpirU1zwpfzF6OlGLR0
K6TS2gdYcS+fwv3ihN9+xn76euC4/1WpgCgAqsXq9k3unOXH3/Rz+HjOMnpGKwnQao252Q2/sUhPAOXSsy0nTGlLT6Mazjmwx9FY+5McjDK2s2Gz92u1xT0q
cnL7DlEAVIu1BPpoyjbrITd1FYQz1bca+ygEGMTjwLx6HDQ2Q6I3HWrB0a6ex+eKKdhQLF2Jb4nt7v4K3IdjpUKiAIgUQpei6Cn6TiML1/Bphv0HLtHpfIgX
yLt4O/GaSyvOhWVkYAkAS/GL80NbSMVEW4BIYSgE2klQTgYstZyh8utNNVpqOT4kiQELf+nAgso7H5JkfDxKE1cCvigjj1E58g77ePyHVEwUAJFScHIKDXtl
Scbrizqy8ku3uBQMDtrPqA5AnmHMPrivv5UaCCoAcKGTujZZFz0mJe8CRt792YWUSGNhOKp2EhqL/uhWkmo5SPrPw9PncuS9EffzcKmJogKAKqFpF7WC+DFL
jrwLeOZ7XCI9g91VHQ4wAOZhks/4ywcOGehv70Gcp98EwCjPfIwqtYnUSNFJwPuledwrkZ6CxtlG4vIglwB/ivSilIf2ENuj3AXZ+HVbWrkhzlUVPtaSdPlO
+/5ar6NoD4D62ox31pRVBN68o6QZXIgvVFYeWvz5xg+40D9rM1AfjLRs3AN1p5ITQ3jRb4CvbcOQJJaTZ6GsNC/UN8h7v5QTpbmM8shzQC+MvwoJAPozbydh
t4KG3irBPoMQD68fUS+51+B92V6SuI408+UsP2f+qSVJz9Ps3lMDkPoRT3gEWKX7ayoNcchB4c+4gHtJcxmVsf/XWYFEqqLwJCArjIdKyzCG3ppZegM1xLaN
UXGaj7quulZT2bIoIMoaHtXJ3I597PJ7BRKpglKrAHgQDBf+KwgCWrtRp/1DRlZu5ziIAROyDD7oBIRmkez6/dvIw+3P4Px/lN7xgjSHJtUl8l6sOQCO7TZu
VRxS3kWQZUBtiL1sjL2AY85vSzO4XiJNxlLnPgRt5ybpIVEVuCDqI4768I9I7+C5v4+6XCaRJpP2jjCAaM+XM6sMZBmJROR/br7oQ2FYN4LL6Cs1wX9BFACR
SA1ACNA46stIr6HhT5aGEAVAJDLAxDmASGSAiQIgEhlgogCIRAaYKAAikQEmCoBIZICJAiASGWCiAIhEBpgoACKRASY6BY3UQrvdpkUcPf7O1pXIs13p/lar
NSQNRV2cM1TXqrqJxlhnos5vSZ8RNQEjlYGGQtXXDTQtlO9ouQ+J5uaXomE9LA0C10Wfh3t3bT4c9fy+9BlRAESCgwayM36Y8njDdUFvQceggR0nDQDXNyTv
dfLxNOo3SvqMoAJAvbV+A2leCS9c6DyBMenOxo0+SHqMGncwBNbHJQkB9qYkcd7eSajjSxIQnI/nmb4jfVgS5yo8z99xvtelh6B+H5QkEvKPpLqApk9L4hb8
9F52t3Gt9G40jfQemhmfUcaNeLBGiptCt0YXSj3Qi8pFUgMac56RWxn0gq7P2BBn9Tz8MaS7kO5g8g3yqNF1l9a0BNIXxA96lqFAoKs0mpwyxl6pkNs+IxCd
1wAAEABJREFUoL5s8FdJ4u+vDjg8WA/X9ifpATkcutbFWPVPkZuQAuBE/Gwv9XASLrgWbzy4LjbaL0sY/oJ0NNLx3V9snIdf9R0l6TrPJmG4D+dZRCoE9WZ8
wPPFDoRaFQybxRf/RqmZBgqAE3AfviMFiKsADvCcl5NwjZ/MLolL9X1R9vH4PVQSIfwDJD7AXJF0PVgY51kKL8edUgHGZJgLOm9lb+hleXf4QtirmlF/2etZ
26MsCpwbUIeDm+BZp8f8RwoSUgBQEtfVA6hL6vt29fPyUUnciW0miS7Gp6U6ZpfA6LCIM/TLe2RnzMAzJJnN9wp2qfMd6yNtJdkRpH6E/BQaXws979JH/FIK
EkwRSMfk+0oy7q2ii9TWsveta/wv1StKDXtTrpL3S0B0DZzurbIaP3sd7H2MQTqtlSPSLRuyHjMG/2Uv7J6MQ+hy6wrUbRAV247viJiUm7gM6MBjYpPuuF/U
X/p7m1HTTFIN9CE33H1+QxJvszOL7XWWbIQX5GIJBO4JI/aMc2ThBOR2OOcECQjO+zX8cNjkirJ7Ks67rVSMNQeAcwdvTzjVJyWJxTl9ym5O+n6ewVmlIHEO
wE33g+byDxv8RbjpuzoPbLep+LIs0lKSaIx9SvLBh0sNM46Zb8+S8jjfMZIEmAje5e84x27ibvycnV8LdX1WAkMhhvMzdBZXGxY2sm3DSVuNTzhSYOCd6Y19
u5Zp/CQKADfdEp1r73OIRyPTJT8mfrVEY+Tx6zQ241AOb07B8Xl9/c8m1Tb+lSWZwLRgvbdAvd+UiqBg0fH+BUjrGdmORp4HkXeS9Dm4Dr4r6xq7J+Eaz5eS
9GzMhItbHOlsTYtKM2nl3G4X1Gpdg8RurCsMFLvrGxdo/MR6lqW7pXg+VHq5wHGOK7XelTX+YXgOJE4QXm5kYR3P0zr3Lag/A6lamo+8z1tLAHoiAHBxrDyD
eW6u6R5s21IGANd4vORYvZ1zex7Y9bfmNTg06UVsO0YHtsLUc/VmR+lvGF7dGjYeGMpYqnYBgIa+haQvW5yu+5pElY0qNJXUSVWerbV+zlOsqoE/a0XPyWGV
Nd/wA61734F6Lyn2kjpXwg6TQNQqAHBhHAOfKendUm47E3m2keYQbAhQA1UNAdj4LS0/zvY/Lz1Cg2p+19jN1ZHdpD/5sWPfOFz3fyUQtQkA/bqf7JH1lAb2
BAYZq4FxZeJKKQB1CZAWQfqWpkVUvyA3GqHa0hPYQfqTrxrbLw+t1VmLAMDD3U7sL383wz2BytdzI26oRizJlzSN3GNslPcVpNsksZj8HdJJmvj3q9yHtJjk
Zxdj++wULtJ//NbYvgquZw4JSOUCABX+Jn5+Ifk5OfYEes46xva78SW6TzzhjDYSGzrVgqnZlzZDP43uuwt5j9JZcC9QF+oHWPVZR/qP04ztVDbz6UV7U6kA
wENkF8xVYepuW+aqwz2Bfu3GjQSsxvMr8QTPj0pQ9OjzLfHrAfKdpJLVw3qsL1ad1pU+g2rQkiiApbGGakUGoTIBoN3+4x1Z2Pi/Iom2nMuI43jtRURqBPec
S2mWff854g8ndeeW/Mytx/pi2cNzfiGUeXWdjEOyJvt+nqeH5KISAeDR7afu/HL09YY0RZKun0sInByFQO0sZWyf4uuIA8/s65Ks1xdlEy0jE/UbOGTs7rt5
AFwPvV8daeymcD5EAhBcAOCBcdbY1e1n419WG/47dAiBFxzHRSFQL5bRTZZlXie7SHnyOH6xus0uA6Imsz/SM8a+ndAeviglCSoAtPGPd2QZbvy/796hQmBZ
iUKgKViN5q/iAZ4T7SbyegJOY0ktywerbi5rycaiyk7WahjnU86QkgQzBirT+IfhPpRDIcBZXeuhUQhM0xQPsSOYUgJAkiGEb8N18WEta5JHXqtutfQA8F5O
knpZFOfcEW1hvBQkiADwaPzUFlve1fiH8RQC42mSHYVApVj33lcAjJFw9IUAkGzvRVVwCNrCRUU1MksPAXBy+rJzNX6qa67g0/iH0bz0OON62cbHJcJKsdxu
+6oWh/j65y3rbWN7E203QkE/kt+TgpQSAGrG6/oKswGz8T8mOcEx9HlOifqiIxuXCOtyRT1oPGds9/WTGFJl1bcsq27PychmSSlI2R7Aio59bPzLWV9+H38A
OPZRSSYGXT2BlSRSBVaX0tezUUgBcL9nPmu9f6QLgNukIGUFwGRjO000l0EDfjxtZx5/ANp7oBB4LmcdIuUo1QNQS70QloLPa1k+DGIPYKKUMA8uNQmIB3Mt
Gi61wjbv2PxHJHqCfSrtmAx/AG0cd1bKeZ6gIQn+vFmm9qJ7Ri8CQwwIVuPNo1TDF/NoKUeel9syJAruo9Dgq1Ivr+P9v1tKUHoVABX4hlp4UW+c2lgM1PBK
Wl618DvFKkoS3f8P4vhTU85DIcAgHfSnP78kppFWWZHy0EKPk2fdk37z4jmM8vFIgzzHIC+DfBQdpk1gGT4ZcZ4F8DMqZRfVaQu7zc5DP/ohDLIMiAsfNus0
yekP4D9GT4Dqwnki0UQKQiGO58Bx/NIpuzdEOkr8YLBYWurlDbIyJG4PxN1Yhku/sT5IkegPIOLmKmO7t4mtjt/ZY8sTvYbWcAvnDGxq1ekqiZhEfwARF1cb
21fQuAdesCEj8T2gaa5rRYfBU9dE3m3yNH5dCl7W2H21REwqjQugijpZJsH84s+Ysm+4JzA9XoYTJFI7dPqB+89IP92adHw2HPItJTlAeVeoR5tRSPNoIlwt
egLpKeR5S/Jj9S7+gvIekohJZQIghz8ATjT9WpLIsGkcr3MCccKvNxyLdFDKdhrpbIrncp7kQBv4E5qukZLo8vHixu5jJeIk+gOIZEGb9D8b+6iOPaf0CJz7
M/ixwoBxOOE7UTmwBO8BFLEKpBDAcRQC9BnnsgKUmnsClg75UqjLmpIEy2DPhW6zGa3l1Y7EaLhTciixpFcg8cyzgJ5j+o5E/XiOkyk4GTR0yZzX4AUj8aAO
+0i6nzpe/1X0Y498b0iNqEcc9iAsl+V7FRxODBRB/du3S5oE4/h5xW0FSLarSwi0s6MD+0DFqDs0XUvNRio8pWVkdFnsmg9/ri7J8htT2S9s6ejA1M+SZC19
QSPLpThHVszDoKBOnNxbw9h9H+pTmRcg1/OTPiP6A3AT4oHOpYmusfjumL70sY9LVmtIWMFcuqxELrU3lcQbUJpH3w2xn4Ky0uCgpJ3E/KOOiNX42RPxciMW
CTQH4OkPwNn4h9E8WZ6Bxus5q+ZtCQsbo2sNfU0J3CuTQKawOpvuCkjJ3tIdeC6V2d6rc887xB2LcNNWDtPzQSf6A3DzovQ/wRqDzvi7JtYWRro/hK+6blDm
aEmsAhd2ZDscdZwgEW9KfW3UjNflJJIN+CtFJbKOh7lEOLMj25dRfiUWgTg/J5joAXcG6U+oBrucBETnAyZJIqAt/oN0LtIRrQ7nrwXPRyUfqn9zCOUastIo
bBUOV6RiRtIcQFkBsCd+jjB2D/sDeFxKgHN8AT+3In3SyLKrr8FIwfOPwc8Bkqw18369mJI4XGHUlhk1cXZ8tKQrOBWBM/33y7uBVJg41uU8ycyahv+eXY+h
6vVh6lglKLgnXPngXMYyHtnZMM9Hotuqf3jkHy6fk4qbiZ+FHeeM1s6pOlyYKAAU3AfOVqcpc9D8kl/+P0gAcJ7PS+L0IM2gZOWmmgSrhRq15ThhlTeaCyfV
rkW6Qx2jNA5cH5cGx+U45ApJxvDDQozLlxyGDgtONnwKlbX8i5TTqDosNRIFQAf06CM5/AGUOA+FQJo/gHHSB+hwgrYNB4rdM2CD2BfpLFzXP6UPwHXtLkkv
sNZQ85KY+e6J+1TW30BuogDoAvdje/HwBxDgPPxC9LU/AFXseUDeO6ThSsmXcE1/kz4D10R7/8skUVCqA75fG/aq5xcFQKQUKgTYHR72hUjnG+uU1RrsJbpE
x8k6fgxCegTuhPMeJyId2ktBGQVAJAh4jzhZ+F/fybF+QAXBXpIIgmklDK9L0vAPa0IPKQqASCQD1dVfGWk1SVSbPyP5eFKSSdDrkG5E23pNGgKujROY3TYI
/0AdQ6361EYUAJFa0BUR2nqwh8Ah0OzyrhtvrhrReu85/fvRpq58EFwLFaK61Y3PR503lT4jCoBIJCc6h8OVj1V10/WSWB/23RxOFACRyABT99ptJBJpEFEA
RCIDTBQAkcgAEwVAJDLARAEQiQwwUQBEIgNMFACRyAATBUAkMsBEAVAx7XZ7G6TJ7fw8iLS1RCIVEjUBKwQNeH38/ErKwWCZpUNoRSJpxB5Atawr5dlQIpGK
iAKgJHT1hXQ40oSULvsXpDzzd51vaz0Xz1mXB57ICCUOAUqABjgKPzfJ1LbudHo5Ft32Z7H/Gfw9h5TjGZQ1pzrauFSmDsnNCLt0ivq0RCIF6IkAwMtM/+6z
yrtefmkD/hxe5P9Kn4BrmFsSd9RpDZxea+jH/iYJw4pIFyClRd1h5N5loxCIFKE2AYAG81FJ/LxzYoxOJLuDPDCSKxsMfchf2CQPMN3gWj4rSSTjT0t+/opr
+5RRLh2DflLyw57G8qE9MUdGPpXPAeClfh/St/AnA4ScIImLqLQIL9xGBwunIj2hy2eNG6Jo42egkiKNn7i+1H+SYrAut2rdIhFvKhUAOm5lN/kkyfdl49Dg
l0g3q/eVRqCxCdj4y4zr/+jYNyTFiUIgkpvKBABexCXww7hwS0lxVkCiEs3i0mO08Vtj/jy4BMAzUg7W7bYoBCK+VCIA8ALya8RY9yG8pDLm3VXam+gJHV9+
Vy/mdkkCVmRxv2PffZLNK3ouCzrbZE/gczKA4LpnQdof6QqkE5GCBkftOteMSEfosuw4qYmOpeDDNFhOYYKPsdUd9N1IC2RllaSHQHzCST+ItDQmul6XGmm7
4xIOszfqdYTmvVy61u47oDvpT1sTnDieUYg5D/Ax4/iHkNZnzEXkZYSkQ8UmWHxGnIv+/fk8Hy07OYuyKETZU3kAZb0tAUHZ75fkPel+9/je3CkBwbm4MsMA
rJ09QkZH2h7n+qtUAIUbfuiReKWOzXxfNsU5fyMFqKIHwOgwrsbPdXKGlp4WlV6QSZIAEowCe7fjuC8j7Sb1w5UJV+Pfg42ff+CX6/IcrlyQku8upEVcDUjj
ATJa0G9Tdp+DtORwg8bvYZKESbNgj6l06Kx2EvuPUYkZBv5l/P9SfRHzljMNEv38c6XjXqQX8f99Ak/08t6nvXtfl/BsJe8dDnKF63ipDk6ir9S1bU7JF6B1
KoL2APRLwXXptG4Jv/iMGHOUJfm5YoCfPZAOl3QYintOHP+G1ADqswt+XMEnd0ddjjKO3UCSl+RNpJOQL5dOQDuJt8foOlwdORfHX2zk4/36P0dRO+HY8VIA
lM3hBL8w3R8KNuKxeb46KGsn/PwsZRcDf2yGsv4uJdFu+Gkpuyag/PUlIDgXhfRixu5LcL680ceDoS8AABAASURBVKCzzsfnP9bYfSfOt7QUIHQPgGGdrTHJ
Eajkka5uH/fp19R6oWeWJNR2Xbhi0+9iNX6Cfb/iS4e0Sd7Gr8czGs7GSBtajV/zHSnuntEYKc5oSX9HqMdwi/YOfFnY2M5l4QdQ1mJSHmt4+KaE5zrHvrHa
YIOQ0fiz6uIktABYzdjOcdl+4s8+SI8Y+1aR+jjbsW+/Xk5MDqN12MeRxXUNWbhsDTjePlIno2aQbFx5OGl8O8rZWfqH/SUZyliM1eHS+6UgOPZDSAw64mr8
nJw+SAoSWgCMNrafgC/Vv8UTzXuCsfvLUhOox0Viz8wzsGdZU98QMMrwTMa++3ANl0m10OKRX/AvSTk+iHSsCpSPSMPBfaXmKueyXCsyHAZeVEQIsPHj50px
f/AmSmIu/pYUJLQAsCbLHpT8WMtldX9110OyovcuiQflPemDvHMhfY9dOqSHkV7R9LBu2xlpzhzlnSzvhhjvhmPqtaQeaAx1N+rzTSkPBcp9KGt+aTg6oUvt
VR8h8CHxJEfjX7vsqkxoAWDNDrvWvi0eMLZ/SmoEN5iTYBs5suyAB7awqww1GT4Of3IG/xhJunScrZ5B0wK67VjmQd5js7rV2M+G72pwnHt4Vurjw0gno17n
6GRwGeZB+h3K2UwaTocQmOjIRiFwpY8QyNn4vXvVFqEFgDUJU+SrbTX0f0nF4CFsj0Tlo0eQuDR3fcYhmzvKYq+Is+XfkXQbiG7YFeZY+I62Ww16K3EzkXXX
a+C1bCv1wEbLxjuPlINChMKEQmUaaTAqBNYWtxBgg3YKgbobPwktAJ43to+W/Fhf1Uq/angIe+LnRKQ1keYT90TYMC8ZZbFHRAUUH0WnbnjMHao4k8bfJBvW
ndfAazmFww/JR1FFHXbfKQQ6J6+Kmnqzl3Nn09WbtUEWFgK9aPwktACwxvpFZnd3MrY/INXybcnPe5Zh8ED5JecDnVuKMwppgjGJVGTpZwfJh6UncqEkPRrX
i8ghzMU6nGHPx3rXxkmiPemCH5D7UU4IF2uVUVQI9Krxk9ACwLrw5XGR24knyMtGaOlwZ3XHy5LXHv93eCj3pGynlt4SUh4aU+3ZvRHnpNZk3rmV2SUQOD9X
aVi3P2dkpfDnEMiaF3gNZXGilQpNrtlsChQKwyPbJZbWqiavEOhl4yd1CQBydNvDqq+dWBEe6chSWOnBkzwvFxVMvtG9UbvtP3AcxwdOxZePa+Lf1zry/whl
zpyyfZy4v8Ld5G04Ldd2vJBcIuWy7C3ihs901YyyfiqJ9WfW0IbKR7e2G2Qm3k0OIXCVpp40fhJUAKhbqiuN3Vzb5Zj2EGMM9GFaVkmypGKtA1PF8jmplrax
nS8mv/Rcd+fXj0OUuVCfR1PyctXA+uIdjmPWQWLP4WVN/Jsajj81juFY/j2qpTiGwyEOMTi2P1Hrdo/Yjci6tsKoCi8NYw7LKD9zBhxl8dlToNydkXUZJMZN
WEEaiqcQWFmTRaWNn1RhDcjJGmrxuR44TVppqELpx7Eyvw6Ugq4JN35t58PNGJIKQf05oztdyq7pfG0QUAb9+K+esutmlLGi4zg+Dw5x0l6KK3Cs1xhYl+HS
VmTY3fb2JIxyNpZ0w6aLqKackp9deWoe5vFWvFG3qrPOGVAdfJeMYylwaI9xdEZ96WJuE+kBnl38NCpv/CS4NSAq/KQkXVPX14D+Abk2eookX1P+7XppWNbW
VTd+pZVzexqWtuLB4jpxq8XrtHoBC4k/1nOt1MUa6j9Bkmt/SEpAzTakXSVxrOpa9uX1HIVG1pPG7YNnT6CbWho/qcQhCCpOm+WQet07apn9gmUQ9TvJxlpJ
+YTUTzvndlHHpBzzny8lQVlcbeD8yBMZWb0nmHtBhxC4wSM789TS+EllLsHUBJUTZP+R4vBYmp1WaWNdBVYD8VFoeTtnmU2F6tNlnn0nWRODZV2pDSyVOgVF
w6UTC45nHylwOLuRK6KMS6X/sDzC+BgyWUpTVU9+BqGduCKjrTx9GXxQSqCKRHSk4rJ159Khyx9Cz+mYB1jZIzvzeKkNh6Byt+BowDRX5Jr+AUiTxb1sxS8G
Z7b3R1oBx/5a6id3tzcFS1lpL9dBOgm4h7E7z5p/T3oROglIE9kimo+d5XwAic5DODnosgzk9XwH78nD0lAKTgJmqg2Hwkc3vRCoPINacnZ/jPjHyOMXYyFN
+6MMLrFxjfk6OtiQerAmyui+qrNLy+Wv8w3/b1dLYkXYzcoog5N8e3ebcHbMfK8k6aTqCajOAV1edZoEl/ryduA1IdpOPDlxgnNvyT/R2F0W1/c5mZilRMVh
AVcQsnQQekaJFQCRd4VApfMBQQWAfgE47qfu+XRSnvk00TiHy1q8mWfhhlwp9fPDlG0M0Lko6jOlazuXorgunjYZSO89a6sg4JIfnwGXBqngMq+k84Ik6rdT
oTb47G77GstUsexLwcNhWtaaPF/iD2WUxfV9+i/I8jlIPYH1atAJKYxn4x+eFLSGBpULgSBDAHqlQbpZkodHhZUQjb8blsl1Xrp7nugwkilLHgMYmsC+x+MO
HhYnwA53HMeGzmApnDF/XP+e15H/EJSZ5nL8LPFv/CS0F15+pblqkdX42WCvzyiLQx9+zbMaPwXnsiOg8XOpby1NpawIy1BaALQTR4yc5Bsj9UGJ+RjOvbmE
J++LtbDa5ndDf4EhXFFzHuQ9zjRxTurh59ENIFl6++85jbUd0BiI7tKzAqX8HGlZJEuJajqUxS4/hz+uHinNsvnV36NVwgNO1bQTb0beuv1lrQjLUkoAoEK/
kMQL68ekfhh05Ox2Do88npwo+XmPL0Q8WM4XUMEpb6PrhFGENmilR00uMq4Mda/WQaKDE9cLySEbx+g7a4O1hAkVwbI0HDkBOhrlZFkN9hRt/Ozp5NLt76UQ
KDwHgIqci59NPbNzDPuYpiFJJtBe0l8ykyaOmalKPK8mH+UXeuT5CG5iloMML+hlV52AcD6Drq7osDJLtXUmo6zn9EvNsZ7vROgwnNleGWW8YOz38c3/qiRr
5NTOvBRl/VLyYc0ZZHn8YY+QX+vHO7a9r2BZ1BalIlgVnn2D0dH4l3Fk40T219PG89zGsb64ew/B5wRyCwCVQDQ6WTUjK1U4qb13NCo7WQqgk1ycNKOgcY11
t6TbLfxuHOLGoAyOyU/qqAfnNfj1tBrdOY6ynsHxS+LPAyWxx8+65+w5UInqx60kUIjFGWL7TOAM+fY1rpx0wg/DN1vlYze8oeWcKw0nR+PfyOjNvUMvhECR
IQANL7IaP33bMYDHNkUbP+GxSFtLEv0kq/vKL/YREph24qSTXyGr8Z+kZrEmnBRkVxh/UkmGBi6XSBIW7Z+apug2WvV9Fnl3y2j8LJNqxb8wdrOu9ABUpwNV
Cnw22M0DNH72HBYdpMY/TN3DgVzLQvolc01s0RR1a1xEKWMQx/k56cXG6AoisbjhoKPoOdm4Le28u3CuMtGPS9N2R6i5F/VbVArisK7rhqsZ67mEPcqii3Wf
aDlU/hnXKuDttm5rwNCNv6vsWhyFePcA1AuLawzJteBlqmr8RO3fOaM8wZHtNFVMKU07Ce9lNX7OX2wgvYcTaFZYrUVUN6NKODG3UJmensKXmGHMNmqVdHVd
B1U2fpKzJ1A4jkKehsKX3VLxPBUVHqsz35WiSyeM83aakYXBRteRMGzj2Hdwq16326loHVw6B2UmR10NkS/1rjj/elnDFeVVx76/IC3XKhjDsEfQTZur8dN5
zYZFGv8w+q5zuH21I9sqkuIyzpc8AsBac+e6+XelfnYWe80+lH7AHx37ftp2xMZj7wHpEqTj2kko6VzgmJX02Eu0J2LlcwVTJa5ryILDizShzgbL0OPHiD9W
8AyqODNK9G+lv1jbsS9ocFCURWWhSxxZVpeCeAkA7WJYUWbYbavcV383OCe/KJaba6ra5vFKY/Ejca/jH9ktBHivkGgLzyER7SGoMHMjttG19WckA1rTIVFz
7gY9lmUwxtx5SNN15aXuvcsSjkFNXHEDnaidQ7eQ49eIXf47JB9nIt3c8X92cXl/GdrqJQmDJeyq6KlZBkjBIwMTLdMSAsUn2n0ytZOQTyen7BpCxTJf6ipB
3dhAZ0/ZxYmkM6QkKJ/6CNR4c6ke76n6A7wXHBMvaOTjmv6clsDE8fSURL+KMxrH80FTMYjRg+h1+FCxYeNdrmstvhCqo0+T3FvLfKnbiat09mYY9OXi0EMo
naeiavICXbuWxrlCaGV2novvAyebO0O5pbpKC3xe2oR0RqqikF+slW6UlomvADgVP1un7DpGXTf1DDUbTVsP/wXqtr0EQG3cKQRcy2qnS/K1/qi42QL1Ots4
D+/xqRnH0yaAk6BbOPKwYbGL/gcZMNpJMBYOSbn6wY/D2VWZleNcVFyj92cqeV2G85wmNYDzfkuSyV8uH9NO5GUpiK8A4DgtLfQ3tZp8lokqQ+0B0hrUlahb
qMlAnufzkvi3L2uERMWo3YxzcEydN3pPNxyfLz+IjT+SH99JQMvgY0h6z5CxPctIJRdoUPRLxyXIMrr9ZC7Hvk9LOVi3gfzyR4rhKwBmN7YPSe8ZMrbPLoFR
IcCY8GWEgEsAjJLiUOefjf9JiUQ88RUAaXr49DH/vPQY1IGNMW29ugqfBMNuz+nirKgQcMUKdAkHF2z8nPB7SiKRHPgKgHtTtvm4uK6LtPrdJxXRSuITcGbc
EgI0xvmKse+TbQOx7Q1WFNszLlcN2PiflkgkJ74CgMomna6X+bLtLs2h9vqhwXHNeVk9VydcH19IZ57LzheQp1EW189Ha9mdvNMbiY0/UpS8xkBcX327lR4P
r+f0on5qhkx/gfRdONVSEPZR+21pKQfX3lfoKJNLhVSFpiLKIaoQFYkUotJQUYMOGiuFwTgpxylo5I2OfBPpXyqPCzDgXCbl6cfAKJE+IQqACmklwTK3lWLB
Mqn2uxXKuEYikYqIQ4BIZICJPYBIZICJAiASGWCiAIhEBpgoACKRASYKgEhkgIkCIBIZYKIAiEQGmCgAIpEBpnBw0EjEl3a7zXgSdF1N34p0CDprRyLPdSV6
NLq21WpNkUilRE3ASHDQ4PlhoQXjOpo+K8WgIKCXZQajvU3DjEcCEgVAj0AjmQE/dCH9J7zY18sIQN1y0/bhxxLeJdszWu4ZZaLtRKYmCoAegIbyCUmi7ozS
TfT2s1Q/+/PTEOoHI80r1UJfDz/sUejzXGhcRgaPpfvwGeXdeA8va2JMxztwLVdIj4gCoAfgxWDUn5W6Nt+EF2El6TM0WhFdw68t9cLIuZvgnr0uDQL3Y4wk
8Rh9YkQMQ2FA03H2biZJjUQBUDMa58+y8d+wH75sw+BaOLZnqLAvSG94TJLQYj3vOeFeLIkfxnUoGy6eruR2wTXV4nMzCoAa0ZjvDNVlef+ln8F5ysR7rwtc
yxqSfPln8DyEXfcb9JfXST+Gww2XgoR1P5/DAAAPMUlEQVTeknlf6NaNPSFfocLIxF/r1TyKhghj2Lx1JSyMA/idoiG/fIkCoEbwsjBQ54EZ2fbBQz9YGozn
dZBJSKcgTcz7IuMcXCJcGYnu0Jb3OOT7OMfhUiOoIx21XiUVxKBQGOVpLVzX/VIRUQDUhL7QXNbKilfAMe3n8NCfkwaC6/gJfvbNyMYv++64hhAu0YaHTUdK
9nLiATjn/lIDOul5FtKHpVoYSJZzHZdLBUQBUBN4Yc7Fz6ae2c/FA99cGgauYRP8nJ+R7Z1IyVLN+bMiIhMOBy6RCtHGf5Fndg57bpFEwWnYdT1DwPGDMEbe
OxlsUcl1jQgBgAeyCH6+KsmSyu3SMFC/JfBzl+RjSVzL3dIQcA2MtsvgqNMYWRi1eB3U+Vapth5jJFEMmt7I8qYk9+4Bqeb8vA+MFD2tIxujM++HdB7q8VpG
ebyOzSQZUrkCz76BtCzKCxrwpu8FAG4gb945HZuOxE3aUxoE6sgZ3UXyHSW/w3UsJg0A9af6Lh2bfsLIMoS0cl1BSVGf+fHDiNXWZCob4CKhh1E4LwPO8ll+
ypHtAKTDcO5/Sb6yKVD2lkTZyYKBZhZH2c9KIPraGAg3bRWZuvGTPbB9B2kIqMs3xW78R0gytk1jUT22CfxS7MbP8f7ieRs/ru19SAtqyvUe4lyP4IfC0YqF
OBvS8RKeE8Vu/AzQQiG4f97GT3DMGzp/saaWlQYF0HESkL7tAWgUoDslfRnqN7iZy0mP0e4dl7w+nrKb2n9c+qL6LBvRLEaez/Yy+g+ugTPwtxi72e1fVKMm
5ymTGnK/kHe7vPxSfyuvRhzKmUeSuJDWcGAZlHmHBADnYqxHa3jDidulca4HJcy5uLpAfYCPGFmCDQ/7sgegqrRUQLHWoCsZ/xWA47qPG/v2UqnPxr23kYdC
4SfSW04wtr8tyZg/b+OnoRB7FJ3jXU6Inab7vMG5qVMxVuuSxngJxzHGdp57vVCNn+iyHzUJ20aWn0og+k4A6FiJwTKsMNv8mn5fegzqSdPXnYzd9+Mhnz78
H40naK317qxl1Q7Oy5WIBYzdPys44ccZ8JlTts+s+3KhCkCWkFoE1+C78mKik7jWMO441OEGCYxe14nG7uVQp4UlAP3YA7hQkvFfGi8hrYab90/pPXwp32/s
295zm2gZ1gteGfo1PsLYzfucpQtQJ1RMesnYd0jenkUKGxjbec79pDoYdPYVY98GEoC+EgB4kHwhLaOT/0iiF56rS1oFqCfVQlcxdp+ZNn7TbWcZx6yCMteR
euE1WBpuPywxL8G18BdTtr8oU4d49wZ1oTGN1RBHSeKToAybGdv31XNXQsZ1bSghziF9AhrAOPyc5siyGW7YedJj9GvDGfG0JSpOFs2Ner6gM9/DprO/x7a3
dW6DOvJp2oIUbPPX5RQDdeEkXVpU4imowxelBKrZx1n6To9AuScBu8rk/WQ8xbQhy0ko+9tSAJ1sfjhlF/UNPlq13QbOT70LCtu0XswonP9pKUFf9AB0JvoU
R5aDmtD4lT3EXp/+iTZ+DmE4V/GIpiexjf4AXhBbx/7zSLtLfaxlbD9aSqIWj1zS+pKmOVolbeIpQPHzc2P3GlIca7h5e6sGoy2cg4LGmvFfRkrSeAGAhjGf
JJpf1nj6EtykRoxH9Qtu1YVf8OHZW679d05izi3v6gPw949GGfvpOSpFffhZ3f8g5spssEgPaXpbwjDB2D4XrqmoybKlnRds1t+DycZ2l+agF40WAHhonBme
KLZjBa7xbibN4SixjX126+i+j07ZvyD/0TzW6gHLDrYE5GB1Yzu1E1+UknCYhLQN0vmatgkwUSeqIWepyq4uxbAaWZ3GWn8xto9cAYAXglZWVPe0loaGJJn0
a4TtvC4VbWHsntjVxf1YSp7/bVPLr4mSzpZ6ripZyNh+lYThIEl0ATbR9EvdFgJrKPFlKUYTBICl+juiewC0tnIt961S5QxsAU4yttOBZRHV5B302DznCoX1
Yt0rYfi657YiWD2Aoo2lLb3Heg9Kt99GCoB+We4bBvXdWtK79eRnRYxk9BhrUmu0ropUxSzG9uclDLN6biuC5XhkFimG9aUPVV8fZjO2l+6F5BIAeOlmRDoc
6fKqDFVQLt1Ku6z5tkbjuFMagur7W55oqMtfRlGEE4qWgssRqhVZBdbXMpQAmMZzWxEsAVC0B2Bds8siMDSWAChtFegtANT3GbtXe0miWHEytl0sAVHrPtdy
34Fo/OdIs6D5pvV1KaMwIx52AgdINVgv95+k+dTVA1hc6sOa8yndA/BWBELjPFPSJ7kux4u6npREFS44q2/N+NO5QpNm/If1/bmO/8GU3dT3X9g4LnVcifwt
Iz8Fb9oQg8Oh+VuB7fBxPgqeNEu06bMcXHiWn+v6c5bNeqcJ3ddQ/PSSE5RHZa3H0nYhzd6q2HWb+mKwzlGrItA8xvZ1UckJUoIO6z6r8d/etMavHCvpjZ9s
L+GwyuK5j5HwNKHbWxRrbF6ooeK9+72k+x2gsPquVM+uxvYpZRs/ySMAJjr2UQgUWiLytO6rO+hEJqg3PdZa2nLntgK689KyLE3HtbUuIYkCYGos5addce9n
korQYff3jN1Bogl5CwC8hJzMmuTIsiYqfLXkh2N6a7mPy3xr4NwvSYNQpRXLQo/6/lWo7O6mZadxQghFmg6iAJgaq7FxuLGPVAcngS2vw/UKAIU61ZNc+/Ei
Xu/7Mupyn2XWyPHtGtoFaxqUyp839h1axbhQyzzM2M267CzhsATAaGk+lp184Wei4bpc/hp84hbkAmXSW7ClP/Ig6vQbCUBeX2z0dbaauIUAZ/KvzhICuo7t
Wu7bqknLfcPofIXluJE6/EdINk97buvmcLHtBPYPaCdgvexrSvOx6lg2uMZ3jO20UbkC9/5LEgh1CXaZ2PYv20kgcisCqeptKSHQZ9Z93bARWq7IdvVUTT7f
c9tUaNm7GbtZp8MkDFb3crF2DcZIRVHbEasHUEqNWX0LWu8kJ69v1692KdpJyDW6HbdWLM4MOr8kBWknce6ukyS4gQUnDtfubBRq3Ucf+daMP637viYNBHWn
jrz1JbkV9V5B/MqhYNwSaVXdRPdPZ/ra+uN4OulM63ZyaWrhED7xcQ4ub86Xsmscyj9DSlDVMiCNiiSxK+iGFoelv9A64Ue34KMc2ThuP7KV3y04x/p0Zedy
C87YAFz6CxYvsOwN9xECkyRx0/VvldBsQJaBD6XsmFZDg2Oi/hySLJmyi7raX1J31XXUg37xaSKa1kW8C/UoG6GW56Dd/y4pu+5B+aWUYCoUALwnC6bsChYr
Qk2l+QV2hXij/34KggtbfoFB6Ldwf/GLMXijJB/V3K7H0wjiEQgXcbNkCwFO9rFHYM34D0kSzKFRM/7D4Bq/IbbLrvGo906SA/VgM+y9Zkpem3gcT4+31jr0
N8pqTKJ89k6uM3aPRfmXSkGqEAAocmNJohWnQX/9N0ogcC664/IN08V3ns5TqbZLl2fU3ZhV8ocG6+QmSYKGlhYCwVyC6RJgUc8rXO5bQt08Nw7VVaC2XZpO
NgXWZ/NYJrYD+MWnXYYkOhJpbsf5sjHA6BtSEBVQfB5pATmpGbdAq6Ajj9ACQOvK5zMqZTeVeHgvglr1tesLDmoRpCcQ0hqQTiQnSn6Gl/sa2fgVducsg4wf
5Wz8Qfzi6zmtNejZpOT6tDZuqwx619lWmgM1JUcZ+/YO3fgJyqQdzNJi2x6EwNW42XO4SofhhQnuFLRAT2AL3MyzpaHgeuaU5OuSpvKb20Emyhsldkirz6C8
IclXHh1WpjnCpC+5eVBeKQMex2QgXa8zGs7DkhOUSeHV7RTlHyhrRsmJjsk5d5S2MjMZZRZ1BOJ7fgpbTuIuKGGh/QeXNOkI1+XNiE5z1is6b1aFP4A8PYGD
mtz4FdrkW/r+hTzNBsaqA81rfybl2cvYzgZ3owrIvFzjuc2JnvtGsZdl95aKUTdkDBrCVZ3JUh6u4NDobglV/uJw8VpHfgqHCUV7ApW5BafPAHH7Y2+cdV83
bXc8uItQ/40lf5ns5vPBdkfHoa+9WVsF3H6jTHpPspZOl0eZt0kJHKsfhEM3hq3+m/iXxyEPFaY6l0H3auXQoFQ9eWrDWRqZv0Z5X5GaUbsMejfaSOyl7m7Y
I+KkIm1Ibkopk42bBnfBewJVCgC+6NRmSjOYafRyH2m7/cyX6l63A/vF1y8hG2KaU40pkixRFva8i/LZyLj+bb3QvA900faY1IB2+9ljsHofnJhdotdeo3Sy
l0uynKidURN5WdPfke7wee45hMA6eT4ilQcGQcW5XNSp78+Z68Wautw3DOpNfX/L1PaAVhLKuUz5pZYBU8qjcxDL+9D3UH6p4YBqbzIGnjUcog3+xjhP7q58
znpwfokTcNY6PCeVl2+iGnlZVAjw/q7oyMae91hfIVBLZCBUnLO0HA5wwuhgVO4VaTC6xEad+xlkZMAJu7laJZ2otpNAm+e6suj+H5SdfEw5N7/2HDbQi7Dr
vW1EhKiqUI1BqjUHEQJ9ExqsTnCT+bXMpdjTB9A56fekJLg3B0sStNIFh0h0llJa2ON8HHawZ8PnkTXRxchLP5YRTkghEAVACrjBHJt9XEYWr+JlCNKjwf2h
fsCBHll5H+lK7jKc+xbJAc7xVfysL8mMuM+z2AfnOFgGBFVO49yBS5OQk4qbu8qJAiAF3FzOaDfW6q0EM7RKOCntBPdorCSNezrPQ7jKwbE7J1Y5D0R9+WH9
CnqDoh48fSxy3Z6qtjN7lktde6o+XyYDhgqBK8XdE6CSnbmMGAVACrixHEOGClTRFGhtuJUERGfjuYTnY8RSBZxnWKOIMtJIAc+AApjKd5Yl6s64P1Z8if6I
DtwD6IiRCkrea9sNhsuAu4du/EQbHlcyuFryH6kPnotxGL84yI2f4PrpJo4ag2n6KlxZusl5vEQiAcCXiF6jaUK8llQLx7274MV/UiL/Q3sCF8q795+Tf9vj
Pp3qOi4KgEhQ8CJyPHqcpNsPlOFRSV7oWyVionoS9BdxlY9iVhQAkeDgJeR7RQ04zuJTG+4LUgw2+gma7qzCqm/QiQIgUjnqwYjjVM7y07U4w3TNIYkqNBs1
vRBzVYBzLlSLHkK6GA3+KYlUShQAkcgAE1cBIpEBJgqASGSAiQIgEhlgogCIRAaY/wcAAP//EQk4jgAAAAZJREFUAwAzc+e033j4lgAAAABJRU5ErkJggg==
]]
-- ICON SHEET END
App.ICON_FILE = "Eleven/ui/icons2.png"   -- bump the number when the sheet changes
function U.FromBase64(s)
	local map = {}
	local abc = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
	for i = 1, 64 do map[string.byte(abc, i)] = i - 1 end
	s = string.gsub(s, "[^%w%+/]", "")
	local out, n, bits, nb = table.create and table.create(#s * 3 // 4) or {}, 0, 0, 0
	for i = 1, #s do
		bits = bits * 64 + map[string.byte(s, i)]
		nb += 6
		if nb >= 8 then
			nb -= 8
			local div = 2 ^ nb
			n += 1
			out[n] = string.char(math.floor(bits / div) % 256)
			bits = bits % div
		end
	end
	return table.concat(out, "", 1, n)
end
-- does Roblox open this picture? true, false, or nil when it can't tell
function App.ImageLoads(id)
	local result
	task.spawn(function()
		local ok = pcall(function()
			S.ContentProvider:PreloadAsync({ id }, function(_, status) result = status end)
		end)
		if not ok and result == nil then result = "error" end
	end)
	local t0 = os.clock()
	while result == nil and os.clock() - t0 < 6 do task.wait(0.1) end
	if result == Enum.AssetFetchStatus.Success then return true end
	if result == Enum.AssetFetchStatus.Failure then return false end
	return nil
end
function App.IconsCan()
	return not App.IconFailed and App.ICON_PNG ~= nil and App.AssetFn() ~= nil and typeof(writefile) == "function"
end
function App.LoadIcons()
	if App.IconSheet or App.IconLoading or not App.IconsCan() then
		if not App.IconSheet and not App.IconWhy then
			App.IconWhy = App.AssetFn() == nil and "this executor has no getcustomasset" or (typeof(writefile) ~= "function" and "this executor can't write files" or nil)
		end
		return
	end
	App.IconLoading = true
	task.spawn(function()
		local ok, id = pcall(function()
			local data = U.FromBase64(App.ICON_PNG)
			if string.sub(data, 2, 4) ~= "PNG" then error("the icon sheet in the script is broken") end
			-- write it, unless the copy from last time is the same
			local same = false
			if typeof(isfile) == "function" and typeof(readfile) == "function" then
				local okR, cur = pcall(function() return isfile(App.ICON_FILE) and readfile(App.ICON_FILE) or nil end)
				same = okR and cur == data
			end
			if not same then
				if typeof(makefolder) == "function" then
					pcall(makefolder, "Eleven")
					pcall(makefolder, "Eleven/ui")
				end
				writefile(App.ICON_FILE, data)
			end
			return App.AssetFn()(App.ICON_FILE)
		end)
		if ok and (type(id) ~= "string" or id == "") then ok, id = false, "getcustomasset gave nothing back" end
		-- the drawn icons only go once the picture really opens
		if ok and App.ImageLoads(id) == false then ok, id = false, "Roblox couldn't open the picture " .. tostring(id) end
		App.IconLoading = false
		local waits = App.IconWaits
		App.IconWaits = {}
		if ok then
			App.IconSheet = id
			App.IconWhy = nil
			for _, cb in ipairs(waits) do pcall(cb, id) end
		else
			App.IconFailed = true
			App.IconWhy = tostring(id)
			Con.Log("INFO", "icons: " .. App.IconWhy .. " (drawn icons instead)")
		end
	end)
end
-- a download that keeps every byte: the executor's request function first (HttpGet can mangle pictures)
function App.HttpBytes(url)
	local function fn(f) return typeof(f) == "function" and f or nil end
	local req = fn(G.request) or fn(G.http_request) or (type(G.syn) == "table" and fn(G.syn.request)) or (type(G.http) == "table" and fn(G.http.request))
	if req then
		local ok, res = pcall(req, { Url = url, Method = "GET" })
		if ok and type(res) == "table" and type(res.Body) == "string" and (res.StatusCode == nil or res.StatusCode == 200) then return res.Body end
	end
	return game:HttpGet(url)
end
App.LoadIcons()
function App.ImgCan()
	if not Cfg.TowerPics then return false end
	return App.AssetFn() ~= nil and typeof(writefile) == "function" and typeof(isfile) == "function"
end
-- a tower's picture (a content id), or nil for now: cb(id) runs once it's been downloaded
function App.TowerImage(name, cb)
	local key = App.ImgKey(name)
	if not key or not App.ImgCan() then return nil end
	local c = App.Img.Cache[key]
	if c then return c end
	if c == false then return nil end
	if cb then
		local w = App.Img.Wait[key] or {}
		table.insert(w, cb)
		App.Img.Wait[key] = w
	end
	if not App.Img.Pending[key] then
		App.Img.Pending[key] = true
		task.spawn(App.ImgFetch, key)
	end
	return nil
end
function App.ImgFetch(key)
	while App.Img.Busy >= 4 do task.wait(0.1) end   -- a few at a time
	App.Img.Busy += 1
	local path = App.IMG_DIR .. "/" .. key .. ".png"
	local ok, id = pcall(function()
		if not isfile(path) then
			if typeof(makefolder) == "function" then
				pcall(makefolder, "Eleven")
				pcall(makefolder, App.IMG_DIR)
			end
			local data = App.HttpBytes(App.IMG_BASE .. key .. ".png")
			if type(data) ~= "string" or #data < 64 or string.sub(data, 2, 4) ~= "PNG" then error("the download wasn't a picture") end
			writefile(path, data)
		end
		return App.AssetFn()(path)
	end)
	App.Img.Busy -= 1
	App.Img.Pending[key] = nil
	local waiting = App.Img.Wait[key] or {}
	App.Img.Wait[key] = nil
	if ok and type(id) == "string" and id ~= "" then
		App.Img.Cache[key] = id
		App.Img.Got += 1
		for _, cb in ipairs(waiting) do pcall(cb, id) end
	else
		App.Img.Cache[key] = false
		App.Img.Failed += 1
		Con.Log("INFO", "tower picture " .. key .. ": " .. tostring(id))
	end
end
-- a tower's picture on a tile; the letters until the picture is there (or if there isn't one)
function App.TowerIcon(parent, name, size, props, dim)
	local f, letters = U.Avatar(parent, U.Initials(name), size, props)
	f.Name = "TowerIcon"
	local img = U.New("ImageLabel", {
		Parent = f, Name = "Picture", BackgroundTransparency = 1, BorderSizePixel = 0, Size = UDim2.fromScale(1, 1), Image = "",
		ScaleType = Enum.ScaleType.Fit, ImageTransparency = dim and 0.55 or 0,
	})
	local function show(id)
		if not img.Parent then return end
		img.Image = id
		letters.Visible = false
	end
	local id = App.TowerImage(name, show)
	if id then show(id) end
	return f, img
end

--// ==========================================================
--// THE LOOP  (everything that keeps moving)
--// ==========================================================
do
	local born, gap, hue = os.clock(), 0, 0
	local function each(list, fn)
		for i = #list, 1, -1 do
			if list[i][1].Parent then fn(list[i][1], list[i][2]) else table.remove(list, i) end
		end
	end
	local function step(dt)
		gap += dt
		if gap < 0.012 then return end   -- no need for more than about 70 times a second
		local passed, s = gap, os.clock() - born
		gap = 0
		if T.AccentName == "RGB" and s - hue > 0.05 then
			hue = s
			T.Tint(Color3.fromHSV((s * 0.06) % 1, 0.5, 0.95))
			Theme.Apply()
		end
		for fn in pairs(FX.Steps) do fn(s, passed) end
		if Cfg.Calm then
			if not FX.Still then
				FX.Still = true
				each(FX.Shine, function(g) g.Offset = Vector2.new(1, 0) end)
				each(FX.Breath, function(st, on) if on() then st.Transparency = 0.15 end end)
				if FX.Sweep then FX.Sweep.Visible = false end
			end
			return
		end
		FX.Still = false
		each(FX.Spin, function(g, speed) g.Rotation = (s * speed) % 360 end)
		local breath = 0.2 + 0.15 * (1 - math.sin(s * 2.618))
		each(FX.Breath, function(st, on) if on() then st.Transparency = Cfg.Breathing and breath or 0.15 end end)
		if not App.Open then return end
		-- a line of light along the top bar every 6 seconds, and a shine over switches that are on
		if FX.Sweep then FX.Sweep.Visible, FX.Sweep.Position = true, UDim2.new((s % 6) / 6 * 1.2, -140, 0, 0) end
		local m = s % 3.2
		local shine = Vector2.new(m < 1.2 and m / 0.6 - 1 or 1, 0)
		each(FX.Shine, function(g) g.Offset = shine end)
		each(FX.Flow, function(g, phase) g.Offset = Vector2.new((s * 0.07 + phase) % 2 - 1, 0) end)
	end
	On(S.RunService.RenderStepped, function(dt)
		if not Live.Alive then return end
		local t0 = os.clock()
		local ok, err = pcall(step, dt)
		if not ok and not FX.Said then
			FX.Said = true
			Con.Log("WARN", "animation: " .. tostring(err))
		end
		Perf.Add((os.clock() - t0) * 1000)
	end)
end

--// ==========================================================
--// OVERLAY ENGINE  (widgets on the game screen: each one pinned to a corner, an edge or the middle)
--// ==========================================================
local OV = { W = {}, List = {}, Editing = false, MARGIN = 12, SNAP = 8, GAP = 8 }
App.OV = OV
-- where each widget starts: the screen point it's pinned to (0, 0.5 or 1 across and down) and the pixels from there
OV.HOME = {
	topbar = { 0.5, 0, 0, 84 },   -- under TDX's own health and wave at the top of the screen
	toasts = { 1, 0, -16, 16 }, guide = { 1, 0.5, -16, 24 }, towers = { 0, 0.5, 16, 0 }, nextup = { 0, 1, 16, -16 }, goal = { 0.5, 0, 0, 190 },
}
-- which widgets each preset shows
OV.PRESETS = {
	Minimal = { topbar = true, guide = true },
	Standard = { topbar = true, guide = true, toasts = true, nextup = true, goal = true },
	Everything = { topbar = true, guide = true, toasts = true, nextup = true, goal = true, towers = true },
}
OV.PRESET_NAMES, OV.DEFAULT = { "Minimal", "Standard", "Everything" }, "Everything"
OV.SIZES = { Auto = 0, ["90%"] = 0.9, ["100%"] = 1, ["110%"] = 1.1, ["125%"] = 1.25 }
OV.SIZE_NAMES = { "Auto", "90%", "100%", "110%", "125%" }

-- Cfg.Overlay = { Preset, M = { [widget] = { A = pin, X, Y, S = size, H = hidden } }, L = the same for the lobby }
function OV.Data()
	if type(Cfg.Overlay) ~= "table" then Cfg.Overlay = { Preset = OV.DEFAULT } end
	local o = Cfg.Overlay
	if type(o.Preset) ~= "string" or not OV.PRESETS[o.Preset] then o.Preset = OV.DEFAULT end
	for _, side in ipairs({ "M", "L" }) do if type(o[side]) ~= "table" then o[side] = {} end end
	return o, o[Live.Lobby and "L" or "M"]
end
function OV.Number(v, lo, hi, def)
	v = tonumber(v)
	if not v or v ~= v then return def end
	return math.clamp(v, lo, hi)
end
-- a widget's place, size and state. Anything missing or broken falls back to where its preset puts it
function OV.Rec(id)
	local o, side = OV.Data()
	local home = OV.HOME[id]
	local r = type(side[id]) == "table" and side[id] or {}
	local function pin(v)
		v = type(r.A) == "table" and tonumber(r.A[v]) or nil
		return (v == 0 or v == 0.5 or v == 1) and v or nil
	end
	local ax, ay = pin(1), pin(2)
	local ok, hidden = ax ~= nil and ay ~= nil, not OV.PRESETS[o.Preset][id]
	if type(r.H) == "boolean" then hidden = r.H end
	return {
		A = ok and { ax, ay } or { home[1], home[2] }, X = ok and OV.Number(r.X, -4000, 4000, home[3]) or home[3], Y = ok and OV.Number(r.Y, -4000, 4000, home[4]) or home[4],
		S = OV.Number(r.S, 0.6, 1.8, 1), H = hidden,
	}
end
function OV.SetRec(id, r)
	local _, side = OV.Data()
	side[id] = { A = { r.A[1], r.A[2] }, X = math.floor(r.X + 0.5), Y = math.floor(r.Y + 0.5), S = math.floor(r.S * 100 + 0.5) / 100, H = r.H and true or false }
	Store.Save()
end
function OV.ViewSize()
	local cam = workspace.CurrentCamera
	local vp = cam and cam.ViewportSize
	if not vp or vp.X < 100 or vp.Y < 100 then return Vector2.new(1600, 900) end
	return vp
end
-- one size for every widget: picked from your screen height unless you chose one
function OV.Global()
	local s = tonumber(Cfg.OverlayScale) or 0
	if s > 0 then return math.clamp(s, 0.5, 2) end
	return math.clamp(math.floor(OV.ViewSize().Y / 900 * 20 + 0.5) / 20, 0.85, 1.25)
end
function OV.SizeName()
	for _, n in ipairs(OV.SIZE_NAMES) do if math.abs(OV.SIZES[n] - (tonumber(Cfg.OverlayScale) or 0)) < 0.01 then return n end end
	return "Auto"
end
-- where something really is on the screen, in pixels from the top-left corner. AbsolutePosition doesn't count Roblox's
-- own top bar, so in Eleven's layers (which cover it) it reads 36 to 58 px too high. A dot at each layer's own top-left
-- says by how much, whatever the top bar's height is on this device.
OV.Dots = {}
function OV.Origin(gui)
	local o = OV.Dots[gui]
	if not o or not o.Parent then
		o = Frame({ Name = "Origin", Parent = gui, Size = UDim2.fromOffset(0, 0) })
		OV.Dots[gui] = o
	end
	return o.AbsolutePosition
end
function OV.Abs(f, gui) return f.AbsolutePosition - OV.Origin(gui) end
-- the screen point nearest to where the widget sits, and how far from it
function OV.PinFor(left, top, size)
	local vp = OV.ViewSize()
	local cx, cy = left + size.X / 2, top + size.Y / 2
	local ax = cx < vp.X / 3 and 0 or (cx > vp.X * 2 / 3 and 1 or 0.5)
	local ay = cy < vp.Y / 3 and 0 or (cy > vp.Y * 2 / 3 and 1 or 0.5)
	return { ax, ay }, left + ax * size.X - ax * vp.X, top + ay * size.Y - ay * vp.Y
end
-- where a dragged widget lands: the screen edges (with a margin), the middle, and other widgets' edges pull it in
function OV.Snap(w, pos, size)
	local vp, m, gap = OV.ViewSize(), OV.MARGIN, OV.GAP
	local bx, by
	local function tx(left)
		local d = math.abs(left - pos.X)
		if d <= OV.SNAP and (not bx or d < bx[2]) then bx = { left, d } end
	end
	local function ty(top)
		local d = math.abs(top - pos.Y)
		if d <= OV.SNAP and (not by or d < by[2]) then by = { top, d } end
	end
	tx(m) tx(vp.X - m - size.X) tx(vp.X / 2 - size.X / 2)
	ty(m) ty(vp.Y - m - size.Y) ty(vp.Y / 2 - size.Y / 2)
	for _, o in ipairs(OV.List) do
		if o ~= w and o.F.Visible and o.F.AbsoluteSize.X > 20 then
			local op, os = OV.Abs(o.F, o.Gui), o.F.AbsoluteSize
			tx(op.X) tx(op.X + os.X - size.X) tx(op.X + os.X + gap) tx(op.X - gap - size.X)
			ty(op.Y) ty(op.Y + os.Y - size.Y) ty(op.Y + os.Y + gap) ty(op.Y - gap - size.Y)
		end
	end
	return math.clamp(bx and bx[1] or pos.X, 0, math.max(0, vp.X - size.X)), math.clamp(by and by[1] or pos.Y, 0, math.max(0, vp.Y - size.Y))
end
-- a widget. ghost: the size it shows while you edit the layout and it has nothing to show. shown: has it something to show?
function OV.Add(id, name, gui, ghost, shown)
	local h = OV.HOME[id]
	local w = { Id = id, Name = name, Gui = gui, Ghost = ghost, Shown = shown, R = OV.Rec(id) }
	w.F = Frame({ Parent = gui, Name = name, AnchorPoint = Vector2.new(h[1], h[2]), Position = UDim2.new(h[1], h[3], h[2], h[4]), Size = UDim2.new(), AutomaticSize = Enum.AutomaticSize.XY, Visible = false })
	w.Scale = New("UIScale", { Parent = w.F })
	OV.Origin(gui)
	OV.W[id] = w
	table.insert(OV.List, w)
	return w
end
-- put a widget where it belongs, and keep it on the screen even if the game's window got smaller since you placed it
function OV.Apply(w)
	local r, vp, sz = w.R, OV.ViewSize(), w.F.AbsoluteSize
	local left, top = r.A[1] * vp.X + r.X - r.A[1] * sz.X, r.A[2] * vp.Y + r.Y - r.A[2] * sz.Y
	local cl, ct = math.clamp(left, 0, math.max(0, vp.X - sz.X)), math.clamp(top, 0, math.max(0, vp.Y - sz.Y))
	local anchor, pos = Vector2.new(r.A[1], r.A[2]), UDim2.new(r.A[1], r.X + (cl - left), r.A[2], r.Y + (ct - top))
	if w.F.AnchorPoint ~= anchor then w.F.AnchorPoint = anchor end
	if w.F.Position ~= pos then w.F.Position = pos end
end
function OV.Sync()
	local global = OV.Global()
	for _, w in ipairs(OV.List) do
		w.R = OV.Rec(w.Id)
		local ok, has = pcall(w.Shown)
		local show, size = Live.Alive and not App.Booting and not w.R.H and ok and has and true or false, global * w.R.S
		if show and not w.F.Visible and w.Id ~= "toasts" then   -- widgets pop in
			w.Till = os.clock() + 0.3
			w.Scale.Scale = size * 0.92
			Tween(w.Scale, M.Pop, { Scale = size })
		elseif os.clock() > (w.Till or 0) and math.abs(w.Scale.Scale - size) > 0.001 then
			w.Scale.Scale = size
		end
		if w.F.Visible ~= show then w.F.Visible = show end
		if OV.Moving ~= w then OV.Apply(w) end
	end
end

--// ----------------------------------------------------------
--// NOTIFICATIONS  (slide in from the right, a line runs down while they're up. Click one to close it early, point at
--// one to keep it up)
--// ----------------------------------------------------------
OV.Add("toasts", "Notifications", Top, Vector2.new(300, 90), function() return App.Open or Cfg.Toasts end)
OV.W.toasts.F.ZIndex = 40
do
	local l = Stack(OV.W.toasts.F, 0)
	l.HorizontalAlignment = Enum.HorizontalAlignment.Right
end
App.ToastList, App.TOAST_MAX = {}, 4
-- act: { "Undo", what it does } puts a button on it, and it stays up longer
function App.Flash(text, col, act)
	if not Live.Alive or not OV.W.toasts.F.Parent then return end
	text = tostring(text)
	if App.Booting then   -- said while starting up: shown when the loading screen is gone
		App.FlashLater = App.FlashLater or {}
		if #App.FlashLater < 3 then table.insert(App.FlashLater, { text, col, act }) end
		return
	end
	if not App.Open and not Cfg.Toasts then return end
	for _, t in ipairs(App.ToastList) do   -- the same thing again: count it and keep it up longer
		if t.Text == text then
			t.Act = act or t.Act
			t.Again(true)
			return
		end
	end
	App.ToastN = (App.ToastN or 0) + 1
	local c = (col and col ~= T.Sub and col ~= T.Violet) and col or T.Accent
	local kind = c == T.Good and "check" or ((c == T.Bad or c == T.Warn) and "alert" or "info")
	local slot = Frame({ Parent = OV.W.toasts.F, Name = "Toast", Size = UDim2.fromOffset(300, 0), LayoutOrder = App.ToastN })
	local g = New("CanvasGroup", { Parent = slot, BackgroundTransparency = 1, BorderSizePixel = 0, GroupTransparency = 1, Position = UDim2.fromOffset(22, -2), Size = UDim2.fromOffset(304, 60) })
	local card = Round(Click({ Parent = g, BackgroundColor3 = T.Toast, BackgroundTransparency = 0.06, Position = UDim2.fromOffset(2, 2), Size = UDim2.fromOffset(300, 56) }), 12)
	Edge(card, 0.8)
	Round(Frame({ Parent = card, BackgroundColor3 = c, Position = UDim2.fromOffset(8, 8), Size = UDim2.new(0, 3, 1, -16) }), "full")
	local tile = Round(Frame({ Parent = card, BackgroundColor3 = c, BackgroundTransparency = 0.86, Position = UDim2.new(0, 18, 0.5, -16), Size = UDim2.fromOffset(32, 32) }), 8)
	Icon(kind, tile, UDim2.fromOffset(8, 8))(c)
	local words = Label({ Parent = card, Text = text, TextSize = 13, TextWrapped = true, Position = UDim2.fromOffset(60, 0), Size = UDim2.fromOffset(act and 162 or 228, 56), AutomaticSize = Enum.AutomaticSize.Y })
	Pad(words, 9, 0, 9, 0)
	local life = Round(Frame({ Parent = card, BackgroundColor3 = c, BackgroundTransparency = 0.45, Position = UDim2.new(0, 12, 1, -2), Size = UDim2.new(1, -24, 0, 2) }), "full")
	-- a long message makes the card taller
	local high = 0
	local function fit()
		local h = math.clamp(words.AbsoluteSize.Y / math.max(OV.W.toasts.Scale.Scale, 0.1), 56, 160)
		if math.abs(h - high) < 1 or not slot.Parent then return end
		high = h
		card.Size, g.Size = UDim2.fromOffset(300, h), UDim2.fromOffset(304, h + 4)
		Tween(slot, M.Enter, { Size = UDim2.fromOffset(300, h + 8) })
	end
	fit()
	words:GetPropertyChangedSignal("AbsoluteSize"):Connect(fit)
	Tween(g, M.Enter, { GroupTransparency = 0, Position = UDim2.fromOffset(-2, -2) })
	local t = { Text = text, F = card, Token = 0, N = 1, Act = act }
	local how, run = act and M.Long or M.Life, nil
	function t.Out()
		local i = table.find(App.ToastList, t)
		if not i then return end
		table.remove(App.ToastList, i)
		if not slot.Parent then return end
		Tween(g, M.Exit, { GroupTransparency = 1, Position = UDim2.fromOffset(22, -2) })
		Tween(slot, M.Base, { Size = UDim2.fromOffset(300, 0) })
		task.delay(0.2, function() slot:Destroy() end)
	end
	function t.Again(more)
		t.Token += 1
		local mine = t.Token
		if more then
			t.N += 1
			Say(words, text .. "  ×" .. t.N)
		end
		if run then run:Cancel() run = nil end
		life.Size = UDim2.new(1, -24, 0, 2)
		if t.Held then return end   -- you're pointing at it: it stays
		if not Cfg.Calm then run = Tween(life, how, { Size = UDim2.fromOffset(0, 2) }) end
		task.delay(how.Time, function() if t.Token == mine then t.Out() end end)
	end
	local function hold(on)
		t.Held = on
		t.Again()
	end
	card.MouseEnter:Connect(function() hold(true) end)
	card.MouseLeave:Connect(function() hold(false) end)
	if act then
		local b = Round(Click({ Parent = card, Name = act[1], Text = act[1], Font = T.Bold, TextSize = 12, TextColor3 = T.Glow, TextXAlignment = Enum.TextXAlignment.Center, BackgroundColor3 = T.Lift, BackgroundTransparency = 0.9,
			AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(56, 28) }), 8)
		Stroke(b, 0.84)
		b.MouseEnter:Connect(function() b.BackgroundTransparency = 0.82 end)
		b.MouseLeave:Connect(function() b.BackgroundTransparency = 0.9 end)
		b.MouseButton1Click:Connect(function()
			if not table.find(App.ToastList, t) then return end   -- only once
			t.Out()
			U.Safe(act[1], t.Act[2])
			App.Refresh()
		end)
	end
	table.insert(App.ToastList, t)
	if #App.ToastList > App.TOAST_MAX then App.ToastList[1].Out() end
	card.MouseButton1Click:Connect(t.Out)
	t.Again()
end
-- what an icon-only button does, after you've pointed at it for a moment. text can be a function (nil: no tip now)
local function Tip(b, text)
	local on = 0
	b.MouseEnter:Connect(function()
		on += 1
		local mine = on
		task.delay(0.35, function()
			if mine ~= on or not b.Parent or not Live.Alive or App.Booting then return end
			local words = text
			if type(words) == "function" then words = words() end
			if not words then return end
			App.HideTip()
			local at, size = b.AbsolutePosition - OV.Origin(Top), b.AbsoluteSize
			local long = #words > 60
			local t = Round(Label({
				Parent = Top, Name = "Tip", Text = words, TextSize = 12, TextXAlignment = long and Enum.TextXAlignment.Left or Enum.TextXAlignment.Center, TextWrapped = long, BackgroundColor3 = T.Pop, BackgroundTransparency = 1, TextTransparency = 1, ZIndex = 50,
				AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.fromOffset(at.X + size.X / 2, at.Y + size.Y + 8), Size = UDim2.fromOffset(long and 320 or 0, long and 0 or 26), AutomaticSize = long and Enum.AutomaticSize.Y or Enum.AutomaticSize.X,
			}), 8)
			Pad(t, long and 7 or 0, 10, long and 7 or 0, 10)
			Stroke(t, 0.86)
			-- next to a screen edge it moves in, and at the bottom it goes above
			local function place()
				local vp, sz = OV.ViewSize(), t.AbsoluteSize
				local y = at.Y + size.Y + 8
				if y + sz.Y > vp.Y - 8 then y = at.Y - sz.Y - 8 end
				t.Position = UDim2.fromOffset(math.clamp(at.X + size.X / 2, sz.X / 2 + 8, math.max(sz.X / 2 + 8, vp.X - sz.X / 2 - 8)), math.max(8, y))
			end
			place()
			t:GetPropertyChangedSignal("AbsoluteSize"):Connect(place)
			App.TipBox, App.TipFor = t, b
			Tween(t, M.Fast, { BackgroundTransparency = 0.03, TextTransparency = 0 })
		end)
	end)
	local function hide() on += 1 App.HideTip() end
	b.MouseLeave:Connect(hide)
	if b:IsA("GuiButton") then b.MouseButton1Click:Connect(hide) end
end
function App.HideTip()
	if App.TipBox then App.TipBox:Destroy() end
	App.TipBox, App.TipFor = nil, nil
end

--// ==========================================================
--// CONTROLS
--// ==========================================================
local Here = {}   -- the page being built, for the search box and the card icons
App.SEE = { primary = { 0, 0.12 }, danger = { 0.88, 0.78 }, ghost = { 1, 0.93 }, plain = { 0.93, 0.88 } }   -- see-through: normal, pointed at
-- kind: nil, "primary" (your accent colour), "danger" or "ghost" (text only). cb(button)
local function Button(parent, text, kind, order, cb)
	local main, see = kind == "primary", App.SEE[kind or "plain"]
	local b = Round(Click({
		Parent = parent, Name = text ~= "" and text or "Button", Text = main and "" or text, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Center, LayoutOrder = order or 0,
		TextColor3 = kind == "danger" and T.Bad or (kind == "ghost" and T.Sub or T.Text), BackgroundColor3 = main and T.White or (kind == "danger" and T.Bad or T.Lift),
		BackgroundTransparency = see[1], Size = UDim2.fromOffset(0, 28), AutomaticSize = Enum.AutomaticSize.X,
	}), 8)
	if main then
		-- the button's gradient would colour its own text too, so the text is a label on top
		Shade(b, "Button", 90)
		Edge(b, 0.7)
		local l = Label({ Parent = b, Name = "Words", Text = text, Font = T.Bold, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.new(0, 0, 1, 0), AutomaticSize = Enum.AutomaticSize.X })
		Pad(l, 0, 12, 0, 12)
		Paint(l, function() l.TextColor3 = T.On end)
	else
		Pad(b, 0, 12, 0, 12)
		if kind ~= "ghost" then Stroke(b, kind == "danger" and 0.6 or 0.88, kind == "danger" and T.Bad or nil) end
	end
	local function point(on)
		if kind == "ghost" then b.TextColor3 = on and T.Text or T.Sub end
		Tween(b, M.Fast, { BackgroundTransparency = see[on and 2 or 1] })
	end
	b.MouseEnter:Connect(function() point(true) end)
	b.MouseLeave:Connect(function() point(false) end)
	Press(b)
	b.MouseButton1Click:Connect(function() U.Safe("button " .. text, cb, b) end)
	return b
end
-- a button that asks for a second press before doing something you can't undo
local function Twice(parent, text, order, cb, again)
	local at = -10
	return Button(parent, text, "danger", order, function(b)
		if os.clock() - at > 3 then
			at = os.clock()
			b.Text = again or "Press again"
			task.delay(3, function() if b.Parent and os.clock() - at >= 2.9 then b.Text = text end end)
			return
		end
		at = -10
		b.Text = text
		cb(b)
	end)
end
-- returns set(on)
local function Switch(parent, on, cb, order)
	local state, held = on and true or false, false
	local sw = Round(Click({ Parent = parent, Name = "Switch", BackgroundColor3 = T.Track, Size = UDim2.fromOffset(40, 22), LayoutOrder = order or 9 }), "full")
	local st = Stroke(sw, 0.87)
	local lit = Round(Frame({ Parent = sw, Name = "On", BackgroundColor3 = T.White, Size = UDim2.fromScale(1, 1) }), "full")
	Shade(lit, "Flow")
	local shine = Round(Frame({ Parent = lit, Name = "Shine", BackgroundColor3 = T.White, Size = UDim2.fromScale(1, 1) }), "full")
	local key = NumberSequenceKeypoint.new
	table.insert(FX.Shine, { New("UIGradient", { Parent = shine, Offset = Vector2.new(-1, 0), Transparency = NumberSequence.new({ key(0, 1), key(0.35, 1), key(0.5, 0.7), key(0.65, 1), key(1, 1) }) }) })
	local knob = Round(Frame({ Parent = sw, Name = "Knob", AnchorPoint = Vector2.new(0, 0.5), BackgroundColor3 = T.White, ZIndex = 3 }), "full")
	Stroke(knob, 0.75, T.Black)
	local function paint(how)
		local wide = held and 20 or 16   -- the knob stretches while you hold it
		local look = { Position = UDim2.new(0, state and 37 - wide or 3, 0.5, 0), Size = UDim2.fromOffset(wide, 16), BackgroundColor3 = state and rgb(248, 245, 255) or T.Muted }
		shine.Visible = state
		st.Color, st.Transparency = state and T.Edge or T.Lift, state and 0.15 or 0.87
		if how then
			Tween(knob, how, look)
			Tween(lit, how, { BackgroundTransparency = state and 0 or 1 })
		else
			for k, v in pairs(look) do knob[k] = v end
			lit.BackgroundTransparency = state and 0 or 1
		end
	end
	paint()
	Paint(st, function() if state then st.Color = T.Edge end end)
	table.insert(FX.Breath, { st, function() return state end })
	sw.MouseButton1Down:Connect(function() held = true paint(M.Base) end)
	sw.MouseLeave:Connect(function() if held then held = false paint(M.Base) end end)
	sw.MouseButton1Up:Connect(function() held = false paint(M.Base) end)
	sw.MouseButton1Click:Connect(function()
		state = not state
		held = false
		paint(M.Base)
		U.Safe("switch", cb, state)
	end)
	return function(v) v = v and true or false if v ~= state then state = v paint(M.Base) end end
end
-- on / off settings bound to a saved setting, kept in step wherever they show
App.Switches, App.SwitchAfter = {}, {}
function App.BindSwitch(key, set)
	App.Switches[key] = App.Switches[key] or {}
	table.insert(App.Switches[key], set)
end
function App.SetOption(key, v)
	Cfg[key] = v
	Store.Save()
	Reg.Dirty = true
	for _, set in ipairs(App.Switches[key] or {}) do pcall(set, v) end
	local after = App.SwitchAfter[key]
	if after then U.Safe("option " .. key, after, v) end
	App.Refresh()
end
local function CfgSwitch(parent, key, after)
	if after then App.SwitchAfter[key] = after end
	App.BindSwitch(key, (Switch(parent, Cfg[key], function(v) App.SetOption(key, v) end)))
end
local function Pill(parent, text, color, order)
	local l = Round(Label({
		Parent = parent, Text = text, Font = T.Bold, TextSize = 11, TextColor3 = color or T.Sub, TextXAlignment = Enum.TextXAlignment.Center, LayoutOrder = order or 0,
		BackgroundColor3 = color or T.Lift, BackgroundTransparency = color and 0.86 or 0.93, Size = UDim2.fromOffset(0, 20), AutomaticSize = Enum.AutomaticSize.X,
	}), "full")
	Stroke(l, color and 0.6 or 0.87, color)
	Pad(l, 0, 8, 0, 8)
	return l
end
local function SetPill(l, text, color)
	Say(l, text)
	if l.TextColor3 == color then return end
	l.TextColor3, l.BackgroundColor3 = color, color
	local st = l:FindFirstChildOfClass("UIStroke")
	if st then st.Color = color end
end
-- a thin bar. Returns set(fraction, colour) and the bar
local function Progress(parent, props)
	props.Parent, props.BackgroundColor3 = parent, T.Track
	local track = Round(Frame(props), "full")
	local fill = Round(Frame({ Parent = track, BackgroundColor3 = T.Accent, Size = UDim2.fromScale(0, 1) }), "full")
	local last
	return function(f, color)
		f = math.clamp(tonumber(f) or 0, 0, 1)
		fill.Visible, fill.BackgroundColor3 = f > 0, color or T.Accent
		if last and math.abs(last - f) < 0.002 then return end
		last = f
		Tween(fill, M.Leave, { Size = UDim2.fromScale(f, 1) })
	end, track
end
-- the choices side by side, with a marker that slides to the one you pick. Returns set(value)
local function Choice(parent, options, value, order, cb)
	local seg = Round(Frame({ Parent = parent, Name = "Choice", BackgroundColor3 = T.Well, Size = UDim2.fromOffset(0, 28), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = order or 0 }), 8)
	Stroke(seg, 0.87)
	local mark = Round(Frame({ Parent = seg, Name = "Mark", BackgroundColor3 = T.Raised, Position = UDim2.fromOffset(2, 2), Size = UDim2.fromOffset(0, 24), Visible = false }), 6)
	Stroke(mark, 0.87)
	local cells = Frame({ Parent = seg, Size = UDim2.new(0, 0, 1, 0), AutomaticSize = Enum.AutomaticSize.X })
	Pad(cells, 0, 2, 0, 2)
	Line(cells, 0)
	local add, pick = Glide(seg, 28, mark, M.Base)
	local btns = {}
	local function paint()
		for opt, b in pairs(btns) do b.TextColor3 = opt == value and T.Text or T.Sub end
		pick(btns[value])
	end
	for i, opt in ipairs(options) do
		local b = Click({ Parent = cells, Name = opt, Text = opt, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.fromOffset(0, 24), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = i })
		Pad(b, 0, 11, 0, 11)
		b.MouseEnter:Connect(function() b.TextColor3 = T.Text end)
		b.MouseLeave:Connect(function() if opt ~= value then b.TextColor3 = T.Sub end end)
		b.MouseButton1Click:Connect(function()
			if value == opt then return end
			value = opt
			paint()
			U.Safe("choice", cb, opt)
		end)
		btns[opt] = b
		add(b)
	end
	paint()
	return function(v) if v ~= value then value = v paint() end end
end
local function Field(parent, placeholder, text, size, order)
	local box = Round(New("TextBox", {
		Parent = parent, Text = text or "", PlaceholderText = placeholder, PlaceholderColor3 = T.Faint, Font = T.Regular, TextSize = 12, TextColor3 = T.Text,
		TextXAlignment = Enum.TextXAlignment.Left, ClearTextOnFocus = false, BackgroundColor3 = T.Well, BorderSizePixel = 0, ClipsDescendants = true,
		Size = typeof(size) == "UDim2" and size or UDim2.fromOffset(size, 28), LayoutOrder = order or 0,
	}), 8)
	Pad(box, 0, 10, 0, 10)
	local st = Stroke(box, 0.87)
	box.Focused:Connect(function() st.Color, st.Thickness = T.Edge, 1.5 Tween(st, M.Fast, { Transparency = 0.15 }) end)
	box.FocusLost:Connect(function() st.Color, st.Thickness = T.Lift, 1 Tween(st, M.Fast, { Transparency = 0.87 }) end)
	return box
end
-- a text box with a button next to it; Enter works too. cb(text) returns false to keep what you typed
local function Ask(parent, placeholder, button, order, cb)
	local r = Frame({ Parent = parent, Size = UDim2.new(1, 0, 0, 44), LayoutOrder = order })
	local box = Field(r, placeholder, "", UDim2.new(1, -96, 0, 28))
	box.Position = UDim2.fromOffset(0, 8)
	local function go()
		local s = GD.Trim(box.Text)
		if s == "" then return end
		local ok, keep = pcall(cb, s)
		if not ok then Con.Log("WARN", button .. " failed: " .. tostring(keep)) elseif keep ~= false then box.Text = "" end
	end
	local b = Button(r, button, nil, 1, go)
	b.AutomaticSize, b.Size, b.Position = Enum.AutomaticSize.None, UDim2.fromOffset(86, 28), UDim2.new(1, -86, 0, 8)
	box.FocusLost:Connect(function(enter) if enter then go() end end)
	return box
end

-- the icon next to a card's title: what the card is about (a card that isn't listed gets its page's icon)
App.CARD_ICONS = {
	["Match overview"] = "match", Session = "clock", Automation = "auto", ["Recent activity"] = "info", ["New in " .. VERSION] = "check",
	Waiting = "clock", ["Your loadout"] = "towers", Setup = "settings", ["Your towers' abilities"] = "abilities", Queue = "queue",
	["This recording"] = "macro", ["Saved macros"] = "macro", ["Cash goals"] = "coin", ["What Eleven reads"] = "search", Leave = "exit",
	Appearance = "look", Motion = "skip", Keyboard = "keys", ["Starting up"] = "power", Troubleshooting = "alert",
	["On the game screen"] = "layout", Widgets = "home", ["On your towers"] = "towers", ["Your profiles"] = "profiles",
	["This executor"] = "info", ["Performance, last minute"] = "abilities", ["Something not working?"] = "alert",
}
-- a card: rows stack inside it, and `right` is where its own buttons go
local function Card(parent, title, order)
	local c = Round(Frame({ Parent = parent, Name = title or "Card", BackgroundColor3 = T.Card, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = order }), 12)
	Edge(c, 0.86)
	Pad(c, 12, 16, 12, 16)
	Stack(c, 0)
	if not title then return c end
	local h = Frame({ Parent = c, Size = UDim2.new(1, 0, 0, 34), LayoutOrder = -1 })
	local tile = Round(Frame({ Parent = h, BackgroundColor3 = T.Raised, Position = UDim2.fromOffset(0, 2), Size = UDim2.fromOffset(24, 24) }), 6)
	Icon(App.CARD_ICONS[title] or Here.Icon or "info", tile, UDim2.fromOffset(4, 4))(T.Sub)
	if Here.Page and Here.Page ~= "Home" then table.insert(App.Index, { title, Here.Page, Here.Tab, c }) end
	local t = Label({ Parent = h, Text = title, Font = T.Bold, TextSize = 14, Position = UDim2.fromOffset(32, 0), Size = UDim2.new(0.6, -32, 0, 28) })
	local right = Frame({ Parent = h, AnchorPoint = Vector2.new(1, 0), Position = UDim2.fromScale(1, 0), Size = UDim2.new(0.6, 0, 0, 28) })
	Line(right, 8, true)
	return c, right, t
end
local function Split(parent, order) return Frame({ Parent = parent, BackgroundColor3 = T.Lift, BackgroundTransparency = 0.94, Size = UDim2.new(1, 0, 0, 1), LayoutOrder = order }) end
local function Note(parent, text, order)
	local l = Label({ Parent = parent, Text = text, Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 0), LayoutOrder = order })
	Pad(l, 5, 0, 5, 0)
	return l
end
local function Holder(parent, order, gap)
	local f = Frame({ Parent = parent, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = order })
	Stack(f, gap or 0)
	return f
end
-- buttons side by side, on a second line when they don't fit
local function Wrap(parent, order, gap)
	local f = Frame({ Parent = parent, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = order })
	local l = Line(f, gap or 8)
	pcall(function() l.Wraps = true end)
	Pad(f, 6, 0, 6, 0)
	return f
end
local function Empty(parent, title, body)
	Label({ Parent = parent, Text = title, Font = T.Bold, TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.new(1, 0, 0, 34), LayoutOrder = 1, TextYAlignment = Enum.TextYAlignment.Bottom })
	Label({ Parent = parent, Text = body, Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.new(1, 0, 0, 36), LayoutOrder = 2, TextYAlignment = Enum.TextYAlignment.Top })
end
-- title and description on the left, controls in the returned slot on the right. The words get whatever room the
-- controls leave them
local function Row(parent, title, desc, order, pic)
	local r = Frame({ Parent = parent, Size = UDim2.new(1, 0, 0, desc and 50 or 42), LayoutOrder = order })
	local x = 0
	if pic then
		Picture(r, pic, 34, { Position = UDim2.new(0, 0, 0.5, -17) })
		x = 46
	end
	local slot = Frame({ Parent = r, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.fromScale(1, 0.5), Size = UDim2.fromOffset(0, 30), AutomaticSize = Enum.AutomaticSize.X })
	Line(slot, 8, true)
	local t = Label({ Parent = r, Text = title, Position = UDim2.fromOffset(x, desc and 6 or 0), Size = UDim2.new(1, -x - 60, 0, desc and 19 or 42) })
	local d = desc and Label({ Parent = r, Text = desc, Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, Position = UDim2.fromOffset(x, 25), Size = UDim2.new(1, -x - 60, 0, 17) })
	slot:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
		local k = r.AbsoluteSize.Y / math.max(1, r.Size.Y.Offset)   -- the window's scale
		if k <= 0 then return end
		local room = -x - math.ceil(slot.AbsoluteSize.X / k) - (slot.AbsoluteSize.X > 0 and 12 or 0)
		t.Size = UDim2.new(1, room, 0, desc and 19 or 42)
		if d then d.Size = UDim2.new(1, room, 0, 17) end
	end)
	if Here.Page then table.insert(App.Index, { title, Here.Page, Here.Tab, r, desc }) end
	return slot, t, d, r
end
local function SwitchRow(parent, title, desc, key, order, after)
	local slot, t, d = Row(parent, title, desc, order)
	CfgSwitch(slot, key, after)
	return d, t
end
local function Fact(parent, key, value, order, color)
	local r = Frame({ Parent = parent, Size = UDim2.new(1, 0, 0, 32), LayoutOrder = order })
	Label({ Parent = r, Text = key, Font = T.Regular, TextColor3 = T.Sub, Size = UDim2.new(0.45, 0, 1, 0) })
	return Label({ Parent = r, Text = value or "", TextColor3 = color or T.Text, TextXAlignment = Enum.TextXAlignment.Right, Position = UDim2.fromScale(0.45, 0), Size = UDim2.fromScale(0.55, 1) })
end
local function SetFact(l, text, color)
	Say(l, text)
	l.TextColor3 = color or T.Text
end

--// ==========================================================
--// WINDOW
--// ==========================================================
local SIDE, HEAD, TABS = 196, 48, 44   -- the sidebar's width, the top bar's height, the tabs' height
App.SIZES = { { 972, 540 }, { 1180, 680 } }
local Win = Frame({ Parent = Root, Name = "Window", AnchorPoint = HALF, Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(972, 540), Visible = false })
local WinScale = New("UIScale", { Parent = Win })
-- Pane slides and shrinks when the window opens and closes; Surface is the window you see
local Pane = Frame({ Parent = Win, Name = "Pane", AnchorPoint = HALF, Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromScale(1, 1) })
local PaneScale = New("UIScale", { Parent = Pane })
local Surface = Round(Frame({ Parent = Pane, Name = "Surface", AnchorPoint = HALF, Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromScale(1, 1), BackgroundColor3 = T.White, ClipsDescendants = true, Active = true }), 16)
New("UIGradient", { Parent = Surface, Color = ColorSequence.new(T.WinTop, T.WinBot), Rotation = 90 })
Edge(Surface, 0.78)
local Back = Frame({ Parent = Surface, Name = "Backdrop", Size = UDim2.fromScale(1, 1), ClipsDescendants = true, ZIndex = 0 })
local Side = Frame({ Parent = Surface, Name = "Side", Size = UDim2.new(0, SIDE, 1, 0), ClipsDescendants = true })
local RailFill = Round(Frame({ Parent = Side, Name = "Fill", BackgroundColor3 = T.Rail, Size = UDim2.new(1, 16, 1, 0) }), 16)
local NavMark = Mark(Side, 9)
NavMark.Size = UDim2.new(1, -24, 0, 36)
Frame({ Parent = Surface, BackgroundColor3 = T.Lift, BackgroundTransparency = 0.94, Position = UDim2.fromOffset(SIDE - 1, 0), Size = UDim2.new(0, 1, 1, 0) })
local Head = Click({ Parent = Surface, Name = "Head", Position = UDim2.fromOffset(SIDE, 0), Size = UDim2.new(1, -SIDE, 0, HEAD) })
Frame({ Parent = Head, BackgroundColor3 = T.Lift, BackgroundTransparency = 0.94, Position = UDim2.new(0, 0, 1, -1), Size = UDim2.new(1, 0, 0, 1) })
do -- the light that runs along the top bar
	local lane = Frame({ Parent = Head, Name = "Sweep", Position = UDim2.new(0, 0, 1, -2), Size = UDim2.new(1, 0, 0, 2), ClipsDescendants = true })
	FX.Sweep = Frame({ Parent = lane, BackgroundColor3 = T.White, Position = UDim2.fromOffset(-140, 0), Size = UDim2.new(0, 140, 1, 0) })
	local key = NumberSequenceKeypoint.new
	Shade(FX.Sweep, "Flow").Transparency = NumberSequence.new({ key(0, 1), key(0.5, 0.35), key(1, 1) })
end
local Body = Frame({ Parent = Surface, Name = "Body", Position = UDim2.fromOffset(SIDE, HEAD), Size = UDim2.new(1, -SIDE, 1, -HEAD), ClipsDescendants = true })
local Title = Label({ Parent = Head, Text = "", Font = T.Bold, TextSize = 15, Position = UDim2.fromOffset(20, 0), Size = UDim2.new(0.4, 0, 1, 0) })
Flow(Title)
local Brand = Click({ Parent = Side, Name = "Brand", Size = UDim2.new(1, 0, 0, 64) })
Logo(Brand, 32, UDim2.fromOffset(20, 18))
Wordmark(Brand, 11, { Position = UDim2.fromOffset(62, 18), Size = UDim2.fromOffset(0, 16) })
Label({ Parent = Brand, Text = "v" .. VERSION, Font = T.Mono, TextSize = 11, TextColor3 = T.Muted, Position = UDim2.fromOffset(62, 36), Size = UDim2.new(1, -70, 0, 14) })
App.Slides = { { Brand, Brand.Position } }   -- slides in with the page list
-- the window's size on your screen (it always fits), and its place: pixels from the middle of the screen
function App.Fit()
	local vp, size = OV.ViewSize(), App.SIZES[Cfg.Zoomed and 2 or 1]
	WinScale.Scale = math.clamp(math.min(tonumber(Cfg.UIScale) or 1, (vp.X - 40) / size[1], (vp.Y - 40) / size[2]), 0.4, 1.5)
	local at = type(Cfg.WinPos) == "table" and Cfg.WinPos or {}
	local w, h = size[1] * WinScale.Scale, size[2] * WinScale.Scale
	-- the top bar always stays where you can grab it
	local x = OV.Number(at[1], -(vp.X + w) / 2 + 160, (vp.X + w) / 2 - 160, 0)
	local y = OV.Number(at[2], (h - vp.Y) / 2, (vp.Y + h) / 2 - 60, 0)
	Win.Position = UDim2.new(0.5, x, 0.5, y)
end
for _, handle in ipairs({ Head, Brand }) do
	Draggable(handle, function()
		local p = Win.Position
		return function(d) Win.Position = UDim2.new(0.5, p.X.Offset + d.X, 0.5, p.Y.Offset + d.Y) end, function()
			if Win.Position == p then return end
			App.WinMoved = os.clock()
			Cfg.WinPos = { math.floor(Win.Position.X.Offset + 0.5), math.floor(Win.Position.Y.Offset + 0.5) }
			Store.Save()
			App.Fit()
		end
	end)
end

-- double-click the top bar: bigger, or back to normal
do
	local last = -10
	Head.MouseButton1Click:Connect(function()
		local now = os.clock()
		if now - (App.WinMoved or -10) < 0.3 then last = -10 return end   -- that was a drag
		if now - last > 0.35 then last = now return end
		last = -10
		App.Zoom(not Cfg.Zoomed, true)
		Store.Save()
	end)
end

-- the animated background behind the window: Off, Stars, Snow or Bubbles
App.SCENES = { "Off", "Stars", "Snow", "Bubbles" }
do
	local bits = {}
	local KINDS = {   -- how many, smallest, biggest, speed (minus = up), how see-through
		Stars = { 46, 1, 2.4, -0.006, 0.35 }, Snow = { 38, 1.5, 4, 0.045, 0.45 }, Bubbles = { 22, 5, 15, -0.035, 0.86 },
	}
	function App.SetScene(kind)
		Clear(Back)
		bits = {}
		local k = KINDS[kind]
		-- cards turn darker and more solid while something moves behind them, so text stays easy to read
		T.Card[1], T.Card[2] = k and T.WinBot or T.Lift, k and 0.3 or 0.955
		T.Rail[2] = k and 0.25 or 0.55
		Theme.Prune()
		for card in pairs(Theme.Cards) do Fill(card, T.Card) end
		Fill(RailFill, T.Rail)
		if not k then return end
		local haze = Round(Frame({ Parent = Back, BackgroundColor3 = T.Accent, Size = UDim2.fromScale(1, 0.75) }), 16)
		New("UIGradient", { Parent = haze, Rotation = 90, Transparency = NumberSequence.new(0.86, 1) })
		Paint(haze, function() haze.BackgroundColor3 = T.Accent end)
		local rnd = Random.new()
		for i = 1, k[1] do
			local d = rnd:NextNumber(k[2], k[3])
			local f = Round(Frame({ Parent = Back, AnchorPoint = HALF, BackgroundColor3 = T.White, BackgroundTransparency = 1, Size = UDim2.fromOffset(d, d) }), "full")
			if i % 3 == 0 then Paint(f, function() f.BackgroundColor3 = T.Glow end) end
			table.insert(bits, { F = f, X = rnd:NextNumber(0.03, 0.97), Y = rnd:NextNumber(), V = k[4] * rnd:NextNumber(0.5, 1.4), P = rnd:NextNumber(0, 6.28), See = k[5] })
		end
		FX.Stir = true
	end
	FX.Steps[function(t, dt)
		if not App.Open or (Cfg.Calm and not FX.Stir) then return end
		FX.Stir = not Cfg.Calm   -- with Reduce motion on they're placed once and stay put
		for _, b in ipairs(bits) do
			if not Cfg.Calm then b.Y = (b.Y + b.V * dt) % 1 end
			local wave = Cfg.Calm and 0 or t
			b.F.Position = UDim2.fromScale(b.X + math.sin(wave * 0.4 + b.P) * 0.012, b.Y)
			b.F.BackgroundTransparency = b.See + (1 - b.See) * (0.5 + 0.5 * math.sin(wave * 1.3 + b.P)) * 0.85
		end
	end] = true
end

local function Scroll(parent, props)
	props.Parent, props.BackgroundTransparency, props.BorderSizePixel = parent, 1, 0
	props.CanvasSize, props.AutomaticCanvasSize, props.ScrollingDirection = UDim2.new(), Enum.AutomaticSize.Y, Enum.ScrollingDirection.Y
	props.ScrollBarThickness, props.ScrollBarImageColor3, props.ScrollBarImageTransparency = 4, T.Lift, 0.75
	return New("ScrollingFrame", props)
end
function App.ShowTab(p, tab)
	local moved = p.Tab ~= tab
	p.Tab = tab
	for name, t in pairs(p.Tabs) do
		t.Frame.Visible = name == tab
		if t.Btn then t.Btn.TextColor3 = name == tab and T.Text or T.Sub end
	end
	local t = p.Tabs[tab]
	if t.Btn then
		p.Pick(t.Btn)
		if Cfg.Tabs[p.Name] ~= tab then Cfg.Tabs[p.Name] = tab Store.Save() end
	end
	if moved and App.Open then   -- the new page rises into place
		t.Frame.Position = UDim2.fromOffset(0, p.Top + 10)
		Tween(t.Frame, M.Enter, { Position = UDim2.fromOffset(0, p.Top) })
	end
end
-- pages older versions had, and where they are now
App.MOVED = {
	Overview = { "Home" }, Replace = { "Automation", "Replace" }, ["Auto-replace"] = { "Automation", "Replace" }, Loadout = { "Automation", "Replace" },
	Abilities = { "Automation", "Abilities" }, Queue = { "Automation", "Upgrades" }, Upgrades = { "Automation", "Upgrades" }, Macro = { "Strategy", "Macro" }, Guides = { "Strategy", "Guides" },
	["Auto join"] = { "Strategy", "Guides" }, Players = { "Match", "Players" }, Profiles = { "Settings", "Profiles" }, About = { "Settings", "About" },
}
function App.Go(name, tab)
	if not App.Pages[name] then
		local to = App.MOVED[name]
		if to and App.Pages[to[1]] then name, tab = to[1], tab or to[2] else name, tab = App.NavList[1].Name, nil end
	end
	local p, moved = App.Pages[name], App.Page ~= name
	App.Page = name
	if Cfg.Page ~= name then
		Cfg.Page = name
		if Live.Lobby then Cfg.LobbyPage = name end
		Store.Save()
	end
	for n, q in pairs(App.Pages) do q.Frame.Visible = n == name end
	for _, n in pairs(App.Nav) do n.Paint() end
	Title.Text = name
	if tab and p.Tabs[tab] then App.ShowTab(p, tab) end
	local at = UDim2.fromOffset(12, App.Nav[name].Y)
	if NavMark.Visible and App.Open then Tween(NavMark, M.Slide, { Position = at }) else NavMark.Position = at end
	NavMark.Visible = true
	if moved and App.Open then
		p.Frame.Position = UDim2.fromOffset(0, 10)
		Tween(p.Frame, M.Enter, { Position = UDim2.new() })
	end
	if name == "Towers" and App.Open then pcall(App.Sync) end
	App.Refresh()
end
-- take you to one setting or card: its page and tab, scrolled into view and lit up for a moment
function App.Jump(name, tab, row)
	App.Go(name, tab)
	App.JumpN = (App.JumpN or 0) + 1
	if not row then return end
	local mine = App.JumpN
	task.spawn(function()
		task.wait()   -- the tab may have been hidden until now: its sizes settle first
		task.wait()
		local p = App.Pages[name]
		local sc = p and p.Tabs[p.Tab] and p.Tabs[p.Tab].Frame
		if mine ~= App.JumpN or not Live.Alive or not row.Parent or not row.Visible or not (sc and sc:IsA("ScrollingFrame")) then return end
		local top, high, room = row.AbsolutePosition.Y - sc.AbsolutePosition.Y, row.AbsoluteSize.Y, sc.AbsoluteSize.Y
		if top < 8 or top + high > room - 8 then
			Tween(sc, M.Open, { CanvasPosition = Vector2.new(0, math.max(0, sc.CanvasPosition.Y + top - (high < room * 0.7 and room * 0.2 or 12))) })
		end
		if row:FindFirstChildOfClass("UIListLayout") then   -- a card: its outline lights up
			local st = row:FindFirstChildOfClass("UIStroke")
			if not st then return end
			st.Color, st.Transparency = T.Edge, 0.1
			task.delay(1.1, function()
				if not row.Parent then return end
				st.Color = T.Lift
				Tween(st, M.Rise, { Transparency = 0.86 })
			end)
			return
		end
		local old = row:FindFirstChild("Lit")
		if old then old:Destroy() end
		local lit = Round(Frame({ Parent = row, Name = "Lit", BackgroundColor3 = T.Accent, BackgroundTransparency = 0.72, Position = UDim2.fromOffset(-8, 2), Size = UDim2.new(1, 16, 1, -4), ZIndex = 0 }), 8)
		task.delay(1.1, function()
			if not lit.Parent then return end
			Tween(lit, M.Rise, { BackgroundTransparency = 1 })
			task.delay(M.Rise.Time, function() lit:Destroy() end)
		end)
	end)
end
-- open the window on a page
function App.OpenOn(name, tab)
	App.Go(name, tab)
	App.SetOpen(true)
end
-- draw the overlay and whichever page is open (twice a second, and right after you change something)
function App.Refresh()
	if not App.Ready or not Live.Alive then return end
	if App.TipFor and not App.TipFor.Parent then App.HideTip() end   -- what it was about is gone
	local ok, err = pcall(App.UpdateOverlay)
	if not ok then App.Oops("overlay", err) end
	if not App.Open then return end
	local p = App.Pages[App.Page]
	local f = p and p.Update[p.Tab]
	if f then
		ok, err = pcall(f)
		if not ok then App.Oops("page " .. tostring(App.Page) .. " " .. tostring(p.Tab), err) end
	end
end
-- say what went wrong in the log, once (these run twice a second)
App.Said = {}
function App.Oops(where, err)
	local s = where .. ": " .. tostring(err)
	if App.Said[s] then return end
	App.Said[s] = true
	Con.Log("WARN", s)
end
-- tabs: a list of names, or nil for a page without tabs. Returns the page and the scrolling area of each tab
function App.AddPage(name, icon, tabs)
	local p = { Name = name, Tabs = {}, Update = {}, Top = tabs and TABS or 0 }
	App.Pages[name] = p
	p.Frame = Frame({ Parent = Body, Name = name, Size = UDim2.fromScale(1, 1), Visible = false })
	local out = {}
	if tabs then
		local bar = Frame({ Parent = p.Frame, Name = "Tabs", Position = UDim2.fromOffset(20, 0), Size = UDim2.new(1, -40, 0, TABS) })
		local mark = Mark(bar, 8)
		mark.Position, mark.Size = UDim2.fromOffset(0, 7), UDim2.fromOffset(0, 30)
		local row = Frame({ Parent = bar, Size = UDim2.fromScale(1, 1) })
		Line(row, 6)
		Frame({ Parent = p.Frame, BackgroundColor3 = T.Lift, BackgroundTransparency = 0.94, Position = UDim2.fromOffset(0, TABS - 1), Size = UDim2.new(1, 0, 0, 1) })
		local add, pick = Glide(bar, TABS, mark, M.Slide)
		p.Pick = pick
		for i, t in ipairs(tabs) do
			local b = Click({ Parent = row, Name = t, Text = t, TextSize = 13, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.fromOffset(0, 30), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = i })
			Pad(b, 0, 12, 0, 12)
			b.MouseEnter:Connect(function() b.TextColor3 = T.Text end)
			b.MouseLeave:Connect(function() if p.Tab ~= t then b.TextColor3 = T.Sub end end)
			b.MouseButton1Click:Connect(function() App.ShowTab(p, t) App.Refresh() end)
			add(b)
			p.Tabs[t] = { Btn = b }
			table.insert(App.Index, { t, name, t })
		end
	end
	for i, t in ipairs(tabs or { "Main" }) do
		local sc = Scroll(p.Frame, { Name = t .. "Scroll", Position = UDim2.fromOffset(0, p.Top), Size = UDim2.new(1, 0, 1, -p.Top), Visible = false })
		Pad(sc, 16, 20, 20, 20)
		Stack(sc, 12)
		p.Tabs[t] = p.Tabs[t] or {}
		p.Tabs[t].Frame = sc
		out[i] = sc
	end
	local item, hover = { Name = name, Y = 70 + #App.NavList * 39 }, false
	local b = Click({ Parent = Side, Name = name, Position = UDim2.fromOffset(12, item.Y), Size = UDim2.new(1, -24, 0, 36) })
	item.Inner = Frame({ Parent = b, Size = UDim2.fromScale(1, 1) })
	local setIcon = Icon(icon, item.Inner, UDim2.new(0, 12, 0.5, -8))
	local l = Label({ Parent = item.Inner, Text = name, TextSize = 13, Position = UDim2.fromOffset(40, 0), Size = UDim2.new(1, -84, 1, 0) })
	item.Label = l
	local badge = Pill(item.Inner, "", T.Sub)
	badge.AnchorPoint, badge.Position, badge.Visible = Vector2.new(1, 0.5), UDim2.new(1, -8, 0.5, 0), false
	function item.Paint()
		local sel = App.Page == name
		l.TextColor3 = sel and T.Text or (hover and T.Sub or T.Muted)
		setIcon(sel and T.Glow or (hover and T.Sub or T.Nav))
	end
	function item.Badge(text, color)
		badge.Visible = text ~= nil
		if text then SetPill(badge, text, color or T.Sub) end
	end
	Paint(b, item.Paint)
	b.MouseEnter:Connect(function() hover = true item.Paint() end)
	b.MouseLeave:Connect(function() hover = false item.Paint() end)
	b.MouseButton1Click:Connect(function() App.Go(name) end)
	App.Nav[name] = item
	table.insert(App.NavList, item)
	local last = Cfg.Tabs[name]
	App.ShowTab(p, tabs and (table.find(tabs, last) and last or tabs[1]) or "Main")
	table.insert(App.Index, { name, name })
	Here.Page, Here.Tab, Here.Icon = name, tabs and tabs[1] or nil, icon
	return p, out
end
-- is this point on something of Eleven's? (input positions may or may not count Roblox's top bar, so both are checked)
function App.Inside(g, pos)
	if not (g and g.Visible and g.Parent) then return false end
	local inset = Vector2.new(0, 0)
	pcall(function() inset = S.GuiService:GetGuiInset() end)
	local p, sz = g.AbsolutePosition, g.AbsoluteSize
	for _, q in ipairs({ pos, pos + inset }) do
		if q.X >= p.X and q.X <= p.X + sz.X and q.Y >= p.Y and q.Y <= p.Y + sz.Y then return true end
	end
	return false
end
function App.OverEleven(pos)
	if OV.Editing or App.Booting then return true end
	if App.Open and App.Inside(Win, pos) then return true end
	if App.Inside(App.Prompt, pos) then return true end
	if not App.HudOff and App.Inside(App.Launch, pos) then return true end
	for _, w in ipairs(OV.List) do
		if w.F.Visible and not (App.HudOff and w.Gui == Hud) and App.Inside(w.F, pos) then return true end
	end
	return false
end

--// ----------------------------------------------------------
--// SHARED READINGS  (what several pages show)
--// ----------------------------------------------------------
function App.LevelText(lv)
	if lv == nil then return "–" end
	return (string.gsub(tostring(lv), "%s*|%s*", " · "))
end
function App.FindEntry(m)
	for _, x in ipairs(Reg.List) do if x.M == m then return x end end
	return nil
end
-- what auto-replace is busy with
function App.ARWork()
	local work = {}
	for _, q in ipairs(AR.Queue) do
		table.insert(work, { Name = q.Name, Why = q == AR.Placing and "placing" or (q.Why or "waiting"), Busy = q == AR.Placing })
	end
	for job in pairs(AR.UpJobs) do table.insert(work, { Name = job.Name, Why = job.Why == "upgrading" and "upgrading" or job.Why, Busy = job.Why == "upgrading", Up = true }) end
	return work
end
function App.MineCount()
	local mine, hashed = 0, 0
	for _, e in ipairs(Reg.List) do
		if e.Mine and not e.Blocked then
			mine += 1
			if e.Hash ~= nil then hashed += 1 end
		end
	end
	return mine, hashed
end
function App.NextAbility()
	local soon, any, ready = math.huge, false, 0
	local groups = AB.Collect()
	for _, g in ipairs(groups) do
		if (g.Auto or (g.Aim and AA.Tpl(g.Key) and not AA.Broken[g.Key])) and AB.Allowed(g.Key) then
			any = true
			for _, ab in ipairs(g.Items) do
				if AB.Ready(ab) then ready += 1 else soon = math.min(soon, AB.Cooldown(ab)) end
			end
		end
	end
	return any, ready, soon, groups
end
-- "ready" / "8s" / "teach it" for a group of the same ability
function App.AbilityState(g)
	if g.Aim == "manual" then return "yours", T.Muted end
	if g.Aim then
		if AA.Teaching and AA.Teaching.Key == g.Key then return "teaching", T.Warn end
		if not AA.Tpl(g.Key) then return "teach it", T.Warn end
		if AA.Broken[g.Key] then return "stopped", T.Bad end
	end
	if not g.Auto and not g.Aim then return "aim it", T.Muted end
	if not AB.Allowed(g.Key) then return "off", T.Muted end
	local ready, soonest = 0, math.huge
	for _, ab in ipairs(g.Items) do
		if AB.Ready(ab) then ready += 1 else soonest = math.min(soonest, AB.Cooldown(ab)) end
	end
	if ready > 0 then return "ready", T.Good end
	if soonest < math.huge and soonest > 0 then return math.ceil(soonest) .. "s", T.Warn end
	return "not now", T.Muted
end
-- what auto-replace / auto-ability do when switched
App.SwitchAfter.AutoReplace = function(v)
	if v then
		if not Hash.InstallSpy() then App.Flash("No remote hook on this executor - only towers seen at low health get replaced", T.Warn) end
		App.Flash(AR.Tpl and "Auto-replace is on" or "Auto-replace is on. Place one tower by hand so it learns how.", T.Good)
	else
		for _, q in ipairs(AR.Queue) do q.Cancelled = true end
		AR.Queue = {}
		App.Flash("Auto-replace is off", T.Sub)
	end
end
App.SwitchAfter.AutoAbility = function(v) App.Flash(v and "Auto-ability is on" or "Auto-ability is off", v and T.Good or T.Sub) end
App.SwitchAfter.AutoSkip = function(v)
	VS.Done = {}
	App.Flash(v and "Auto skip is on" or "Auto skip is off", v and T.Good or T.Sub)
end
App.SwitchAfter.UpgradeQueue = function(v)
	local n = #UQ.List
	App.Flash((v and "Upgrade queue is on" or "Upgrade queue is paused") .. (n > 0 and ("  ·  " .. U.Plural(n, "tower") .. " in it") or ""), v and T.Good or T.Sub)
end
-- take towers off the upgrade queue, with a way back. which: one hash, or nil for all of them
function App.Unqueue(which)
	local gone = {}
	for i, q in ipairs(UQ.List) do if which == nil or Hash.Same(q.Hash, which) then table.insert(gone, { i, q }) end end
	if #gone == 0 then return end
	for _, x in ipairs(gone) do UQ.Remove(x[2].Hash) end
	App.QTarget, App.QFor = nil, nil
	local one = #gone == 1 and gone[1][2]
	App.Flash(one and ("Took " .. one.Name .. " #" .. tostring(one.Hash) .. " off the upgrade queue") or ("Cleared the upgrade queue (" .. #gone .. " towers)"), T.Sub, { "Undo", function()
		for _, x in ipairs(gone) do   -- back where they were, unless you've queued them again since
			if not UQ.Find(x[2].Hash) then table.insert(UQ.List, math.min(x[1], #UQ.List + 1), x[2]) end
		end
		App.QTarget, App.QFor = nil, nil
	end })
	App.Refresh()
end
-- camera on this tower, or back to you if it's there already
function App.ToggleFocus(m)
	if not m then return end
	if App.Focused == m then App.Unfocus() else App.Focus(m) end
	App.Refresh()
end

--// ==========================================================
--// PAGE: HOME
--// ==========================================================
App.NEWS = {
	"Guides can buy their own upgrades, each tower as soon as you place it: the switch is on the guide card and on Strategy › Guides",
	"Auto-replace brings every tower back to its full level, also when several die at once or right after an upgrade",
	"Search takes you to the setting itself and lights it up. Ctrl+F opens it, ↑ ↓ and Enter pick a result",
	"Keys for auto-replace, auto-ability, auto skip, the upgrade queue and the overlay: Settings › General › Keyboard",
	"Undo when you clear the queue, a goal or the activity list, and in Edit layout (Ctrl+Z)",
	"Point at a tower in the rail to light it up on the map. Right-click a tower to put the camera on it",
}
App.ACT_COLORS = { replaced = "Good", died = "Bad", sold = "Sub", upgraded = "Accent", ability = "Info", warn = "Warn", info = "Muted" }
if not Live.Lobby then
	local p, scs = App.AddPage("Home", "home")
	local sc = scs[1]
	local hello = Round(Frame({ Parent = sc, BackgroundColor3 = T.Card, Size = UDim2.new(1, 0, 0, 72), LayoutOrder = 0 }), 12)
	Edge(hello, 0.86)
	Ring(Face(hello, 44, UDim2.fromOffset(16, 14)), 2)
	local hi = Label({ Parent = hello, Text = "Welcome back, " .. LP.DisplayName, Font = T.Bold, TextSize = 16, Position = UDim2.fromOffset(76, 0), Size = UDim2.new(0.65, -76, 1, 0) })
	Flow(hi, 0.8)
	local pills = Frame({ Parent = hello, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -16, 0.5, 0), Size = UDim2.new(0.5, 0, 0, 22) })
	Line(pills, 6, true)
	local link = Pill(pills, "Starting", T.Warn, 1)

	local top = Frame({ Parent = sc, Size = UDim2.new(1, 0, 0, 108), LayoutOrder = 2 })
	Grid(top, UDim2.new(0.5, -6, 1, 0), 12)
	local function tiles(card, names)
		local f = Frame({ Parent = card, Size = UDim2.new(1, 0, 0, 48), LayoutOrder = 1 })
		Grid(f, UDim2.new(1 / #names, -8, 1, 0), 8)
		local out = {}
		for i, name in ipairs(names) do
			local c = Frame({ Parent = f, LayoutOrder = i })
			Label({ Parent = c, Text = name, Font = T.Regular, TextSize = 11, TextColor3 = T.Muted, Position = UDim2.fromOffset(0, 2), Size = UDim2.new(1, 0, 0, 15) })
			out[i] = Label({ Parent = c, Text = "–", Font = T.Bold, TextSize = 15, Position = UDim2.fromOffset(0, 17), Size = UDim2.new(1, 0, 0, 21) })
		end
		return out
	end
	local over = tiles(Card(top, "Match overview", 1), { "Wave", "Cash", "Base health", "Towers" })
	local setBase, baseBar = Progress(over[3].Parent, { Position = UDim2.new(0, 0, 1, -5), Size = UDim2.new(1, -10, 0, 4) })
	local sess = tiles(Card(top, "Session", 2), { "Map", "Profile", "Running for" })

	local two = Frame({ Parent = sc, Size = UDim2.new(1, 0, 0, 264), LayoutOrder = 3 })
	Grid(two, UDim2.new(0.5, -6, 1, 0), 12)
	local q = Card(two, "Automation", 1)
	local function auto(i, title, key, tab)
		local slot, _, d = Row(q, title, "", i)
		CfgSwitch(slot, key)
		-- clicking the words opens the page it belongs to
		local hit = Click({ Parent = d.Parent, Name = "Open", Size = UDim2.new(1, -60, 1, 0) })
		hit.MouseButton1Click:Connect(function() App.Go("Automation", tab) end)
		return d
	end
	local dR = auto(1, "Auto-replace", "AutoReplace", "Replace")
	local dA = auto(2, "Auto-ability", "AutoAbility", "Abilities")
	local dU = auto(3, "Upgrade queue", "UpgradeQueue", "Upgrades")
	local dS = auto(4, "Auto skip", "AutoSkip", "Skip")

	local a, aRight = Card(two, "Recent activity", 2)
	local wipe = Button(aRight, "Clear", "ghost", 1, function()
		if #Con.Activity == 0 then return end
		local old = table.clone(Con.Activity)
		table.clear(Con.Activity)
		Con.Rev += 1
		App.Flash("Cleared the activity list", T.Sub, { "Undo", function()
			for _, e in ipairs(old) do if #Con.Activity < 40 then table.insert(Con.Activity, e) end end
			Con.Rev += 1
		end })
		App.Refresh()
	end)
	local feed = Scroll(a, { Name = "Feed", Size = UDim2.new(1, 8, 0, 204), LayoutOrder = 1 })
	Stack(feed, 0)

	local acts = Frame({ Parent = sc, Size = UDim2.new(1, 0, 0, 62), LayoutOrder = 4 })
	Grid(acts, UDim2.new(0.25, -9, 1, 0), 12)
	local function quick(i, text, icon, cb)
		local b = Round(Click({ Parent = acts, Name = text, BackgroundColor3 = T.Card, LayoutOrder = i }), 12)
		local st = Edge(b, 0.86)
		Icon(icon, b, UDim2.new(0.5, -8, 0, 13))(T.Text)
		local l = Label({ Parent = b, Text = text, Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Center, Position = UDim2.fromOffset(0, 36), Size = UDim2.new(1, 0, 0, 17) })
		b.MouseEnter:Connect(function() Fill(b, T.Hover) st.Color = T.Edge Tween(st, M.Fast, { Transparency = 0.4 }) end)
		b.MouseLeave:Connect(function() Fill(b, T.Card) st.Color = T.Lift Tween(st, M.Fast, { Transparency = 0.86 }) end)
		b.MouseButton1Click:Connect(function() U.Safe(text, cb, l) end)
		return l
	end
	local recL = quick(1, "Record match", "auto", function() App.Go("Strategy", "Macro") App.ToggleRecord() end)
	quick(2, "Open a guide", "strategy", function() App.Go("Strategy", "Guides") end)
	quick(3, "Edit layout", "layout", function() OV.Edit(true) end)
	quick(4, "Go to lobby", "exit", function(l) App.BackToLobby(function(text) l.Text = text end) end)
	if not Store.Had then Cfg.NewsSeen = VERSION end   -- all of it is new to you
	if Cfg.NewsSeen ~= VERSION then
		local log, logRight = Card(sc, "New in " .. VERSION, 1)
		Button(logRight, "Got it", "ghost", 1, function()
			Cfg.NewsSeen = VERSION
			Store.Save()
			log.Visible = false
			App.Flash("You can read it again in Settings › About", T.Sub)
		end)
		for i, line in ipairs(App.NEWS) do Note(log, "•   " .. line, i) end
	end

	p.Update.Main = function()
		local d = App.Data
		local hasList, hook = Hash.HasList(), AR.Hooked()
		SetPill(link, hasList and (hook and "Connected" or "No remote hook") or "Looking for the tower list", (hasList and hook) and T.Good or T.Warn)
		Say(over[1], d.Wave ~= nil and tostring(d.Wave) or "–")
		Say(over[2], d.Cash ~= nil and ("$" .. U.Short(d.Cash)) or "–")
		local f = d.Hp and d.Max and d.Max > 0 and math.clamp(d.Hp / d.Max, 0, 1) or nil
		Say(over[3], f and (math.floor(f * 100 + 0.5) .. "%") or (d.Hp and U.Short(d.Hp) or "–"))
		baseBar.Visible = f ~= nil
		if f then setBase(f, U.HealthColor(f)) end
		local mine = App.MineCount()
		Say(over[4], tostring(mine))
		local map, prof = SR.MapName(), Prof.Get()
		Say(sess[1], map ~= SR.UNKNOWN and map or "Not found yet")
		Say(sess[2], prof and prof.Name or "Main")
		local secs = math.floor(os.clock() - Live.Start)
		Say(sess[3], secs >= 3600 and string.format("%d:%02d:%02d", secs // 3600, secs % 3600 // 60, secs % 60) or string.format("%d:%02d", secs // 60, secs % 60))
		if not App.LobbyLeaving then Say(recL, SR.Recording and "Stop recording" or "Record match") end

		local work = App.ARWork()
		Say(dR, not Cfg.AutoReplace and "Off  ·  dead towers stay gone" or (work[1] and (work[1].Name .. "  ·  " .. tostring(work[1].Why) .. (#work > 1 and ("  ·  " .. (#work - 1) .. " more") or ""))
			or (AR.Tpl and ("Watching " .. U.Plural(mine, "tower")) or "Place one tower by hand so it learns how")))
		local any, ready, soon = App.NextAbility()
		Say(dA, not Cfg.AutoAbility and "Off  ·  you use abilities yourself" or (not any and "None it can use on your towers" or (ready > 0 and (ready .. " ready now") or ((soon < math.huge and soon > 0) and ("Next ready in " .. math.ceil(soon) .. "s") or "Waiting"))))
		Say(dU, #UQ.List == 0 and "Nothing queued" or (U.Plural(#UQ.List, "tower") .. " queued" .. (Cfg.UpgradeQueue and "" or "  ·  paused")))
		Say(dS, Cfg.AutoSkip and tostring(VS.Why or "On") or "Off  ·  you vote yourself")
		wipe.Visible = #Con.Activity > 0
		Redraw(feed, Con.Rev .. T.AccentName, function(h)
			feed.ScrollingEnabled = #Con.Activity > 7   -- otherwise the wheel scrolls the page
			if #Con.Activity == 0 then Empty(h, "Nothing yet", "Replacements, deaths, upgrades and abilities show here.") end
			for i, e in ipairs(Con.Activity) do
				local r = Frame({ Parent = h, Size = UDim2.new(1, -12, 0, 28), LayoutOrder = i })
				Label({ Parent = r, Text = e.Clock, Font = T.Regular, TextSize = 11, TextColor3 = T.Muted, Size = UDim2.new(0, 38, 1, 0) })
				Round(Frame({ Parent = r, BackgroundColor3 = T[App.ACT_COLORS[e.Kind] or "Muted"], Position = UDim2.new(0, 42, 0.5, -3), Size = UDim2.fromOffset(6, 6) }), "full")
				local l = Label({ Parent = r, Text = e.Text, Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Position = UDim2.fromOffset(58, 0), Size = UDim2.new(1, -58, 1, 0) })
				-- cut off: point at it to read all of it
				Tip(r, function() return (utf8.len(e.Text) or #e.Text) * 6 * WinScale.Scale > l.AbsoluteSize.X and e.Text or nil end)
			end
		end)
	end
end

--// ==========================================================
--// PAGE: TOWERS  (cards; pick one and everything about it opens on the right)
--// ==========================================================
App.Query = ""
App.SORTS = {
	Name = function(a, b) if a.Name ~= b.Name then return a.Name < b.Name end return tostring(a.Hash) < tostring(b.Hash) end,
	Level = function(a, b)
		local x, y = AR.ParseLevel(a.Level), AR.ParseLevel(b.Level)
		local sx, sy = 0, 0
		for _, v in ipairs(x or {}) do sx += v end
		for _, v in ipairs(y or {}) do sy += v end
		if sx ~= sy then return sx > sy end
		return a.Name < b.Name
	end,
	Stats = function(a, b)
		local function score(e)
			return (AB.Num(e.Obj, "DamageDealt") or 0) + (AB.Num(e.Obj, "CashEarned") or 0) * 4 + (AB.Num(e.Obj, "HealingDealt") or 0) * 4
		end
		local x, y = score(a), score(b)
		if x ~= y then return x > y end
		return a.Name < b.Name
	end,
}
if not Live.Lobby then
	local p = App.AddPage("Towers", "towers")
	p.Tabs.Main.Frame:Destroy()
	local all = Frame({ Parent = p.Frame, Size = UDim2.fromScale(1, 1) })
	p.Tabs.Main.Frame = all
	local INSP = 286
	local top = Frame({ Parent = all, Position = UDim2.fromOffset(20, 14), Size = UDim2.new(1, -40, 0, 30) })
	Line(top, 10)
	Label({ Parent = top, Text = "Sort by", Font = T.Regular, TextColor3 = T.Muted, Size = UDim2.fromOffset(0, 30), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = 1 })
	App.SetSort = Choice(top, { "Hash", "Name", "Level", "Stats" }, Cfg.Sort, 2, function(v) Cfg.Sort = v Store.Save() App.Refresh() end)
	local search = Field(top, "Name or #hash", "", 150, 3)
	search:GetPropertyChangedSignal("Text"):Connect(function() App.Query = string.lower(search.Text) App.Refresh() end)
	local grid = Scroll(all, { Position = UDim2.fromOffset(18, 54), Size = UDim2.new(1, -30, 1, -54) })
	Pad(grid, 2, 10, 20, 2)
	local cells = Grid(grid, UDim2.new(0.25, -8, 0, 146), 10)
	local none = Label({ Parent = all, Text = "", Font = T.Regular, TextColor3 = T.Muted, TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Center, Position = UDim2.new(0, 40, 0, 120), Size = UDim2.new(1, -80, 0, 60), Visible = false })
	local insp = Round(Frame({ Parent = all, BackgroundColor3 = T.Card, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -20, 0, 14), Size = UDim2.new(0, INSP, 1, -34), Visible = false }), 12)
	Edge(insp, 0.86)
	local inner = Scroll(insp, { Size = UDim2.fromScale(1, 1) })
	Pad(inner, 14, 14, 14, 14)
	Stack(inner, 0)

	local ids, count = setmetatable({}, { __mode = "k" }), 0
	local function id(m)
		if not ids[m] then count += 1 ids[m] = count end
		return ids[m]
	end
	local cards, live = {}, {}

	local function section(text, order)
		Split(inner, order)
		Label({ Parent = inner, Text = text, Font = T.Bold, Size = UDim2.new(1, 0, 0, 36), LayoutOrder = order + 1, TextYAlignment = Enum.TextYAlignment.Bottom })
	end
	-- one tower: what it is, buying its next levels, its abilities, the upgrade queue, auto-replace and the camera
	local function drawInspector(e)
		live = { Up = {}, Ab = {} }
		local m, lv, mine = e.M, AR.ParseLevel(e.Level), e.Mine and true or false
		local h = Frame({ Parent = inner, Size = UDim2.new(1, 0, 0, 58), LayoutOrder = 1 })
		Picture(h, e.Name, 46)
		Round(Frame({ Parent = h, BackgroundColor3 = e.Color or T.Muted, Position = UDim2.fromOffset(0, 50), Size = UDim2.fromOffset(46, 3) }), "full")
		Label({ Parent = h, Text = e.Name, Font = T.Bold, TextSize = 14, Position = UDim2.fromOffset(58, 4), Size = UDim2.new(1, -84, 0, 20) })
		Label({ Parent = h, Text = (e.Hash ~= nil and ("#" .. tostring(e.Hash)) or "No hash") .. "  ·  " .. App.LevelText(e.Level) .. (mine and "" or ("  ·  " .. (e.Owner and (e.Owner.DisplayName .. "'s") or "not yours"))),
			Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, Position = UDim2.fromOffset(58, 25), Size = UDim2.new(1, -58, 0, 17) })
		local x = Round(Click({ Parent = h, Name = "Close", BackgroundColor3 = T.Raised, AnchorPoint = Vector2.new(1, 0), Position = UDim2.fromScale(1, 0), Size = UDim2.fromOffset(24, 24) }), "full")
		Icon("close", x, UDim2.fromOffset(4, 4))(T.Sub)
		x.MouseButton1Click:Connect(function() App.CloseInspector() end)
		local acts = Wrap(inner, 2)
		Button(acts, App.Focused == m and "Camera back" or "Focus camera", "primary", 1, function()
			if App.Focused and App.Focused == App.Sel then App.Unfocus() else App.Focus(App.Sel) end
			App.Refresh()
		end)
		Button(acts, "Copy hash", nil, 2, function()
			if App.SelEntry and App.SelEntry.Hash ~= nil then U.Copy(tostring(App.SelEntry.Hash)) else App.Flash("This tower has no hash yet", T.Warn) end
		end)
		live.Dmg, live.Cash, live.Heal, live.Hp = Fact(inner, "Damage dealt", "", 3), Fact(inner, "Cash earned", "", 4), Fact(inner, "Healing done", "", 5), Fact(inner, "Health", "", 6)
		if mine then
			if e.Hash ~= nil and lv then
				section("Upgrade now", 10)
				for path = 1, #lv do
					local slot, _, d = Row(inner, "Path " .. path, "", 11 + path)
					local b = Button(slot, "", nil, 1, function() App.CardUpgrade(e.Hash, path) end)
					live.Up[path] = { D = d, B = b }
				end
			end
			local abs = AB.List(e.Obj)
			if #abs > 0 then
				section("Abilities", 30)
				for i, a in ipairs(abs) do
					local slot, _, d = Row(inner, a.Name, "", 31 + i)
					table.insert(live.Ab, { A = a, D = d, B = Button(slot, "", nil, 1, function() App.CardAbility(a) end) })
				end
			end
			section("Auto-replace", 50)
			local slot, _, d = Row(inner, "Replace when it dies", "", 52)
			live.Rep = d
			Switch(slot, AR.Allowed(e.Name), function(v) App.AllowTower(e.Name, v) end)
			if e.Hash ~= nil and lv then
				section("Upgrade queue", 60)
				local q = UQ.Find(e.Hash)
				if not (App.QFor ~= nil and Hash.Same(App.QFor, e.Hash)) then
					App.QFor = e.Hash
					App.QTarget = q and table.clone(q.Target) or nil
				end
				local want = App.QTarget or {}
				for path = 1, #lv do want[path] = math.max(want[path] or (q and q.Target[path]) or lv[path], lv[path]) end
				App.QTarget = want
				for path = 1, #lv do
					local s = Row(inner, "Path " .. path, nil, 61 + path)
					Label({ Parent = s, Text = lv[path] .. "  →", Font = T.Regular, TextColor3 = T.Muted, Size = UDim2.fromOffset(0, 30), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = 1 })
					local n
					local function show(by)
						want[path] = math.clamp(want[path] + by, lv[path], lv[path] + 10)
						n.Text, n.TextColor3 = tostring(want[path]), want[path] > lv[path] and T.Glow or T.Text
					end
					Button(s, "-", nil, 2, function() show(-1) end)
					n = Label({ Parent = s, Text = "", Font = T.Bold, TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.fromOffset(18, 30), LayoutOrder = 3 })
					Button(s, "+", nil, 4, function() show(1) end)
					show(0)
				end
				local foot = Wrap(inner, 70)
				Button(foot, q and "Update" or "Add to queue", "primary", 1, function()
					local ok, res = UQ.Add(App.SelEntry, App.QTarget or {})
					if ok then
						App.Flash((res == "updated" and "Changed: " or "Queued: ") .. e.Name .. " #" .. tostring(e.Hash) .. " to " .. UQ.Text(UQ.Find(e.Hash).Target), T.Good)
					else
						App.Flash(res, T.Warn)
					end
					App.Refresh()
				end)
				if q then
					Button(foot, "Remove", "danger", 2, function() App.Unqueue(e.Hash) end)
				end
				live.Q = Note(inner, "", 71)
			end
		end
		section("More", 80)
		local more = Wrap(inner, 82)
		Button(more, "Track folder", nil, 1, function() App.TrackFolder(App.Sel) end)
		Button(more, App.InspDetails and "Hide details" or "Details", nil, 2, function() App.InspDetails = not App.InspDetails App.Refresh() end)
		if not App.InspDetails then return end
		local n = 90
		local function fact(k, v)
			n += 1
			Fact(inner, tostring(k), tostring(v), n, Hash.KeyLike(tostring(k)) and T.Glow or nil)
		end
		fact("Found by", e.Src)
		fact("Folder", m.Parent and m.Parent.Name or "–")
		for k, v in pairs(m:GetAttributes()) do fact(k, U.Fmt(v)) end
		for _, c in ipairs(m:GetChildren()) do
			if c:IsA("ValueBase") then
				local ok, v = pcall(function() return c.Value end)
				fact(c.Name, ok and U.Fmt(v) or "?")
			end
		end
		if type(e.Obj) == "table" then
			local c = 0
			for k, v in next, e.Obj do
				c += 1
				if c > 24 then fact("…", "") break end
				fact(k, U.Fmt(v))
			end
		end
		n += 1
		Note(inner, m:GetFullName(), n)
	end
	local function updateInspector(e)
		local cash, lv = App.Data.Cash, AR.ParseLevel(e.Level) or {}
		for path, u in pairs(live.Up) do
			local cost, cur = AR.UpCost(e.Obj, e.Name, path), lv[path] or 0
			local can = cost and (cash == nil or cash >= cost)
			Say(u.D, cost and (cur .. "  →  " .. (cur + 1) .. (can and "" or ("  ·  $" .. U.Short(math.ceil(cost - cash)) .. " short"))) or (cur .. "  ·  max"))
			Say(u.B, App.Buying(e.Hash, path) and "Buying…" or (cost and ((can and "Buy  $" or "$") .. U.Short(cost)) or "–"))
			u.B.TextColor3 = can and T.Good or T.Muted
		end
		for _, a in ipairs(live.Ab) do
			local text, state, col = "–", "not usable right now", T.Muted
			if not a.A.Auto then
				state = "aimed: use it in the game"
			elseif AB.Ready(a.A.Ab) then
				text, state, col = "Use", "ready", T.Good
			else
				local cd = AB.Cooldown(a.A.Ab)
				if cd > 0 then text, state = math.ceil(cd) .. "s", "cooling down" end
			end
			Say(a.B, text)
			Say(a.D, state)
			a.B.TextColor3 = col
		end
		if live.Rep then Say(live.Rep, Cfg.AutoReplace and ("Every " .. e.Name .. " you place") or "Auto-replace itself is off") end
		if live.Q then
			local q, i = UQ.Find(e.Hash)
			Say(live.Q, q and string.format("Number %d in the queue, to %s  ·  %s%s", i, UQ.Text(q.Target), tostring(q.Why or "waiting"), Cfg.UpgradeQueue and "" or " (queue is paused)")
				or "Pick the levels you want and Eleven buys them as soon as you can afford them.")
		end
		local d, c, h = AB.Num(e.Obj, "DamageDealt"), AB.Num(e.Obj, "CashEarned"), AB.Num(e.Obj, "HealingDealt")
		Say(live.Dmg, d and U.Short(d) or "–")
		Say(live.Cash, c and ("$" .. U.Short(c)) or "–")
		Say(live.Heal, h and U.Short(h) or "–")
		local okH, hp, max = pcall(Hash.Health, e.Obj, e.M)
		if okH and hp then
			local f = max and max > 0 and hp / max or nil
			SetFact(live.Hp, f and (U.Short(hp) .. " / " .. U.Short(max)) or U.Short(hp), f and U.HealthColor(f) or nil)
		else
			SetFact(live.Hp, "–")
		end
	end

	p.Update.Main = function()
		local list, total, mine, keys = {}, 0, 0, {}
		for _, e in ipairs(Reg.List) do
			if not e.Blocked then
				total += 1
				if e.Mine then
					mine += 1
					local q = App.Query
					if q == "" or string.find(string.lower(e.Name), q, 1, true) or string.find("#" .. string.lower(tostring(e.Hash)), q, 1, true) then
						table.insert(list, e)
						table.insert(keys, string.format("%06d%s", id(e.M), e.Name))
					end
				end
			end
		end
		if App.SORTS[Cfg.Sort] then pcall(table.sort, list, App.SORTS[Cfg.Sort]) end
		table.sort(keys)
		Redraw(grid, tostring(Cfg.TowerPics) .. table.concat(keys, "|"), function()
			cards, App.Hover = {}, nil
			for _, e in ipairs(list) do
				local b = Round(Click({ Parent = grid, Name = "Tower", BackgroundColor3 = T.Card }), 12)
				local c = { E = e, B = b, Stroke = Edge(b, 0.86) }
				-- the colour of its tag and outline on the map
				c.Dot = Round(Frame({ Parent = b, BackgroundColor3 = e.Color or T.Muted, Position = UDim2.fromOffset(12, 12), Size = UDim2.fromOffset(8, 8) }), "full")
				-- in the upgrade queue
				c.Queued = Frame({ Parent = b, Name = "Queued", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -10, 0, 9), Size = UDim2.fromOffset(16, 16), Visible = false })
				local tint = Icon("queue", c.Queued)
				Paint(c.Queued, function() tint(T.Glow) end)
				Picture(b, e.Name, 54, { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 12) })
				Label({ Parent = b, Text = e.Name, TextXAlignment = Enum.TextXAlignment.Center, Position = UDim2.fromOffset(6, 71), Size = UDim2.new(1, -12, 0, 18) })
				c.Sub = Label({ Parent = b, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Muted, TextXAlignment = Enum.TextXAlignment.Center, Position = UDim2.fromOffset(6, 89), Size = UDim2.new(1, -12, 0, 15) })
				c.Stat = Label({ Parent = b, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Center, Position = UDim2.fromOffset(6, 106), Size = UDim2.new(1, -12, 0, 15) })
				c.Hp, c.Bar = Progress(b, { Position = UDim2.new(0, 14, 1, -14), Size = UDim2.new(1, -28, 0, 4) })
				-- pointing at a card lights its tower up on the map
				b.MouseEnter:Connect(function() Fill(b, T.Hover) App.Hover = c.E.M Reg.Dirty = true end)
				b.MouseLeave:Connect(function()
					Fill(b, T.Card)
					if App.Hover == c.E.M then App.Hover = nil Reg.Dirty = true end
				end)
				b.MouseButton1Click:Connect(function() if App.Sel == c.E.M then App.CloseInspector() else App.Inspect(c.E.M) end end)
				b.MouseButton2Click:Connect(function() App.ToggleFocus(c.E.M) end)
				cards[e.M] = c
			end
		end)
		for i, e in ipairs(list) do
			local c = cards[e.M]
			if c then
				c.E = e
				c.B.LayoutOrder = i
				c.Dot.BackgroundColor3 = e.Color or T.Muted
				Say(c.Sub, (e.Hash ~= nil and ("#" .. tostring(e.Hash)) or "no hash") .. "  ·  " .. App.LevelText(e.Level))
				Say(c.Stat, AB.StatText(e.Obj))
				c.Queued.Visible = e.Hash ~= nil and UQ.Find(e.Hash) ~= nil
				local okH, hp, max = pcall(Hash.Health, e.Obj, e.M)
				local f = okH and hp and max and max > 0 and math.clamp(hp / max, 0, 1) or nil
				c.Bar.Visible = f ~= nil
				if f then c.Hp(f, U.HealthColor(f)) end
				c.Stroke.Color, c.Stroke.Transparency = e.M == App.Sel and T.Edge or T.Lift, e.M == App.Sel and 0 or 0.86
			end
		end
		local sel = App.Sel and App.SelEntry or nil
		none.Visible = #list == 0 and not sel
		if none.Visible then
			Say(none, mine > 0 and ("No towers match \"" .. search.Text .. "\". Try a name, or a hash like #101.")
				or (total > 0 and "None of the towers on the map are yours yet. Place one and it shows up here." or "No towers yet. Nothing after placing one? Settings › General › Find tower list."))
		end
		if sel and not insp.Visible then   -- slides in from the edge
			insp.Position = UDim2.new(1, 10, 0, 14)
			Tween(insp, M.Open, { Position = UDim2.new(1, -20, 0, 14) })
		end
		insp.Visible = sel ~= nil
		grid.Size = UDim2.new(1, sel and -(INSP + 42) or -30, 1, -54)
		cells.CellSize = UDim2.new(sel and 1 / 3 or 0.25, -8, 0, 146)
		if not sel then App.Sigs[inner] = nil return end
		local q = sel.Hash ~= nil and UQ.Find(sel.Hash)
		if Redraw(inner, table.concat({ id(sel.M), tostring(sel.Hash), sel.Name, tostring(sel.Level), tostring(sel.Mine), tostring(sel.Src), q and UQ.Text(q.Target) or "", tostring(AR.Allowed(sel.Name)), tostring(App.Focused == sel.M),
			tostring(App.InspDetails), tostring(#AB.List(sel.Obj)), tostring(Cfg.TowerPics) }, "|"), function() drawInspector(sel) end) then
			if App.InspFor ~= sel.M then App.InspFor = sel.M inner.CanvasPosition = Vector2.zero end
		end
		updateInspector(sel)
	end
end
-- auto-replace on or off for every tower of one type
function App.AllowTower(name, v)
	AR.SetAllowed(name, v)
	App.Flash(name .. (v and " will be auto-replaced" or " won't be auto-replaced"), v and T.Good or T.Sub)
	App.Refresh()
end
function App.Inspect(m)
	if not m or not m.Parent or Live.Lobby then return end
	App.Sel, App.Hover = m, nil
	local e = App.FindEntry(m) or Reg.Entry(m, "picked", Hash.Snap[m])
	App.SelEntry, App.SelHash, App.SelPos = e, e.Hash, D.Pivot(m)
	Reg.Dirty = true
	if App.Page ~= "Towers" then App.Go("Towers") else App.Refresh() end
end
function App.CloseInspector()
	App.Sel, App.SelEntry = nil, nil
	App.Unfocus()
	Reg.Dirty = true
	App.Refresh()
end
-- is this path's next level being bought right now?
function App.Buying(h, path) return App.UpBusy ~= nil and App.UpBusy == tostring(h) .. ":" .. path end
-- buy one level now (the remote hook skips Eleven's own calls, so the upgrade is noted here for re-upgrading and macros)
function App.CardUpgrade(h, path)
	if App.UpBusy then return end
	local cur = AR.FindByHash(h)
	if not cur then return end
	local can, why = AR.UpCheck(cur.Obj, cur.Name, path)
	if can == false then App.Flash(cur.Name .. ": " .. tostring(why), T.Warn) return end
	App.UpBusy = tostring(h) .. ":" .. path
	local before = cur.Level
	App.Refresh()
	task.spawn(function()
		local okU, err = pcall(AR.Upgrade, h, path, "card")
		if not okU then Con.Log("WARN", "upgrade now: " .. tostring(err)) end
		local t0 = os.clock()
		repeat
			task.wait(0.2)
			local okL, l = pcall(Hash.ObjLevel, cur.Obj)
		until not Live.Alive or (okL and l ~= nil and l ~= before) or os.clock() - t0 > 3
		App.UpBusy = nil
		if not Live.Alive then return end
		pcall(Reg.Rebuild)
		local after = AR.FindByHash(h)
		if after and after.Level ~= nil and after.Level ~= before then
			AR.NoteUpgrade(h, path)
			if SR.Recording then pcall(SR.OnUpgrade, h, path, 1) end
			Con.Event("upgraded", cur.Name .. " #" .. tostring(h) .. " to " .. App.LevelText(after.Level))
		else
			App.Flash("The game didn't take that upgrade for " .. cur.Name, T.Warn)
		end
		pcall(App.Sync)
		App.Refresh()
	end)
end
function App.CardAbility(a)
	if not (a.Auto and AB.Ready(a.Ab)) then return end
	local okA, afford = pcall(function() return a.Ab:CanAfford() end)
	if okA and afford == false then App.Flash("Not enough cash for " .. a.Name, T.Warn) return end
	Perf.Sent()
	local ok, res = pcall(function() return a.Ab:Use() end)
	if ok and res ~= false then
		AB.Used += 1
		AB.LastUsed = os.clock()
		Con.Event("ability", "Used " .. a.Name)
	else
		App.Flash("Couldn't use " .. a.Name .. (ok and "" or (": " .. tostring(res))), T.Warn)
	end
	App.Refresh()
end
function App.TrackFolder(m)
	if not m or not m.Parent then return end
	local c = m.Parent
	if D.Grouping(c) and c.Parent ~= workspace then c = c.Parent end
	if c == workspace then App.Flash("That tower sits directly in Workspace - nothing to pin", T.Warn) return end
	Cfg.Pinned = D.PathArray(c)
	Store.Save()
	D.Containers[c] = "pinned"
	Con.Log("SCAN", "pinned tower folder: " .. c:GetFullName())
	App.Flash("Now tracking the folder \"" .. c.Name .. "\"", T.Good)
	Reg.Dirty = true
end

--// ==========================================================
--// PAGE: AUTOMATION
--// ==========================================================
-- your towers on the map, counted by type
function App.PlacedCounts()
	local out = {}
	for _, e in ipairs(Reg.List) do
		if e.Mine and not e.Blocked and e.Name then
			local k = AR.Key(e.Name)
			out[k] = (out[k] or 0) + 1
		end
	end
	return out
end
if not Live.Lobby then
	local p, tabs = App.AddPage("Automation", "auto", { "Replace", "Abilities", "Upgrades", "Skip" })

	-- Replace
	local c = Card(tabs[1], nil, 1)
	SwitchRow(c, "Replace towers that die", "Places the same tower on the same spot again, as soon as the game allows it", "AutoReplace", 1)
	local strip = Frame({ Parent = c, Size = UDim2.new(1, 0, 0, 62), LayoutOrder = 2 })
	Grid(strip, UDim2.new(0.25, -6, 1, -8), 8)
	local nums = {}
	for i, k in ipairs({ "Replaced", "Upgrades", "Died", "Sold" }) do
		local f = Round(Frame({ Parent = strip, BackgroundColor3 = T.Raised, LayoutOrder = i }), 8)
		nums[k] = Label({ Parent = f, Text = "0", Font = T.Bold, TextSize = 17, Position = UDim2.fromOffset(12, 7), Size = UDim2.new(1, -24, 0, 22) })
		Label({ Parent = f, Text = k == "Upgrades" and "Re-upgrades" or k, Font = T.Regular, TextSize = 11, TextColor3 = T.Muted, Position = UDim2.fromOffset(12, 30), Size = UDim2.new(1, -24, 0, 15) })
	end
	SwitchRow(c, "Re-upgrade to its old level", "Follows the path you took on the old tower, and waits for cash as long as it takes", "ReUpgrade", 3)
	Split(c, 4)
	SwitchRow(c, "Replace towers I sell", "Off: a tower you sell stays gone", "ReplaceSold", 5)

	local w, wr = Card(tabs[1], "Waiting", 2)
	local retry = Button(wr, "Retry now", nil, 1, function()
		for _, q in ipairs(AR.Queue) do q.Next = 0 end
		App.Flash(#AR.Queue > 0 and ("Retrying " .. U.Plural(#AR.Queue, "waiting tower")) or "Nothing is waiting", T.Sub)
	end)
	local drop = Twice(wr, "Clear", 2, function()
		local n = #AR.Queue
		for _, q in ipairs(AR.Queue) do q.Cancelled = true end
		AR.Queue = {}
		App.Flash(n > 0 and ("Cleared " .. U.Plural(n, "waiting tower")) or "Nothing is waiting", T.Sub)
		App.Refresh()
	end)
	local waiting = Holder(w, 1)

	local l, lr = Card(tabs[1], "Your loadout", 3)
	local function setAll(on) for _, n in ipairs(AR.Loadout) do AR.SetAllowed(n, on) end App.Refresh() end
	Button(lr, "All on", nil, 1, function() setAll(true) end)
	Button(lr, "All off", nil, 2, function() setAll(false) end)
	Button(lr, "Refresh", "primary", 3, function()
		AR.LoadoutSig, AR.MemAt = nil, nil
		task.spawn(function()
			AR.ScanLoadout()
			App.Flash(#AR.Loadout > 0 and ("Loadout: " .. U.Plural(#AR.Loadout, "tower")) or "Couldn't find your loadout. Add towers by name.", #AR.Loadout > 0 and T.Good or T.Warn)
			App.Refresh()
		end)
	end)
	Note(l, "Switch off the ones auto-replace should leave alone.", 0)
	local load = Holder(l, 1)
	Ask(l, "Missing one? Type its name", "Add", 2, function(name)
		for _, n in ipairs(AR.Loadout) do if AR.Key(n) == AR.Key(name) then App.Flash(n .. " is already in your loadout", T.Sub) return end end
		for _, n in ipairs(Cfg.LoadoutExtra) do if AR.Key(n) == AR.Key(name) then return end end
		table.insert(Cfg.LoadoutExtra, name)
		Store.Save()
		AR.LoadoutSig = nil
		task.spawn(AR.ScanLoadout)
		App.Flash("Added " .. name .. " to your loadout", T.Good)
	end)
	local s = Card(tabs[1], "Setup", 4)
	local fFrom, fFormat, fSell, fGame = Fact(s, "Loadout found from", "", 1), Fact(s, "Placement format", "", 2), Fact(s, "Sell detection", "", 3), Fact(s, "Game checks", "", 4)
	p.Update.Replace = function()
		for k, v in pairs(nums) do Say(v, tostring(AR.Stats[k])) end
		local work = App.ARWork()
		retry.Visible, drop.Visible = #AR.Queue > 0, #AR.Queue > 0
		local sig = tostring(Cfg.AutoReplace) .. tostring(Cfg.TowerPics)
		for _, j in ipairs(work) do sig = sig .. "|" .. j.Name .. tostring(j.Why) .. tostring(j.Busy) end
		Redraw(waiting, sig, function(f)
			if #work == 0 then Empty(f, "Nothing waiting", Cfg.AutoReplace and "All your towers are standing." or "Auto-replace is off.") end
			for i, j in ipairs(work) do
				if i > 1 then Split(f, i * 2) end
				Pill(Row(f, j.Name, tostring(j.Why), i * 2 + 1, j.Name), j.Busy and (j.Up and "Upgrading" or "Placing") or "Waiting", j.Busy and T.Accent or T.Warn, 1)
			end
		end)
		local placed = App.PlacedCounts()
		sig = tostring(Cfg.TowerPics)
		for _, n in ipairs(AR.Loadout) do sig = sig .. "|" .. n .. (placed[AR.Key(n)] or 0) .. tostring(AR.Allowed(n)) end
		Redraw(load, sig, function(f)
			if #AR.Loadout == 0 then Empty(f, "No towers yet", "Press Refresh, or add them by name.") end
			for i, n in ipairs(AR.Loadout) do
				if i > 1 then Split(f, i * 2) end
				local has, extra = placed[AR.Key(n)] or 0, false
				for _, x in ipairs(Cfg.LoadoutExtra) do if AR.Key(x) == AR.Key(n) then extra = true end end
				local slot = Row(f, n, (has > 0 and (has .. " placed") or "none placed") .. (extra and "  ·  added by you" or ""), i * 2 + 1, n)
				if extra then
					Button(slot, "Remove", "ghost", 1, function()
						for j = #Cfg.LoadoutExtra, 1, -1 do if AR.Key(Cfg.LoadoutExtra[j]) == AR.Key(n) then table.remove(Cfg.LoadoutExtra, j) end end
						Store.Save()
						AR.LoadoutSig = nil
						task.spawn(AR.ScanLoadout)
					end)
				end
				Switch(slot, AR.Allowed(n), function(v) App.AllowTower(n, v) end)
			end
		end)
		SetFact(fFrom, AR.LoadoutBusy and "Looking…" or tostring(AR.LoadoutFrom))
		SetFact(fFormat, AR.Tpl and (AR.TplSaved and "Remembered from last time" or "Learned") or "Place one tower by hand", AR.Tpl and T.Good or T.Warn)
		SetFact(fSell, AR.Hooked() and "Watching sell calls" or "Low health only (no remote hook)", AR.Hooked() and T.Good or T.Warn)
		SetFact(fGame, AR.GameMods and "Using the game's own checks" or "Guessing", AR.GameMods and T.Good or T.Muted)
	end

	-- Abilities
	Here.Tab = "Abilities"
	c = Card(tabs[2], nil, 1)
	SwitchRow(c, "Use abilities automatically", "Each one as soon as it's off cooldown and you can afford it", "AutoAbility", 1)
	Split(c, 2)
	SwitchRow(c, "Chain the same ability", "Towers with the same ability take turns, so the effect never drops", "ChainAbilities", 3)
	local used = Note(c, "", 4)
	c = Card(tabs[2], "Your towers' abilities", 2)
	local abil, abilRows = Holder(c, 1), {}
	p.Update.Abilities = function()
		local groups = AB.Collect()
		local teaching = AA.Teaching and AA.Teaching.Key
		local sig = tostring(Cfg.TowerPics)
		for _, g in ipairs(groups) do sig = sig .. "|" .. g.Key .. (g.Auto and "+" or "-") .. tostring(g.Aim) .. tostring(AA.Tpl(g.Key) ~= nil) .. tostring(teaching == g.Key) .. tostring(AB.Allowed(g.Key)) end
		Redraw(abil, sig, function(f)
			abilRows = {}
			if #groups == 0 then Empty(f, "No abilities right now", "Towers of yours that have an ability show up here.") end
			for i, g in ipairs(groups) do
				if i > 1 then Split(f, i * 10) end
				local key, aimable = g.Key, g.Aim and g.Aim ~= "manual"
				local taught, now = aimable and AA.Tpl(key) ~= nil, aimable and teaching == key
				local slot, _, d = Row(f, g.Name, "", i * 10 + 1, g.Tower)
				abilRows[key] = { D = d, Pill = Pill(slot, "", T.Sub, 1) }
				if now then
					Button(slot, "Cancel", "danger", 2, function()
						AA.StopTeach("cancelled")
						App.AimTaught(false, "Stopped teaching " .. g.Name .. ".")
					end)
				elseif aimable and not taught then
					Button(slot, "Teach", "primary", 2, function() App.AimTeach(g) end)
				elseif g.Auto or taught then
					Switch(slot, AB.Allowed(key), function(v)
						AB.SetAllowed(key, v)
						App.Flash(g.Name .. (v and " will be used automatically" or " won't be used automatically"), v and T.Good or T.Sub)
						App.Refresh()
					end)
				end
				if taught and not now then
					local aim = Frame({ Parent = f, Size = UDim2.new(1, 0, 0, 42), LayoutOrder = i * 10 + 2 })
					local in2 = Frame({ Parent = aim, Position = UDim2.fromOffset(46, 0), Size = UDim2.new(1, -46, 0, 34) })
					Line(in2, 10)
					Label({ Parent = in2, Text = "Aim at", Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, Size = UDim2.fromOffset(44, 30), LayoutOrder = 1 })
					local labels, byLabel = {}, {}
					for _, m in ipairs(AA.MODES[g.Aim] or {}) do
						table.insert(labels, m[2])
						byLabel[m[2]] = m[1]
					end
					Choice(in2, labels, AA.ModeLabel(g.Aim, AA.ModeOf(key, g.Aim)), 2, function(v)
						AA.SetMode(key, byLabel[v])
						App.Flash(g.Name .. " aims at: " .. v)
					end)
					Button(in2, "Teach again", "ghost", 3, function() App.AimTeach(g) end)
				end
			end
		end)
		for _, g in ipairs(groups) do
			local x = abilRows[g.Key]
			if x then
				local gap = (g.Auto or g.Aim) and AB.ChainGap(g)
				local txt = g.Tower .. "  ·  " .. U.Plural(#g.Items, "tower")
				if g.Aim == "manual" then
					txt ..= "  ·  moves the tower: yours to use"
				elseif g.Aim and teaching == g.Key then
					txt ..= "  ·  use it now and aim it"
				elseif g.Aim and not AA.Tpl(g.Key) then
					txt ..= "  ·  aimed " .. (g.Aim == "path" and "at the path" or (g.Aim == "ground" and "at the ground" or ("at " .. (g.Aim == "enemy" and "an enemy" or "a tower")))) .. ": teach it once"
				elseif g.Aim and AA.Broken[g.Key] then
					txt ..= "  ·  stopped: " .. AA.Broken[g.Key]
				elseif g.Aim and Cfg.AutoAbility and AA.Why[g.Key] then
					txt ..= "  ·  " .. AA.Why[g.Key]
				elseif gap then
					txt ..= (AB.FullCd[g.Key] or 0) > 0 and ("  ·  one every " .. math.ceil(gap) .. "s") or "  ·  chained"
				end
				local tpl = g.Aim and AA.Tpl(g.Key)
				if tpl and tpl.Click and not AA.Broken[g.Key] then txt ..= "  ·  clicks for you" end
				Say(x.D, txt)
				SetPill(x.Pill, App.AbilityState(g))
			end
		end
		local _, ready, soon = App.NextAbility()
		Say(used, AB.Used .. " used this session" .. (AA.Shots > 0 and (", " .. AA.Shots .. " aimed") or "")
			.. (Cfg.AutoAbility and (ready > 0 and ("  ·  " .. ready .. " ready now") or ((soon < math.huge and soon > 0) and ("  ·  next in " .. math.ceil(soon) .. "s") or "")) or ""))
	end

	-- Upgrades
	Here.Tab = "Upgrades"
	c = Card(tabs[3], nil, 1)
	SwitchRow(c, "Buy queued upgrades", "Top of the list first, one level at a time. Replacing dead towers always goes before it", "UpgradeQueue", 1)
	local bought = Note(c, "", 2)
	local qc, qr = Card(tabs[3], "Queue", 2)
	local empty = Button(qr, "Clear", "ghost", 1, function() App.Unqueue() end)
	local ql, qRows = Holder(qc, 1), {}
	Note(qc, "To add a tower, pick it on the Towers page and choose its levels. A tower that's sold or dies leaves the queue.", 2)
	p.Update.Upgrades = function()
		Say(bought, U.Plural(UQ.Bought, "level") .. " bought from the queue this match" .. (Cfg.UpgradeQueue and "" or "  ·  paused"))
		empty.Visible = #UQ.List > 0
		local sig = tostring(Cfg.TowerPics)
		for _, q in ipairs(UQ.List) do sig = sig .. "|" .. tostring(q.Hash) end
		Redraw(ql, sig, function(f)
			qRows = {}
			if #UQ.List == 0 then Empty(f, "Nothing queued", "Open a tower on the Towers page and add it from there.") end
			for i, q in ipairs(UQ.List) do
				if i > 1 then Split(f, i * 2) end
				local h = q.Hash
				local slot, _, d = Row(f, i .. ".  " .. q.Name .. "  #" .. tostring(h), "", i * 2 + 1, q.Name)
				table.insert(qRows, { Q = q, D = d })
				local function move(by)
					local _, at = UQ.Find(h)
					if at then UQ.Move(at, by) end
					App.Refresh()
				end
				if i > 2 then
					Button(slot, "To top", "ghost", 0, function()
						local x, at = UQ.Find(h)
						if at then table.insert(UQ.List, 1, table.remove(UQ.List, at)) x.Why = "waiting" end
						App.Refresh()
					end)
				end
				if i > 1 then Button(slot, "Up", nil, 1, function() move(-1) end) end
				if i < #UQ.List then Button(slot, "Down", nil, 2, function() move(1) end) end
				Button(slot, "Open", nil, 3, function() local cur = AR.FindByHash(h) if cur then App.Inspect(cur.M) end end)
				Button(slot, "Remove", "danger", 4, function() App.Unqueue(h) end)
			end
		end)
		for _, x in ipairs(qRows) do
			local cur = AR.FindByHash(x.Q.Hash)
			Say(x.D, string.format("%s  →  %s  ·  %s", cur and App.LevelText(cur.Level) or "?", UQ.Text(x.Q.Target), Cfg.UpgradeQueue and tostring(x.Q.Why or "waiting") or "paused"))
		end
	end

	-- Skip
	Here.Tab = "Skip"
	c = Card(tabs[4], nil, 1)
	SwitchRow(c, "Vote to skip waves", "Votes for you when the game's skip vote comes up", "AutoSkip", 1)
	Split(c, 2)
	local MODE, NAME = { ["Every wave"] = "all", ["Only these"] = "only", ["All but these"] = "except" }, { all = "Every wave", only = "Only these", except = "All but these" }
	App.SetSkipMode = Choice(Row(c, "Which waves", nil, 3), { "Every wave", "Only these", "All but these" }, NAME[Cfg.SkipMode] or "Every wave", 1, function(v)
		Cfg.SkipMode = MODE[v] or "all"
		Store.Save()
		VS.Done = {}
		App.Refresh()
	end)
	local slot, _, _, wavesRow = Row(c, "Waves", "Numbers, ranges, or 30+ for 30 and up", 4)
	local waves = Field(slot, "Like 1-10, 15, 30+", Cfg.SkipWaves, 200, 1)
	local function saveWaves()
		local ranges, bad = VS.Parse(waves.Text)
		Cfg.SkipWaves = VS.Text(ranges)
		waves.Text = Cfg.SkipWaves
		Store.Save()
		VS.Done = {}
		if #bad > 0 then
			App.Flash("Didn't understand: " .. table.concat(bad, ", ") .. ". Use numbers, ranges like 1-10, or 30+ for 30 and up", T.Warn)
		else
			App.Flash(#ranges > 0 and ("Waves saved: " .. Cfg.SkipWaves) or "Wave list cleared", T.Good)
		end
		App.Refresh()
	end
	waves.FocusLost:Connect(function(enter) if enter then saveWaves() end end)
	Button(slot, "Save", "primary", 2, saveWaves)
	Split(c, 5)
	local now, vote = Fact(c, "Right now", "", 6), Fact(c, "Skip vote", "", 7)
	Note(c, "If votes don't go through, press the game's skip button once yourself and Eleven learns how.", 8)
	p.Update.Skip = function()
		wavesRow.Visible = Cfg.SkipMode ~= "all"
		App.SetSkipMode(NAME[Cfg.SkipMode] or "Every wave")
		Say(now, Cfg.AutoSkip and (tostring(VS.Why or "On") .. "  ·  " .. U.Plural(VS.Votes, "vote")) or "Off")
		local _, from = VS.Call()
		Say(vote, tostring(from))
	end
end
-- the engine calls this when your loadout changed
function App.RenderLoadout() App.Refresh() end
-- start teaching an aimed ability: the window gets out of the way while you aim
function App.AimTeach(g)
	local ok, why = AA.Teach(g)
	if not ok then App.Flash(tostring(why), T.Warn) return end
	if not Hash.InstallSpy() then Con.Log("INFO", "no remote hook: teaching " .. g.Name .. " will learn the spot you click") end
	if App.Open then
		App.AimClosed = true
		App.SetOpen(false)
	end
	App.Refresh()
	App.Flash("Teaching " .. g.Name .. ": use it now on any " .. g.Tower .. " and aim it where you normally would.", T.Accent)
end
-- teaching ended (learned, or not): say so and bring the window back
function App.AimTaught(ok, msg)
	if msg then App.Flash(msg, ok and T.Good or T.Warn) end
	if App.AimClosed then
		App.AimClosed = nil
		App.OpenOn("Automation", "Abilities")
	end
	App.Refresh()
end

--// ==========================================================
--// PAGE: STRATEGY  (guides you play yourself, and recordings that turn into one)
--// ==========================================================
App.GD_HELP = "place 1 farm\nplace 4 2-x oil derrick\nplace 2 x-2 sniper\nupgrade 4 3-x oil derrick\nplace 1 2-x/2 commander\nremove 1 farm"
do
	local p, tabs = App.AddPage("Strategy", "strategy", { "Guides", "Macro" })
	local box   -- the box a code was pasted in, for executors that can't copy
	local function mineHas(mine, name)
		if not mine then return true end
		for _, m in ipairs(mine) do if GD.Same(m, name) then return true end end
		return false
	end

	-- Guides
	local list, right = Card(tabs[1], "Your guides", 1)
	local glist = Holder(list, 1)
	Button(right, "New guide", "primary", 1, function()
		App.EditGuide(GD.New("New guide"))
		App.Flash("New guide. Name it, add its loadout and write the steps.", T.Good)
	end)
	box = Ask(list, "Paste a guide code from a friend", "Import", 2, function(code)
		local g, why = GD.Import(code)
		if not g then App.Flash("Couldn't import: " .. tostring(why), T.Warn) return false end
		App.Flash("Imported " .. g.Name .. " (" .. U.Plural(#g.Steps, "step") .. ")", T.Good)
		App.Refresh()
	end)
	Note(list, "Begin opens a small card that shows the step to do now and what's next. Begin in the lobby to check your loadout; the guide carries on in your match.", 3)
	SwitchRow(list, "Buy a guide's upgrades for me", "\"place 4 2-x oil derrick\" upgrades each one as soon as you place it", "GuideUpgrade", 4, function(v)
		GD.Auto.At = nil   -- a tower it gave up on gets another chance
		App.Flash(v and "Guides buy their own upgrades now. You place the towers." or "You buy a guide's upgrades yourself again", v and T.Good or T.Sub)
	end)

	-- the editor takes the list's place while it's open
	local page = Here.Page
	Here.Page = nil   -- its fields are hidden most of the time, so the search box leaves them out
	local ed, eRight = Card(tabs[1], "Edit guide", 2)
	ed.Visible = false
	local fName = Field(Row(ed, "Name", nil, 1), "Name of the strat", "", 320)
	local fMap = Field(Row(ed, "Map", nil, 2), "Which map (optional)", "", 320)
	local fMode = Field(Row(ed, "Mode", nil, 3), "Easy, Elite, Expert... (optional)", "", 320)
	local lslot = Row(ed, "Loadout", "The towers it needs. Click one below to take it out", 4)
	local fTower = Field(lslot, "Add a tower, press Enter", "", 200, 1)
	Here.Page = page
	local loads = Wrap(ed, 5, 6)
	Note(ed, "One step per line: place, upgrade or remove, how many, the level, the tower. 2-x is path 1 at 2, x-2 is path 2, 2-x/2 is either.", 6)
	local fSteps = Round(New("TextBox", {
		Parent = ed, Text = "", PlaceholderText = App.GD_HELP, PlaceholderColor3 = T.Faint, Font = T.Mono, TextSize = 12, TextColor3 = T.Text,
		TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top, MultiLine = true, ClearTextOnFocus = false, BackgroundColor3 = T.Well, BorderSizePixel = 0,
		ClipsDescendants = true, Size = UDim2.new(1, 0, 0, 190), LayoutOrder = 7,
	}), 8)
	Pad(fSteps, 10, 12, 10, 12)
	local readT = Label({ Parent = ed, Text = "What Eleven read", Font = T.Bold, Size = UDim2.new(1, 0, 0, 34), LayoutOrder = 8, TextYAlignment = Enum.TextYAlignment.Bottom })
	local prev = Holder(ed, 9, 2)
	local editing, dirty, filling, parseAt, closeBtn

	local function drawLoadout()
		Clear(loads)
		local g = editing
		if not g then return end
		local mine = AR.LoadoutFromSlots(LP)
		if #g.Loadout == 0 then Label({ Parent = loads, Text = "No towers yet", Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, Size = UDim2.fromOffset(200, 24) }) end
		for i, name in ipairs(g.Loadout) do
			local have = mineHas(mine, name)
			local b = Click({ Parent = loads, Name = name, Size = UDim2.fromOffset(62, 58), LayoutOrder = i })
			Picture(b, name, 38, { Position = UDim2.fromOffset(12, 0) }, not have)
			Label({ Parent = b, Text = name, Font = T.Regular, TextSize = 10, TextColor3 = have and T.Sub or T.Warn, TextXAlignment = Enum.TextXAlignment.Center, Position = UDim2.fromOffset(0, 42), Size = UDim2.new(1, 0, 0, 14) })
			b.MouseButton1Click:Connect(function()
				table.remove(g.Loadout, i)
				dirty = true
				drawLoadout()
				App.Flash("Took " .. name .. " out of the loadout", T.Sub, { "Undo", function()
					if editing ~= g or table.find(g.Loadout, name) then return end
					table.insert(g.Loadout, math.min(i, #g.Loadout + 1), name)
					drawLoadout()
				end })
			end)
		end
	end
	local function drawPreview()
		Clear(prev)
		local g = editing
		if not g then return end
		local steps, _, problems = GD.Parse(fSteps.Text, g.Loadout)
		local bad = {}
		for _, pr in ipairs(problems) do bad[pr.Line] = pr.Why end
		Say(readT, "What Eleven read  ·  " .. U.Plural(#steps, "step") .. (#problems > 0 and (", " .. U.Plural(#problems, "line") .. " to look at") or ""))
		if #steps == 0 then Note(prev, "Steps you write above show up here as Eleven reads them.", 1) return end
		for i, s in ipairs(steps) do
			if i > 80 then Note(prev, "and " .. (#steps - 80) .. " more", i) break end
			local r = Frame({ Parent = prev, Size = UDim2.new(1, 0, 0, 26), LayoutOrder = i })
			Label({ Parent = r, Text = s.Wave and ("W" .. s.Wave) or tostring(i), Font = T.Mono, TextSize = 11, TextColor3 = s.Wave and T.Glow or T.Muted, Size = UDim2.new(0, 36, 1, 0) })
			if s.Tower then Picture(r, s.Tower, 20, { Position = UDim2.fromOffset(40, 3) }) end
			local why = bad[s.Line]
			Label({ Parent = r, Text = GD.Describe(s) .. (s.Tip and ("  ·  " .. s.Tip) or "") .. (why and ("   line " .. s.Line .. ": " .. why) or ""), TextSize = 12,
				TextColor3 = why and T.Warn or (s.K == "place" and T.Good or (s.K == "sell" and T.Bad or (s.K == "note" and T.Sub or T.Glow))), Position = UDim2.fromOffset(68, 0), Size = UDim2.new(1, -68, 1, 0) })
		end
	end
	local function fill(g)
		filling = true
		fName.Text, fMap.Text, fMode.Text, fSteps.Text = g.Name or "", g.Map or "", g.Mode or "", g.Text or ""
		filling = false
		dirty, parseAt = false, nil
		drawLoadout()
		drawPreview()
	end
	function App.EditGuide(g)
		if editing and editing ~= g and dirty then App.Flash("Save or close the guide you're editing first", T.Warn) return end
		editing = g
		ed.Visible, list.Visible = true, false
		fill(g)
		tabs[1].CanvasPosition = Vector2.zero
		App.Refresh()
	end
	local function closeEditor()
		editing, dirty = nil, false
		ed.Visible, list.Visible = false, true
		App.Refresh()
	end
	local function save(flash)
		local g = editing
		if not g then return end
		g.Name, g.Map, g.Mode, g.Text = fName.Text, SR.CanonMap(fMap.Text) or "", GD.Trim(fMode.Text), fSteps.Text
		GD.Save(g)
		fill(g)
		if flash then
			local n = #(g.Problems or {})
			App.Flash("Saved " .. g.Name .. " (" .. U.Plural(#g.Steps, "step") .. ")" .. (n > 0 and (". " .. U.Plural(n, "line") .. " Eleven couldn't fully read are marked.") or ""), n > 0 and T.Warn or T.Good)
		end
		if GD.Run and GD.Run.G == g then GD.Run.Rev = (GD.Run.Rev or 0) + 1 end
		App.Refresh()
	end
	local dropAt = -10
	closeBtn = Button(eRight, "Close", nil, 1, function()
		if dirty and os.clock() - dropAt > 3 then
			dropAt = os.clock()
			closeBtn.Text = "Drop changes?"
			App.Flash("You have changes that aren't saved. Press again to drop them, or Save.", T.Warn)
			task.delay(3, function() if closeBtn.Parent then closeBtn.Text = "Close" end end)
			return
		end
		dropAt = -10
		closeBtn.Text = "Close"
		closeEditor()
	end)
	Button(eRight, "Save", "primary", 2, function() save(true) end)
	for _, f in ipairs({ fName, fMap, fMode }) do f:GetPropertyChangedSignal("Text"):Connect(function() if not filling then dirty = true end end) end
	fSteps:GetPropertyChangedSignal("Text"):Connect(function()
		if filling then return end
		dirty, parseAt = true, os.clock() + 0.4
	end)
	fTower.FocusLost:Connect(function(enter)
		local g = editing
		if not (enter and g) then return end
		local typed = GD.Trim(fTower.Text)
		fTower.Text = ""
		if typed == "" then return end
		local t = GD.Tower(typed, AR.LoadoutFromSlots(LP)) or typed
		for _, n in ipairs(g.Loadout) do if GD.Same(n, t) then App.Flash(t .. " is already in it", T.Sub) return end end
		if #g.Loadout >= 10 then App.Flash("That's the most towers a loadout can have", T.Warn) return end
		table.insert(g.Loadout, t)
		dirty = true
		drawLoadout()
		pcall(function() fTower:CaptureFocus() end)
	end)
	Button(lslot, "Use mine", nil, 2, function()
		local mine = AR.LoadoutFromSlots(LP)
		if not mine or #mine == 0 then App.Flash("Couldn't read your loadout here", T.Warn) return end
		editing.Loadout = table.clone(mine)
		dirty = true
		drawLoadout()
		App.Flash("Loadout set to yours: " .. table.concat(mine, ", "), T.Good)
	end)

	function App.EndGuide()
		local g = GD.Run and GD.Run.G
		GD.End()
		App.Flash(g and ("Stopped following " .. g.Name) or "Guide closed", T.Sub)
		App.Refresh()
	end
	p.Update.Guides = function()
		GD.Load()
		if parseAt and os.clock() >= parseAt then
			parseAt = nil
			drawPreview()
		end
		if editing then return end
		local run, mine = GD.Run and GD.Run.G, AR.LoadoutFromSlots(LP)
		local sig = { tostring(GD.Rev or 0), tostring(run and run.Id), tostring(Cfg.TowerPics), mine and table.concat(mine, ",") or "?" }
		for _, g in ipairs(GD.List) do table.insert(sig, g.Id .. g.Name .. #g.Steps .. (g.Updated or "")) end
		Redraw(glist, table.concat(sig, "|"), function(f)
			if #GD.List == 0 then Empty(f, "No guides yet", "Press New guide, or make one from a recording in Macro.") end
			for i, g in ipairs(GD.List) do
				if i > 1 then Split(f, i * 2) end
				local running, missing, bits = run == g, 0, {}
				for _, n in ipairs(g.Loadout) do if not mineHas(mine, n) then missing += 1 end end
				if g.Map and g.Map ~= "" then table.insert(bits, g.Map) end
				if g.Mode and g.Mode ~= "" then table.insert(bits, g.Mode) end
				table.insert(bits, U.Plural(#g.Steps, "step"))
				if g.Imported then table.insert(bits, "imported") end
				if missing > 0 then table.insert(bits, U.Plural(missing, "tower") .. " not in your loadout") end
				local slot, t, d, r = Row(f, g.Name .. (running and "  ·  running" or ""), table.concat(bits, "  ·  "), i * 2 + 1)
				t.TextColor3, d.TextColor3 = running and T.Good or T.Text, missing > 0 and T.Warn or T.Muted
				if #g.Loadout > 0 then
					r.Size = UDim2.new(1, 0, 0, 82)
					slot.Position = UDim2.new(1, 0, 0, 25)
					for k, n in ipairs(g.Loadout) do if k <= 12 then Picture(r, n, 24, { Position = UDim2.fromOffset((k - 1) * 30, 48) }, not mineHas(mine, n)) end end
				end
				Button(slot, "Edit", nil, 1, function() App.EditGuide(g) end)
				Button(slot, "Share", nil, 2, function()
					local ok, code = pcall(GD.Export, g)
					if not ok then App.Flash("Couldn't make a code: " .. tostring(code), T.Warn) return end
					App.CopyOr(code, box, g.Name)
				end)
				Twice(slot, "Delete", 3, function()
					GD.Delete(g)
					App.Flash("Deleted " .. g.Name, T.Sub)
					App.Refresh()
				end)
				Button(slot, running and "Stop" or "Begin", running and "danger" or "primary", 4, function()
					if GD.Run and GD.Run.G == g then App.EndGuide() return end
					local ok, why = GD.Begin(g)
					if not ok then App.Flash("Can't begin: " .. tostring(why), T.Warn) return end
					local _, miss = GD.LoadoutCheck(g)
					App.Flash(Live.Lobby and ("Following " .. g.Name .. ". Check your loadout, then join a match.") or ("Following " .. g.Name .. ". The guide card shows what to do."), T.Good)
					if miss and miss > 0 then task.delay(2.5, function() App.Flash(U.Plural(miss, "tower") .. " from this guide aren't in your loadout", T.Warn) end) end
					App.Refresh()
				end)
			end
		end)
	end

	-- Macro
	Here.Tab = "Macro"
	local c = Card(tabs[2], nil, 1)
	local rslot, rTitle, rSub = Row(c, "Not recording", "", 1)
	local rName = Field(rslot, "Name (optional)", "", 160, 1)
	local rBtn = Button(rslot, "Record", "primary", 2, function() App.ToggleRecord() end)
	local rStop = Button(rslot, "Stop", "danger", 3, function() App.ToggleRecord() end)
	function App.ToggleRecord()
		if not SR.Recording then
			if Live.Lobby then App.Flash("Join a match first: recording happens in a match", T.Warn) return end
			if not AR.Hooked() then App.Flash("Recording needs the remote hook, and this executor doesn't have one", T.Warn) return end
			local have = SR.Start()
			App.Flash(have and have > 0 and ("Recording. Your " .. U.Plural(have, "tower") .. " already placed are the first steps.") or "Recording. Place, upgrade and sell as usual.", T.Bad)
		else
			local rec, g = SR.Stop(rName.Text), nil
			rName.Text = ""
			if rec then
				local okG, gg = pcall(GD.ForMacro, rec)
				if okG then g = gg else Con.Log("WARN", "recording to guide: " .. tostring(gg)) end
			end
			if g then
				App.Flash("Saved as the guide " .. g.Name .. " (" .. U.Plural(#g.Steps, "step") .. "). Follow it from Guides.", T.Good)
			else
				App.Flash(rec and ("Saved " .. rec.Name .. " (" .. U.Plural(#rec.Steps, "step") .. ")") or "Nothing was recorded", rec and T.Good or T.Sub)
			end
		end
		App.Refresh()
	end
	Split(c, 2)
	SwitchRow(c, "Record every match", "Each match records by itself and saves when you leave", "RecordAll", 3, function(v)
		if v then
			App.Flash(Live.Lobby and "Your next matches will be recorded" or "Recording this match and every match after it", T.Good)
		else
			App.Flash(SR.Recording and "Record every match is off. This match keeps recording until you press Stop." or "Record every match is off", T.Sub)
		end
	end)
	Split(c, 4)
	local KEEP = { "10", "25", "50" }
	App.SetKeep = Choice(Row(c, "Keep the last", "Older ones recorded by themselves are removed", 5), KEEP, table.find(KEEP, tostring(Cfg.RecordKeep)) and tostring(Cfg.RecordKeep) or "25", 1, function(v)
		Cfg.RecordKeep = tonumber(v) or 25
		Store.Save()
		SR.Load()
		local before = #SR.Saved
		SR.Prune()
		if #SR.Saved ~= before then
			SR.Write()
			App.Flash("Removed " .. U.Plural(before - #SR.Saved, "older recorded match", "older recorded matches"), T.Sub)
		end
		App.Refresh()
	end)
	local map, mapWhy
	if not Live.Lobby then
		Split(c, 6)
		local mslot, _, what = Row(c, "This map", "", 7)
		mapWhy = what
		map = Field(mslot, "Type the map's name", "", 200, 1)
		map.FocusLost:Connect(function(enter)
			if enter then
				local name, kept = SR.NameMap(map.Text)
				if name then
					App.Flash(kept and ("This map is " .. name .. ". Eleven will know it next time too.") or ("This map is " .. name .. " for this match"), T.Good)
				else
					App.Flash("Map name cleared. Eleven looks for it by itself again.", T.Sub)
				end
			end
			App.Refresh()
		end)
	end
	Note(c, "Every place, upgrade and sell is saved with its wave and cash. Stop turns it into a guide. Towers auto-replace puts back aren't recorded; queued upgrades are.", 8)
	local steps = Holder(Card(tabs[2], "This recording", 2), 1, 4)
	c = Card(tabs[2], "Saved macros", 3)
	local saved, mapFor = Holder(c, 1), nil
	local codeBox = Ask(c, "Paste a macro code from a friend", "Import", 2, function(code)
		local rec, why = SR.Import(code)
		if not rec then App.Flash("Couldn't import: " .. tostring(why), T.Warn) return false end
		App.Flash("Imported " .. rec.Name .. " (" .. U.Plural(#rec.Steps, "step") .. ")", T.Good)
		App.Refresh()
	end)
	Note(c, "Guide opens the guide made from a recording, so you play it yourself. Share copies a code a friend can paste above.", 3)
	local function savedRow(f, i, r)
		local places, ups, sells = 0, 0, 0
		for _, s in ipairs(r.Steps) do
			if s.K == "place" then places += 1 elseif s.K == "upgrade" then ups += 1 elseif s.K == "sell" then sells += 1 end
		end
		local unknown = r.Map == nil or r.Map == SR.UNKNOWN
		local slot, _, d = Row(f, r.Name .. (r.Imported and "  ·  imported" or "") .. (r.Auto and "  ·  recorded by itself" or "") .. (r.Unfinished and "  ·  unfinished" or ""),
			string.format("%s  ·  %s, %s, %s  ·  to wave %s", unknown and "unknown map" or tostring(r.Map), U.Plural(places, "tower"), U.Plural(ups, "upgrade"), U.Plural(sells, "sell"), tostring(r.Waves or "?")), i * 4 + 1)
		if unknown then d.TextColor3 = T.Warn end
		if r.Auto then
			Button(slot, "Keep", "ghost", 1, function()
				SR.Keep(r)
				App.Flash("Keeping " .. r.Name .. " for good", T.Good)
				App.Refresh()
			end)
		end
		Button(slot, "Guide", "primary", 2, function()
			local okG, g, made = pcall(GD.ForMacro, r)
			if not okG or not g then App.Flash("Couldn't make a guide: " .. tostring(g), T.Warn) return end
			App.Go("Strategy", "Guides")
			App.EditGuide(g)
			App.Flash(made and ("Made the guide " .. g.Name .. " from this recording (" .. U.Plural(#g.Steps, "step") .. "). Add tips, then Save.") or ("This is the guide made from " .. r.Name .. "."), T.Good)
		end)
		Button(slot, "Share", nil, 3, function()
			local ok, code = pcall(SR.Export, r)
			if not ok then App.Flash("Couldn't make a code: " .. tostring(code), T.Warn) return end
			App.CopyOr(code, codeBox, r.Name)
		end)
		Button(slot, "Map", nil, 4, function() mapFor = mapFor ~= r and r or nil App.Refresh() end)
		Twice(slot, "Delete", 5, function()
			SR.Delete(r)
			App.Flash("Deleted " .. r.Name, T.Sub)
			App.Refresh()
		end)
		if mapFor ~= r then return end
		local name = Field(Row(f, "Which map was this?", "Type its name, then press Enter", i * 4 + 2), "Map name", unknown and "" or tostring(r.Map), 220, 1)
		name.FocusLost:Connect(function(enter)
			local to = enter and SR.CanonMap(name.Text) or nil
			if to and not SR.MapSame(to, r.Map) then
				SR.SetRecMap(r, to)
				SR.Write()
				App.Flash(r.Name .. " is now on " .. to, T.Good)
			end
			if enter then mapFor = nil App.Refresh() end
		end)
	end
	p.Update.Macro = function()
		local rec, on = SR.Rec, SR.Recording and true or false
		rBtn.Visible, rStop.Visible = not on, on
		rTitle.TextColor3 = on and T.Bad or T.Text
		if on and rec then
			local secs = math.floor(os.clock() - rec.Started)
			Say(rTitle, string.format("Recording  ·  %d:%02d", secs // 60, secs % 60))
			Say(rSub, U.Plural(#rec.Steps, "step") .. "  ·  " .. tostring(rec.Map) .. (#SR.Pending > 0 and ("  ·  matching " .. U.Plural(#SR.Pending, "new tower")) or ""))
		else
			Say(rTitle, "Not recording")
			Say(rSub, Live.Lobby and "Recording happens in a match" or ("Map: " .. SR.MapName()))
		end
		if map then
			local name, from = SR.MapInfo()
			if not map:IsFocused() then Say(map, name ~= SR.UNKNOWN and name or "") end
			Say(mapWhy, name == SR.UNKNOWN and "Not found yet. It shows once the map loads, or type it"
				or ((from == "you named it" or from == "you named it before") and "You named it. Empty the box and press Enter to undo" or "Found by itself. Wrong? Type the right name, press Enter"))
		end
		Redraw(steps, (SR.Rev or 0) .. "|" .. tostring(rec) .. "|" .. tostring(on) .. (rec and #rec.Steps or 0), function(f)
			if not rec or #rec.Steps == 0 then
				Empty(f, on and "Waiting for your first move" or "Nothing recorded yet", on and "Place a tower and it shows up here." or "Press Record, then play as usual.")
				return
			end
			for i = #rec.Steps, math.max(1, #rec.Steps - 29), -1 do
				local st = rec.Steps[i]
				local r = Round(Frame({ Parent = f, BackgroundColor3 = T.Raised, Size = UDim2.new(1, 0, 0, 28), LayoutOrder = #rec.Steps - i + 1 }), 6)
				Label({ Parent = r, Text = "#" .. tostring(st.I), Font = T.Bold, TextSize = 11, TextColor3 = st.K == "place" and T.Good or (st.K == "sell" and T.Bad or T.Glow), Position = UDim2.fromOffset(10, 0), Size = UDim2.new(0, 40, 1, 0) })
				Label({ Parent = r, Text = SR.Describe(rec, st) .. (st.Start and "  (already placed)" or ""), TextSize = 12, Position = UDim2.fromOffset(52, 0), Size = UDim2.new(1, -226, 1, 0) })
				Label({ Parent = r, Text = (st.Wave ~= nil and ("wave " .. tostring(st.Wave)) or "wave ?") .. (st.Cash and ("  ·  $" .. U.Short(st.Cash)) or ""), Font = T.Regular, TextSize = 11, TextColor3 = T.Sub,
					TextXAlignment = Enum.TextXAlignment.Right, Position = UDim2.new(1, -170, 0, 0), Size = UDim2.new(0, 160, 1, 0) })
			end
		end)
		SR.Load()
		local sig = { tostring(mapFor) }
		for _, r in ipairs(SR.Saved) do table.insert(sig, r.Name .. #r.Steps .. (r.Auto and "a" or "") .. tostring(r.Map)) end
		Redraw(saved, table.concat(sig, "|"), function(f)
			if #SR.Saved == 0 then Empty(f, "No saved macros", "Record a match and it's saved here.") end
			for i, r in ipairs(SR.Saved) do
				if i > 1 then Split(f, i * 4) end
				savedRow(f, i, r)
			end
		end)
	end
end
function App.MacroGuides()
	local n = 0
	for _, r in ipairs(SR.Saved) do if r.GuideId and GD.Find(r.GuideId) then n += 1 end end
	return n
end

--// ==========================================================
--// PAGE: MATCH
--// ==========================================================
App.Goals = {}
function App.GoalCost(g)
	if g.Kind == "tower" then return AR.TowerCost(g.Name) end
	return g.Amount
end
function App.AddGoal(g)
	for _, x in ipairs(App.Goals) do
		if x.Label == g.Label then App.Flash(g.Label .. " is already a goal", T.Sub) return end
	end
	if #App.Goals >= 6 then App.Flash("That's 6 goals already. Remove one first.", T.Warn) return end
	table.insert(App.Goals, g)
	local cost = App.GoalCost(g)
	App.Flash("Goal added: " .. g.Label .. (cost and g.Kind == "tower" and (" ($" .. U.Short(cost) .. ")") or ""), T.Good)
	App.Refresh()
end
function App.CheckGoals(cash)
	if not cash then return end
	for i = #App.Goals, 1, -1 do
		local g = App.Goals[i]
		local cost = App.GoalCost(g)
		if cost and cash >= cost then
			table.remove(App.Goals, i)
			local text = g.Kind == "tower" and ("You can afford " .. g.Label .. " ($" .. U.Short(cost) .. ")") or ("You have " .. g.Label .. " now")
			Con.Event("info", text)
			App.Flash(text, T.Good)
		end
	end
end
function App.HpText(hp, max)
	if hp == nil then return "?" end
	return max and (U.Short(hp) .. " / " .. U.Short(max)) or U.Short(hp)
end
-- towers each player has on the map right now, by type
function App.PlacedBy()
	local out = {}
	for _, e in ipairs(Reg.List) do
		if not e.Blocked and e.Name then
			local p = e.Mine and LP or e.Owner
			if not p and type(e.Obj) == "table" then
				local ok, on = pcall(rawget, e.Obj, "OwnerName")
				if ok and on ~= nil then p = D.PlayerByKey(on) end
			end
			if p then
				local t = out[p]
				if not t then
					t = { N = 0, ByKey = {}, Names = {} }
					out[p] = t
				end
				local key = AR.Key(e.Name)
				if not t.ByKey[key] then table.insert(t.Names, e.Name) end
				t.ByKey[key] = (t.ByKey[key] or 0) + 1
				t.N += 1
			end
		end
	end
	return out
end
-- leave the match for the lobby (press twice). say(text) changes the button's words
function App.BackToLobby(say)
	if App.LobbyLeaving then return end
	if os.clock() - (App.LobbyArmed or -10) > 3 then
		App.LobbyArmed = os.clock()
		say("Press again")
		App.Flash("Press Go to lobby again to leave this match", T.Warn)
		task.delay(3, function() if not App.LobbyLeaving then say("Go to lobby") end end)
		return
	end
	App.LobbyArmed = nil
	if Cfg.LoadAfterTeleport then pcall(App.QueueTeleport) end
	App.LobbySay = say
	if not App.LobbyFailHooked then
		App.LobbyFailHooked = true
		pcall(function()
			On(S.TeleportService.TeleportInitFailed, function(player, _, msg)
				if player ~= LP or not App.LobbyLeaving then return end
				App.LobbyLeaving = false
				pcall(App.LobbySay, "Go to lobby")
				App.Flash("Couldn't go to the lobby: " .. tostring(msg), T.Bad)
				Con.Log("WARN", "back to lobby failed: " .. tostring(msg))
			end)
		end)
	end
	local ok, err = pcall(function() S.TeleportService:Teleport(PLACE.Lobby, LP) end)
	if ok then
		App.LobbyLeaving = true
		say("Leaving...")
		App.Flash("Going back to the lobby...", T.Accent)
		Con.Log("INFO", "back to lobby")
	else
		say("Go to lobby")
		App.Flash("Couldn't go to the lobby: " .. tostring(err), T.Bad)
		Con.Log("WARN", "back to lobby: " .. tostring(err))
	end
end
if not Live.Lobby then
	local p, tabs = App.AddPage("Match", "match", { "Info", "Players" })
	local c = Card(tabs[1], "Cash goals", 1)
	Note(c, "Eleven tells you the moment you can afford it, even while the window is hidden.", 1)
	Ask(c, "An amount, like 5000 or 12.5k", "Add", 2, function(txt)
		local n, suf = string.match(string.lower((string.gsub(txt, "[%s,%$]", ""))), "^(%d+%.?%d*)([km]?)$")
		n = tonumber(n)
		if not n then App.Flash("Type an amount, like 5000 or 12.5k", T.Warn) return false end
		n = math.floor(n * (suf == "k" and 1000 or (suf == "m" and 1000000 or 1)))
		App.AddGoal({ Kind = "amount", Amount = n, Label = "$" .. U.Short(n) })
	end)
	local pick, goals, goalRows = Wrap(c, 3, 6), Holder(c, 4), {}
	c = Card(tabs[1], "What Eleven reads", 2)
	local facts = {}
	for i, n in ipairs({ "Map", "Wave", "Cash", "Base health" }) do facts[i] = Fact(c, n, "", i) end
	Split(c, 5)
	local waveSlot, _, waveFrom = Row(c, "Wave source", "", 6)
	local baseSlot, _, baseFrom = Row(c, "Base health source", "", 8)
	Split(c, 7)
	local sources = Holder(c, 9)
	-- the places a wave number or base health could come from; pick one to pin it
	local function showSources(kind)
		Clear(sources)
		local wave = kind == "wave"
		if wave then Tele.RefreshWaves() Tele.Wave() else Tele.RefreshHp() Tele.Hp() end
		local cands = wave and Tele.WaveCands or Tele.HpCands
		Split(sources, 0)
		Label({ Parent = sources, Text = wave and "The wave could come from" or "Base health could come from", Font = T.Bold, Size = UDim2.new(1, 0, 0, 36), LayoutOrder = 1 })
		if #cands == 0 then
			Note(sources, wave and "Nothing on screen or in the game data looks like a wave number." or "Nothing looks like base health. Settings › About › Copy report, and send it over so it can be added.", 2)
			return
		end
		for i, x in ipairs(cands) do
			if i > 12 then break end
			local ok, a, b = pcall(x.Get)
			local hidden = x.Kind == "screen" and not Tele.Visible(x.Inst)
			local using = (wave and Cfg.WaveSource or Cfg.BaseSource) == x.Label
			local slot = Row(sources, ok and (wave and tostring(a) or App.HpText(a, b)) or "?", (x.Kind == "screen" and (hidden and "hidden text  ·  " or "on screen  ·  ") or (x.Kind .. "  ·  ")) .. x.Label, i + 1)
			Button(slot, using and "In use" or "Use", using and "primary" or nil, 1, function()
				if wave then Cfg.WaveSource = x.Label else Cfg.BaseSource = x.Label end
				Store.Save()
				App.Flash((wave and "Wave" or "Base health") .. " is now read from " .. (wave and x.Inst.Name or x.Label), T.Good)
				Clear(sources)
				App.Refresh()
			end)
		end
	end
	Button(waveSlot, "Automatic", nil, 1, function()
		Cfg.WaveSource = false
		Store.Save()
		Clear(sources)
		App.Flash("Wave detection is back to automatic", T.Sub)
		App.Refresh()
	end)
	Button(waveSlot, "Choose source", "primary", 2, function() showSources("wave") end)
	Button(baseSlot, "Automatic", nil, 1, function()
		Cfg.BaseSource = false
		Store.Save()
		Clear(sources)
		App.Flash("Base health is back to automatic", T.Sub)
		App.Refresh()
	end)
	Button(baseSlot, "Choose source", "primary", 2, function() showSources("base") end)
	c = Card(tabs[1], "Leave", 3)
	Button(Row(c, "Back to the lobby", "Press twice, so a stray click can't end your match", 1), "Go to lobby", "danger", 1, function(b) App.BackToLobby(function(text) b.Text = text end) end)
	p.Update.Info = function()
		local d = App.Data
		local name = SR.MapName()
		Say(facts[1], name ~= SR.UNKNOWN and name or "Not found yet")
		Say(facts[2], d.Wave ~= nil and tostring(d.Wave) or "–")
		Say(facts[3], d.Cash ~= nil and ("$" .. U.Short(d.Cash) .. (AR.GameCash() and "" or "  (from the screen)")) or "–")
		Say(facts[4], d.Hp and App.HpText(d.Hp, d.Max) or "–")
		local u, bu = Tele.WaveUsed, Tele.HpUsed
		local function from(x, pinned, label) return x and ((pinned and "Chosen by you" or "Automatic") .. "  ·  " .. (x.Kind == "screen" and "from the screen" or ("from " .. x.Kind)) .. "  ·  " .. label) or "Nothing found yet" end
		Say(waveFrom, from(u, Cfg.WaveSource, u and u.Inst and u.Inst.Name or ""))
		Say(baseFrom, from(bu, Cfg.BaseSource, bu and tostring(bu.Label) or ""))
		Redraw(pick, table.concat(AR.Loadout, "|"), function(f)
			if #AR.Loadout == 0 then Note(f, "Your loadout hasn't been found yet.", 1) end
			for i, n in ipairs(AR.Loadout) do
				local cost = AR.TowerCost(n)
				Button(f, n .. (cost and ("  $" .. U.Short(cost)) or ""), nil, i, function() App.AddGoal({ Kind = "tower", Name = n, Label = n }) end)
			end
		end)
		local sig = tostring(Cfg.TowerPics)
		for _, g in ipairs(App.Goals) do sig = sig .. "|" .. g.Label end
		Redraw(goals, sig, function(f)
			goalRows = {}
			if #App.Goals == 0 then Empty(f, "No goals yet", "Add an amount or a tower above.") end
			for i, g in ipairs(App.Goals) do
				local slot, _, dd, r = Row(f, g.Label, "", i, g.Kind == "tower" and g.Name or nil)
				r.Size = UDim2.new(1, 0, 0, 62)
				slot.Position = UDim2.new(1, 0, 0, 24)
				for _, pic in ipairs(r:GetChildren()) do if pic.Name == "TowerIcon" then pic.Position = UDim2.fromOffset(0, 8) end end
				Button(slot, "Remove", "ghost", 1, function()
					local at = table.find(App.Goals, g)
					if not at then return end
					table.remove(App.Goals, at)
					App.Flash("Removed the goal " .. g.Label, T.Sub, { "Undo", function()
						for _, x in ipairs(App.Goals) do if x.Label == g.Label then return end end
						table.insert(App.Goals, math.min(at, #App.Goals + 1), g)
					end })
					App.Refresh()
				end)
				table.insert(goalRows, { G = g, D = dd, Set = (Progress(r, { Position = UDim2.fromOffset(0, 52), Size = UDim2.new(1, 0, 0, 5) })) })
			end
		end)
		for _, r in ipairs(goalRows) do
			local cost = App.GoalCost(r.G)
			if cost and d.Cash then
				Say(r.D, string.format("$%s of $%s  ·  $%s to go", U.Short(d.Cash), U.Short(cost), U.Short(math.max(0, math.ceil(cost - d.Cash)))))
				r.Set(d.Cash / math.max(cost, 1), d.Cash >= cost and T.Good or T.Accent)
			else
				Say(r.D, cost and ("$" .. U.Short(cost)) or "Cost not known yet")
				r.Set(0)
			end
		end
	end

	-- Players
	Here.Tab = "Players"
	local plist = Holder(tabs[2], 1, 10)
	p.Update.Players = function()
		local placed, list, sig = App.PlacedBy(), {}, { tostring(Cfg.TowerPics) }
		for _, pl in ipairs(S.Players:GetPlayers()) do
			table.insert(list, { P = pl, Loadout = AR.LoadoutFromSlots(pl), Placed = placed[pl] or { N = 0, ByKey = {}, Names = {} } })
		end
		table.sort(list, function(a, b)
			if (a.P == LP) ~= (b.P == LP) then return a.P == LP end
			return string.lower(a.P.DisplayName) < string.lower(b.P.DisplayName)
		end)
		for _, x in ipairs(list) do
			table.insert(sig, x.P.UserId .. ":" .. table.concat(x.Loadout or {}, ","))
			for _, name in ipairs(x.Placed.Names) do table.insert(sig, name .. "=" .. x.Placed.ByKey[AR.Key(name)]) end
		end
		Redraw(plist, table.concat(sig, "|"), function(f)
			for i, x in ipairs(list) do
				local k, pl, on = Card(f, nil, i), x.P, x.Placed
				local h = Frame({ Parent = k, Size = UDim2.new(1, 0, 0, 46), LayoutOrder = 1 })
				Face(h, 38, UDim2.new(), pl.UserId)
				Label({ Parent = h, Text = pl.DisplayName, Font = T.Bold, Position = UDim2.fromOffset(50, 1), Size = UDim2.new(1, -110, 0, 18) })
				Label({ Parent = h, Text = x.Loadout and (on.N > 0 and (U.Plural(on.N, "tower") .. " on the map") or "No towers on the map") or (on.N > 0 and "Loadout hidden: towers they've placed" or "Loadout not visible yet"),
					Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, Position = UDim2.fromOffset(50, 20), Size = UDim2.new(1, -110, 0, 16) })
				if pl == LP then
					local you = Pill(h, "You", T.Good)
					you.AnchorPoint, you.Position = Vector2.new(1, 0), UDim2.new(1, 0, 0, 8)
				end
				local names = x.Loadout or on.Names
				if #names > 0 then
					local row = Wrap(k, 2, 8)
					for j, name in ipairs(names) do
						local n = on.ByKey[AR.Key(name)] or 0
						local t = Frame({ Parent = row, Size = UDim2.fromOffset(72, 64), LayoutOrder = j })
						Picture(t, name, 44, { Position = UDim2.fromOffset(14, 0) }, n == 0 and x.Loadout ~= nil)
						Label({ Parent = t, Text = n > 0 and (name .. " ×" .. n) or name, Font = T.Regular, TextSize = 10, TextColor3 = n > 0 and T.Text or T.Muted, TextXAlignment = Enum.TextXAlignment.Center, Position = UDim2.fromOffset(0, 48), Size = UDim2.new(1, 0, 0, 14) })
					end
				end
			end
		end)
	end
end

--// ==========================================================
--// PAGE: SETTINGS
--// ==========================================================
App.MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
function App.When(t)
	if type(t) ~= "number" or t <= 0 then return "never" end
	local now = os.time()
	local d, n, y = os.date("*t", t), os.date("*t", now), os.date("*t", now - 86400)
	local hm = string.format("%02d:%02d", d.hour, d.min)
	if d.year == n.year and d.yday == n.yday then return "today " .. hm end
	if d.year == y.year and d.yday == y.yday then return "yesterday " .. hm end
	return d.day .. " " .. App.MONTHS[d.month] .. (d.year ~= n.year and (" " .. d.year) or "")
end
function App.UseProfile(id)
	local e = Prof.Get(id)
	if not e then return end
	local ok, why = Prof.Pick(id)
	if not ok then App.Flash(why or "Couldn't switch profiles", T.Bad) return end
	App.Flash("Switching to " .. e.Name .. "...", T.Accent)
	if not App.Restart() then
		App.Refresh()
		App.Flash("Picked " .. e.Name .. ". Run Eleven again to start with it (this executor can't restart it by itself).", T.Warn)
	end
end
function App.PickAccent(name)
	Cfg.Accent = name
	Store.Save()
	T.SetAccent(name)
	Theme.Apply()
	table.clear(App.Sigs)   -- lists pick the new colour up when they're drawn again
	Reg.Dirty = true
	App.Refresh()
end
App.KeyBtns = {}
-- the keys you can set: setting, what it does, and the option it switches. Only the first two always need one
App.KEYS = {
	{ "ToggleKey", "Show / hide the window" }, { "UnloadKey", "Quit Eleven" }, { "HudKey", "Show / hide the overlay" },
	{ "ReplaceKey", "Auto-replace on / off", "AutoReplace" }, { "AbilityKey", "Auto-ability on / off", "AutoAbility" },
	{ "SkipKey", "Auto skip on / off", "AutoSkip" }, { "QueueKey", "Upgrade queue on / off", "UpgradeQueue" },
}
function App.KeyName(key) return Cfg[key] == "None" and "Not set" or Cfg[key] end
-- everything on the game screen out of the way (for a screenshot, say). Not saved: it's back the next time Eleven starts
function App.ToggleHud(quiet)
	if App.Booting or OV.Editing then return end
	App.HudOff, App.RailHover, Reg.Dirty = not App.HudOff, nil, true
	App.Hud.Enabled = not App.HudOff
	App.HideTip()
	if not quiet then App.Flash(App.HudOff and ("Overlay hidden. Press " .. App.KeyName("HudKey") .. " to bring it back.") or "The overlay is back", T.Sub) end
end
do
	local p, tabs = App.AddPage("Settings", "settings", { "General", "Overlay", "Profiles", "About" })
	local SIZES = { ["90%"] = 0.9, ["100%"] = 1, ["110%"] = 1.1, ["125%"] = 1.25 }
	local function sizeName()
		for k, v in pairs(SIZES) do if math.abs(v - (tonumber(Cfg.UIScale) or 1)) < 0.01 then return k end end
		return "100%"
	end
	local c = Card(tabs[1], "Appearance", 1)
	local slot = Row(c, "Accent colour", "The last one cycles through every colour", 1)
	local rainbow = {}
	for i = 0, 6 do table.insert(rainbow, ColorSequenceKeypoint.new(i / 6, Color3.fromHSV(i / 6 % 1, 0.6, 1))) end
	for i, a in ipairs(T.ACCENTS) do
		local b = Round(Click({ Parent = slot, Name = a[1], BackgroundColor3 = a[2] or T.White, BackgroundTransparency = 0, Size = UDim2.fromOffset(22, 22), LayoutOrder = i }), "full")
		if not a[2] then New("UIGradient", { Parent = b, Color = ColorSequence.new(rainbow), Rotation = 45 }) end
		local st = Stroke(b, 1, T.White)
		st.Thickness = 2
		Paint(b, function() st.Transparency = T.AccentName == a[1] and 0 or 1 end)
		Press(b, 0.9)
		Tip(b, a[1])
		b.MouseButton1Click:Connect(function()
			App.PickAccent(a[1])
			App.Flash("Accent colour: " .. a[1])
		end)
	end
	Split(c, 2)
	local setSize = Choice(Row(c, "Interface size", "It always fits your screen", 3), { "90%", "100%", "110%", "125%" }, sizeName(), 1, function(v)
		Cfg.UIScale = SIZES[v]
		Store.Save()
		App.Fit()
	end)
	Split(c, 4)
	SwitchRow(c, "Tower pictures", "Each tower's picture instead of its letters. Downloaded once", "TowerPics", 5, function() table.clear(App.Sigs) end)
	c = Card(tabs[1], "Motion", 2)
	local setScene = Choice(Row(c, "Background", "What moves behind the window", 1), App.SCENES, table.find(App.SCENES, Cfg.Scene) and Cfg.Scene or "Stars", 1, function(v)
		Cfg.Scene = v
		Store.Save()
		App.SetScene(v)
	end)
	Split(c, 2)
	SwitchRow(c, "Breathing outlines", "Switches that are on glow softly", "Breathing", 3)
	Split(c, 4)
	SwitchRow(c, "Reduce motion", "No sliding, spinning or shining, and no loading screen", "Calm", 5)
	Split(c, 6)
	Button(Row(c, "Loading screen", "Shows once when Eleven starts", 7), "Play it again", nil, 1, function() App.PlayIntro(true) end)
	c = Card(tabs[1], "Keyboard", 3)
	for i, k in ipairs(App.KEYS) do
		if i > 2 and Live.Lobby then break end   -- the rest is for matches
		local key = k[1]
		local at = i > 2 and 10 + i * 2 or i * 2
		App.KeyBtns[key] = Button(Row(c, k[2], nil, at), App.KeyName(key), nil, 1, function(b)
			if App.Binding and App.Binding.Btn == b then
				App.Binding = nil
				b.Text = App.KeyName(key)
				return
			end
			if App.Binding then App.Binding.Btn.Text = App.KeyName(App.Binding.Key) end
			App.Binding = { Key = key, Title = k[2], Btn = b, At = os.clock(), Free = i > 2 }
			b.Text = "Press a key..."
		end)
		if i < #App.KEYS then Split(c, at + 1) end
	end
	Pill(Row(c, "Cancel, close a tower or bring the camera back", nil, 6), "Esc", nil, 1)
	Split(c, 7)
	Pill(Row(c, "Search", nil, 8), "Ctrl + F", nil, 1)
	if not Live.Lobby then
		Split(c, 9)
		Note(c, "The ones below have no key until you give them one. To take a key off again, click it and press Backspace.", 10)
	end
	c = Card(tabs[1], "Starting up", 4)
	SwitchRow(c, "Open the window", "Off: only the overlay shows until you open it", "AutoOpen", 0)
	Split(c, 0)
	SwitchRow(c, "Start again after a teleport", "Eleven starts by itself in your next match, even if auto-execute doesn't", "LoadAfterTeleport", 1, function(v) if v then pcall(App.QueueTeleport) end end)
	Split(c, 2)
	SwitchRow(c, "Run in the lobby", "Guides, macros and settings in the lobby. Off: Eleven waits for a match", "LobbyWindow", 3)
	c = Card(tabs[1], "Troubleshooting", 5)
	if not Live.Lobby then
		Note(c, "If towers are missing from the list, try these in order.", 1)
		local fix = Wrap(c, 2)
		Button(fix, "Pick a tower", "primary", 1, function() App.BeginPick() end)
		Button(fix, "Find tower list", nil, 2, function() task.spawn(Hash.DeepScan) end)
		Button(fix, "Rescan folders", nil, 3, function() D.Scan() Reg.Dirty = true App.Flash("Folders rescanned", T.Sub) end)
		Split(c, 3)
	end
	SwitchRow(c, "Log tower remotes", "Writes every place, upgrade and sell call to the console and the report", "SpyLog", 4)
	Split(c, 5)
	slot = Row(c, "Reset", "Put the window back in the middle, or reset every setting", 6)
	Button(slot, "Centre window", nil, 1, function() Cfg.WinPos = false Store.Save() App.Fit() end)
	Twice(slot, "Reset all", 2, function()
		local keep = Cfg.PlaceFormat   -- what Eleven learned about placing stays
		for k, v in pairs(DEFAULTS) do Cfg[k] = type(v) == "table" and table.clone(v) or v end
		Cfg.PlaceFormat = keep
		Cfg.Page = "Settings"
		Store.Save()
		Store.Flush()
		App.Flash("Settings reset", T.Good)
		task.defer(App.Rebuild)
	end, "Sure?")

	-- Overlay
	Here.Tab = "Overlay"
	c = Card(tabs[2], "On the game screen", 1)
	Button(Row(c, "Layout", "Move, resize or hide each widget right where it is", 1), "Edit layout", "primary", 1, function() OV.Edit(true) end)
	Split(c, 2)
	OV.PresetSet = Choice(Row(c, "Preset", "Puts every widget back in its place", 3), OV.PRESET_NAMES, (OV.Data()).Preset, 1, function(v) OV.PickPreset(v) end)
	Split(c, 4)
	OV.SizeSet = Choice(Row(c, "Overlay size", "Auto follows your screen", 5), OV.SIZE_NAMES, OV.SizeName(), 1, function(v)
		Cfg.OverlayScale = OV.SIZES[v]
		Store.Save()
		App.Refresh()
	end)
	Split(c, 6)
	SwitchRow(c, "Notifications while the window is closed", "Pop-ups like \"Replaced EDJ\" even when you aren't in the window", "Toasts", 7)
	Split(c, 8)
	SwitchRow(c, "Floating button", "Opens the window while it's hidden. Drag it anywhere", "Launcher", 9)
	c = Card(tabs[2], "Widgets", 2)
	local shown = {}
	for i, w in ipairs({
		{ "topbar", "Top bar", "Wave, cash, base health and your automation. Click a pill to switch it" }, { "towers", "Tower rail", "Your towers with their level and abilities. Click one for its card" },
		{ "nextup", "Next upgrade", "The first tower in your upgrade queue and how close you are" }, { "goal", "Cash goal", "How far you are from each goal" },
		{ "guide", "Guide", "The step to do now while you follow a guide" },
	}) do
		if not Live.Lobby or w[1] == "guide" then
			if i > 1 and not Live.Lobby then Split(c, i * 2) end
			shown[w[1]] = Switch((Row(c, w[2], w[3], i * 2 + 1)), not OV.Rec(w[1]).H, function(v) OV.Show(w[1], v) end)
		end
	end
	p.Update.Overlay = function()
		for id, set in pairs(shown) do set(not OV.Rec(id).H) end
		OV.PresetSet((OV.Data()).Preset)
		OV.SizeSet(OV.SizeName())
	end
	if not Live.Lobby then
		c = Card(tabs[2], "On your towers", 3)
		SwitchRow(c, "Name tags", "A tag over each of your towers: name, level, hash, and a ring that shows its health", "Tags", 1, function() App.WorldRefresh() end)
		Split(c, 2)
		SwitchRow(c, "Outlines", "Traces each of your towers in its hash colour", "Glow", 3, function() App.WorldRefresh() end)
		Split(c, 4)
		SwitchRow(c, "Tags always", "Off: only while the window is open", "TagsAlways", 5, function() App.WorldRefresh() end)
		Split(c, 6)
		SwitchRow(c, "Outlines always", "Off: only while the window is open", "GlowAlways", 7, function() App.WorldRefresh() end)
		Note(c, "The tower you pick or point at in the window always lights up. Roblox draws 31 outlines at most; the nearest towers get them.", 8)
	end

	-- Profiles
	Here.Tab = "Profiles"
	c = Card(tabs[3], nil, 1)
	local setLink = Switch((Row(c, "Always open this profile on this account", "Other accounts keep the profile you pick on them. Handy for alts", 1)), Prof.LinkOf() ~= nil, function(v)
		Prof.Link(v)
		local e = Prof.Get()
		App.Flash(v and ("This account always opens with " .. (e and e.Name or "this profile")) or "This account uses the profile you picked last", v and T.Good or T.Sub)
		App.Refresh()
	end)
	local right
	c, right = Card(tabs[3], "Your profiles", 2)
	local count = Pill(right, "", T.Sub, 1)
	local plist, names, readAt = Holder(c, 1), {}, -99
	local function add(fromId)
		local id, why = Prof.Create(nil, fromId)
		if not id then App.Flash(why or "Couldn't add a profile", T.Bad) return end
		readAt = -99
		App.Refresh()
		local e = Prof.Get(id)
		App.Flash((fromId and "Copied as " or "Added ") .. (e and e.Name or "a profile") .. ". Click its name to rename it.", T.Good)
		if names[id] then pcall(function() names[id]:CaptureFocus() end) end
	end
	Button(right, "New profile", "primary", 2, function() add(nil) end)
	Note(c, "Shared by every profile: what Eleven learned about the game, your macros and guides, the keys and where the window and widgets sit.", 2)
	local function sig(idx)
		local parts = { Prof.Cur, tostring(Cfg.AutoReplace), tostring(Cfg.AutoAbility), tostring(Cfg.AutoSkip), tostring(Cfg.Accent), tostring(Store.Can) }
		for _, e in ipairs(idx.List) do table.insert(parts, table.concat({ e.Id, e.Name, e.Notes or "", e.Created, e.LastUsed, e.Uses, e.Matches }, ",")) end
		local links = {}
		for uid, id in pairs(idx.Accounts) do table.insert(links, uid .. "=" .. id .. "=" .. tostring(idx.Names[uid])) end
		table.sort(links)
		return table.concat(parts, "|") .. table.concat(links, ",")
	end
	-- renaming or writing notes doesn't draw the list again (that would take the button you click next away from under you)
	local function keep() App.Sigs[plist] = sig(Prof.Idx) App.PaintMe() end
	local function profile(f, i, e, idx)
		local own, cfg = e.Id == Prof.Cur, Prof.ReadCfg(e.Id)
		local r = Frame({ Parent = f, Size = UDim2.new(1, 0, 0, 112), LayoutOrder = i * 2 + 1 })
		local name = Field(r, "Name", e.Name, UDim2.new(0.5, 0, 0, 28))
		name.Position, name.FontFace, name.BackgroundTransparency, name.TextSize = UDim2.fromOffset(-10, 6), T.Bold, 1, 14
		names[e.Id] = name
		name.FocusLost:Connect(function(_, input)
			local okK, key = pcall(function() return input.KeyCode end)
			if not name.Parent or (okK and key == Enum.KeyCode.Escape) or name.Text == e.Name then name.Text = e.Name return end
			local new, why = Prof.Rename(e.Id, name.Text)
			if not new then
				name.Text = e.Name
				App.Flash(why or "Couldn't rename it", T.Warn)
				return
			end
			e.Name, name.Text = new, new
			keep()
			App.Flash("Renamed to " .. new, T.Good)
		end)
		local on = {}
		for _, k in ipairs({ { "AutoReplace", "Auto-replace" }, { "AutoAbility", "Auto-ability" }, { "AutoSkip", "Auto skip" } }) do if cfg[k[1]] then table.insert(on, k[2]) end end
		local links = {}
		for uid, pid in pairs(idx.Accounts) do if pid == e.Id then table.insert(links, uid == Prof.UserKey() and "this account" or ("@" .. tostring(idx.Names[uid] or uid))) end end
		Label({ Parent = r, Text = (#on > 0 and table.concat(on, ", ") or "No automation") .. "  ·  used " .. App.When(e.LastUsed) .. "  ·  " .. U.Plural(e.Matches, "match", "matches") .. (#links > 0 and ("  ·  always on " .. table.concat(links, ", ")) or ""),
			Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, Position = UDim2.fromOffset(0, 35), Size = UDim2.new(1, 0, 0, 17) })
		local notes = Field(r, "Notes: what it's for, which account, which maps...", e.Notes or "", UDim2.new(1, 0, 0, 44))
		notes.Position, notes.MultiLine, notes.TextWrapped, notes.TextYAlignment = UDim2.fromOffset(0, 58), true, true, Enum.TextYAlignment.Center
		notes.FocusLost:Connect(function()
			if not notes.Parent or notes.Text == (e.Notes or "") then return end
			local saved = Prof.SetNotes(e.Id, notes.Text)
			if not saved then return end
			e.Notes, notes.Text = saved, saved
			keep()
			App.Flash("Notes saved", T.Sub)
		end)
		local s = Frame({ Parent = r, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, 4), Size = UDim2.new(0.5, 0, 0, 30) })
		Line(s, 8, true)
		Button(s, "Copy", nil, 1, function() add(e.Id) end)
		if own then
			Pill(s, "In use", T.Good, 3)
			return
		end
		if e.Id ~= "main" then
			Twice(s, "Delete", 2, function()
				local ok, why = Prof.Delete(e.Id)
				if not ok then App.Flash(why or "Couldn't delete it", T.Bad) return end
				App.Flash("Deleted " .. e.Name, T.Sub)
				readAt = -99
				App.Refresh()
			end)
		end
		Button(s, "Use", "primary", 3, function() App.UseProfile(e.Id) end)
	end
	p.Update.Profiles = function()
		setLink(Prof.LinkOf() ~= nil)
		local okB, typing = pcall(function() return S.UserInputService:GetFocusedTextBox() end)
		if okB and typing and typing:IsDescendantOf(plist) then return end
		-- look at the file every 2 seconds (another Roblox window may change it)
		if os.clock() - readAt >= 2 or not Prof.Idx then
			readAt = os.clock()
			Prof.Idx = Prof.Read()
		end
		local idx = Prof.Idx
		SetPill(count, #idx.List .. " / " .. Prof.MAX, T.Sub)
		Redraw(plist, sig(idx), function(f)
			names = {}
			if not Store.Can then Note(f, "Profiles need file saving, and this executor has no writefile.", 0) end
			local list = table.clone(idx.List)
			if not Prof.Find(idx, Prof.Cur) then table.insert(list, { Id = Prof.Cur, Name = "Profile", Notes = "", Created = os.time(), LastUsed = os.time(), Uses = 1, Matches = 0 }) end
			table.sort(list, function(a, b)
				if (a.Id == Prof.Cur) ~= (b.Id == Prof.Cur) then return a.Id == Prof.Cur end
				if a.LastUsed ~= b.LastUsed then return a.LastUsed > b.LastUsed end
				return a.Created < b.Created
			end)
			for i, e in ipairs(list) do
				if i > 1 then Split(f, i * 2) end
				profile(f, i, e, idx)
			end
		end)
		App.PaintMe()
	end

	-- About
	Here.Tab = "About"
	c = Card(tabs[4], nil, 1)
	local h = Frame({ Parent = c, Size = UDim2.new(1, 0, 0, 64), LayoutOrder = 1 })
	Logo(h, 48, UDim2.fromOffset(0, 8))
	Label({ Parent = h, Text = "Eleven", Font = T.Bold, TextSize = 16, Position = UDim2.fromOffset(62, 10), Size = UDim2.new(1, -62, 0, 24) })
	Label({ Parent = h, Text = "Version " .. VERSION .. "  ·  tower HUD and automation for Tower Defense X", Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, Position = UDim2.fromOffset(62, 34), Size = UDim2.new(1, -62, 0, 17) })
	c = Card(tabs[4], "New in " .. VERSION, 2)
	for i, line in ipairs(App.NEWS) do if not Live.Lobby or i <= 1 then Note(c, "•   " .. line, i) end end
	c = Card(tabs[4], "This executor", 3)
	local exec = "Unknown"
	pcall(function()
		local n, v = identifyexecutor()
		exec = tostring(n) .. (v and (" " .. tostring(v)) or "")
	end)
	Fact(c, "Name", exec, 1)
	for i, x in ipairs({
		{ "Remote hook", typeof(hookmetamethod) == "function" }, { "Memory scan", typeof(getgc) == "function" },
		{ "Clipboard", typeof(setclipboard) == "function" or typeof(toclipboard) == "function" }, { "Settings file", Store.Can }, { "Pictures", App.AssetFn() ~= nil },
	}) do Fact(c, x[1], x[2] and "Ready" or "Missing", i + 1, x[2] and T.Good or T.Bad) end
	c = Card(tabs[4], "Performance, last minute", 4)
	local perf = {}
	for i, n in ipairs({ "Eleven's work per frame", "Share of a 60 FPS frame", "Slowest moment", "Requests sent to the game" }) do perf[i] = Fact(c, n, i == 1 and "Measuring..." or "", i) end
	Note(c, "Requests are placements, upgrades, abilities and votes. Eleven sends nothing else.", 5)
	c = Card(tabs[4], "Something not working?", 5)
	Button(Row(c, "Copy a report of everything Eleven sees", "To send in. It has no account details", 1), "Copy report", "primary", 1, function() App.Report() end)
	p.Update.About = function()
		local x = Perf.Summary()
		if x.Secs < 2 then return end
		local share = x.PerFrame / (1000 / 60) * 100
		Say(perf[1], string.format("%.2f ms", x.PerFrame))
		SetFact(perf[2], string.format("%.1f%%", share), share < 3 and T.Good or (share < 10 and T.Warn or T.Bad))
		Say(perf[3], string.format("%.1f ms", x.Worst))
		Say(perf[4], x.Sent == 0 and "None" or tostring(x.Sent))
	end
	-- after "Reset all": show the defaults everywhere
	function App.Rebuild()
		T.SetAccent(Cfg.Accent)
		Theme.Apply()
		table.clear(App.Sigs)
		for key, sets in pairs(App.Switches) do for _, set in ipairs(sets) do pcall(set, Cfg[key]) end end
		for k, b in pairs(App.KeyBtns) do b.Text = App.KeyName(k) end
		if App.HudOff then App.ToggleHud(true) end
		setSize(sizeName())
		setScene(Cfg.Scene)
		App.SetKeep(tostring(Cfg.RecordKeep))
		if App.SetSort then App.SetSort(Cfg.Sort) end
		App.SetScene(Cfg.Scene)
		App.Zoom(Cfg.Zoomed)
		App.Fit()
		App.PlaceLauncher()
		App.WorldRefresh()
		App.Go("Settings", "General")
	end
end
Here.Page = nil

--// ==========================================================
--// HEADER: map, search, hide, zoom, quit   ·   SIDEBAR: you
--// ==========================================================
do
	local right = Frame({ Parent = Head, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(480, 28) })
	Line(right, 4, true)
	local place = Round(Frame({ Parent = right, Name = "Map", BackgroundColor3 = T.Raised, Size = UDim2.fromOffset(0, 26), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = 0 }), "full")
	Stroke(place, 0.92)
	Pad(place, 0, 12, 0, 10)
	Line(place, 7)
	local mapDot = Round(Frame({ Parent = place, BackgroundColor3 = T.Good, Size = UDim2.fromOffset(6, 6), LayoutOrder = 1 }), "full")
	local mapName = Label({ Parent = place, Text = "Lobby", TextSize = 12, TextColor3 = T.Sub, Size = UDim2.new(0, 0, 1, 0), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = 2 })
	local find = Round(Frame({ Parent = right, BackgroundColor3 = T.Well, Size = UDim2.fromOffset(190, 28), LayoutOrder = 1 }), 8)
	local ring = Stroke(find, 0.87)
	Icon("search", find, UDim2.new(0, 10, 0.5, -8))(T.Muted)
	local box = New("TextBox", {
		Parent = find, Name = "Search", Text = "", PlaceholderText = S.UserInputService.KeyboardEnabled and "Search  ·  Ctrl+F" or "Search", PlaceholderColor3 = T.Muted, Font = T.Regular, TextSize = 13, TextColor3 = T.Text, BackgroundTransparency = 1,
		BorderSizePixel = 0, TextXAlignment = Enum.TextXAlignment.Left, ClearTextOnFocus = false, ClipsDescendants = true, Position = UDim2.fromOffset(34, 0), Size = UDim2.new(1, -42, 1, 0),
	})
	box.Focused:Connect(function() ring.Color = T.Edge Tween(ring, M.Fast, { Transparency = 0.15 }) end)
	box.FocusLost:Connect(function() ring.Color = T.Lift Tween(ring, M.Fast, { Transparency = 0.87 }) end)
	local hits = Round(Frame({ Parent = Win, Name = "Hits", BackgroundColor3 = T.Pop, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -108, 0, 44), Size = UDim2.fromOffset(260, 0), AutomaticSize = Enum.AutomaticSize.Y, Visible = false, ZIndex = 20 }), 10)
	Edge(hits, 0.78)
	local hitScale = New("UIScale", { Parent = hits })
	Pad(hits, 6)
	Stack(hits, 2)
	-- how well a name matches: 1 starts with it, 2 a word in it does, 3 it's somewhere in there
	local function rank(text, want)
		text = string.lower(text)
		local at = string.find(text, want, 1, true)
		if not at then return nil end
		return at == 1 and 1 or (string.find(string.sub(text, at - 1, at - 1), "%W") and 2 or 3)
	end
	local rows, at = {}, 1
	local function paint() for i, x in ipairs(rows) do x.B.BackgroundTransparency = i == at and 0.88 or 1 end end
	-- finds any option, page or tower (by name or #hash) and takes you there
	local function search()
		Clear(hits)
		rows, at = {}, 1
		local want, found = string.lower(GD.Trim(box.Text)), {}
		if want ~= "" then
			local towers = 0
			for _, e in ipairs(Reg.List) do
				if e.Mine and not e.Blocked and towers < 5 and string.find(string.lower(e.Name .. " #" .. tostring(e.Hash)), want, 1, true) then
					towers += 1
					table.insert(found, { 0, towers, e.Name .. " #" .. tostring(e.Hash), "Tower  ·  " .. App.LevelText(e.Level), function() App.Inspect(e.M) end })
				end
			end
			for i, e in ipairs(App.Index) do
				local r = e[1] ~= "" and (rank(e[1], want) or (#want > 2 and e[5] and string.find(string.lower(e[5]), want, 1, true) and 4)) or nil
				if r then table.insert(found, { r, i, e[1], e[1] == e[2] and "Page" or (e[2] .. (e[3] and ("  ›  " .. e[3]) or "")), function() App.Jump(e[2], e[3], e[4]) end }) end
			end
			table.sort(found, function(a, b)
				if a[1] ~= b[1] then return a[1] < b[1] end
				return a[2] < b[2]
			end)
			for n, f in ipairs(found) do
				if n > 7 then break end
				local b = Round(Click({ Parent = hits, Name = "Hit" .. n, BackgroundColor3 = T.Lift, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 40), LayoutOrder = n }), 6)
				Label({ Parent = b, Text = f[3], Position = UDim2.fromOffset(10, 4), Size = UDim2.new(1, -20, 0, 17) })
				Label({ Parent = b, Text = f[4], Font = T.Regular, TextSize = 11, TextColor3 = T.Muted, Position = UDim2.fromOffset(10, 21), Size = UDim2.new(1, -20, 0, 14) })
				local x = { B = b }
				function x.Open() box.Text = "" U.Safe("search", f[5]) end
				b.MouseEnter:Connect(function() at = n paint() end)
				b.MouseButton1Click:Connect(x.Open)
				rows[n] = x
			end
			paint()
			if #found == 0 then Label({ Parent = hits, Text = "Nothing found", Font = T.Regular, TextColor3 = T.Muted, TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.new(1, 0, 0, 34) }) end
		end
		if want ~= "" and not hits.Visible then
			hitScale.Scale = 0.95
			Tween(hitScale, M.Pop, { Scale = 1 })
		end
		hits.Visible = want ~= ""
	end
	box:GetPropertyChangedSignal("Text"):Connect(search)
	box.Focused:Connect(function() if box.Text ~= "" and not hits.Visible then search() end end)
	box.FocusLost:Connect(function(enter) if enter and rows[at] then rows[at].Open() end end)
	App.SearchBox = box
	function App.FocusSearch() if App.Open then box:CaptureFocus() end end
	On(S.UserInputService.InputBegan, function(i)
		if not hits.Visible then return end
		if i.KeyCode == Enum.KeyCode.Up or i.KeyCode == Enum.KeyCode.Down then
			if #rows > 0 and box:IsFocused() then
				at = (at - 1 + (i.KeyCode == Enum.KeyCode.Down and 1 or -1)) % #rows + 1
				paint()
			end
		elseif Pressed(i) then   -- a click anywhere else puts the results away
			local pos = Vector2.new(i.Position.X, i.Position.Y)
			if not App.Inside(hits, pos) and not App.Inside(find, pos) then hits.Visible = false end
		end
	end)
	function App.ClearSearch() box.Text = "" end
	local quit = -10
	local function head(i, icon, tip, cb)
		local red = icon == "x"
		local b = Round(Click({ Parent = right, Name = icon, BackgroundColor3 = red and T.Bad or T.Lift, BackgroundTransparency = 1, Size = UDim2.fromOffset(28, 28), LayoutOrder = i + 1 }), 8)
		local set = Icon(icon, b, UDim2.new(0.5, -8, 0.5, -8))
		b.MouseEnter:Connect(function() Tween(b, M.Fast, { BackgroundTransparency = red and 0.86 or 0.93 }) set(red and T.Bad or T.Text) end)
		b.MouseLeave:Connect(function() Tween(b, M.Fast, { BackgroundTransparency = 1 }) set(T.Sub) end)
		Press(b, 0.92)
		Tip(b, tip)
		b.MouseButton1Click:Connect(cb)
	end
	function App.Zoom(on, smooth)
		Cfg.Zoomed = on and true or false
		local s = App.SIZES[Cfg.Zoomed and 2 or 1]
		if smooth then Tween(Win, 0.3, { Size = UDim2.fromOffset(s[1], s[2]) }) else Win.Size = UDim2.fromOffset(s[1], s[2]) end
		App.Fit()
	end
	App.Zoom(Cfg.Zoomed)
	head(1, "min", "Hide", function() App.SetOpen(false) end)
	head(2, "zoom", "Bigger window", function() App.Zoom(not Cfg.Zoomed, true) Store.Save() end)
	head(3, "x", "Quit (click twice)", function()
		if os.clock() - quit < 2.5 then G.Eleven.Unload() return end
		quit = os.clock()
		App.Flash("Click × again to quit Eleven (or press " .. Cfg.UnloadKey .. ")", T.Bad)
	end)

	local me = Click({ Parent = Side, Name = "Me", AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 12, 1, -10), Size = UDim2.new(1, -24, 0, 54) })
	Frame({ Parent = me, BackgroundColor3 = T.Lift, BackgroundTransparency = 0.94, Size = UDim2.new(1, 0, 0, 1) })
	local face = Face(me, 34, UDim2.fromOffset(6, 12))
	Stroke(face, 0.8)
	local dot = Round(Frame({ Parent = me, BackgroundColor3 = T.Good, Position = UDim2.fromOffset(31, 37), Size = UDim2.fromOffset(9, 9), ZIndex = 2 }), "full")
	Stroke(dot, 0, T.WinBot).Thickness = 2
	Label({ Parent = me, Text = LP.DisplayName, Font = T.Bold, TextSize = 13, Position = UDim2.fromOffset(50, 12), Size = UDim2.new(1, -50, 0, 17) })
	local prof = Label({ Parent = me, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, Position = UDim2.fromOffset(50, 29), Size = UDim2.new(1, -50, 0, 16) })
	table.insert(App.Slides, { me, me.Position })
	function App.PaintMe()
		local e = Prof.Get()
		Say(prof, (e and e.Name or "Main") .. "  ›")
	end
	App.PaintMe()
	me.MouseButton1Click:Connect(function() App.Go("Settings", "Profiles") end)

	-- the map in the top bar, and the small badges next to the pages
	function App.UpdateMarks()
		if not Live.Lobby then
			local name = SR.MapName()
			local known = name ~= SR.UNKNOWN
			Say(mapName, known and name or "Map not found yet")
			mapDot.BackgroundColor3 = known and T.Good or T.Warn
			local mine = App.MineCount()
			App.Nav.Towers.Badge(mine > 0 and tostring(mine) or nil, T.Sub)
			local waiting = Cfg.AutoReplace and #AR.Queue or 0
			App.Nav.Automation.Badge(waiting > 0 and tostring(waiting) or ((Cfg.AutoReplace or Cfg.AutoAbility or Cfg.AutoSkip) and "On" or nil), waiting > 0 and T.Warn or T.Good)
			App.Nav.Match.Badge(tostring(#S.Players:GetPlayers()), T.Sub)
		end
		App.Nav.Strategy.Badge(SR.Recording and "REC" or (GD.Run and "On" or nil), SR.Recording and T.Bad or T.Good)
	end
end

-- what to say under the step you're on: what it still needs
function App.GuideState(s)
	local d = App.Data or {}
	if Live.Lobby then return "Join a match and the guide carries on there.", T.Sub end
	if s.Wave and type(d.Wave) == "number" and d.Wave < s.Wave then return "Wait for wave " .. s.Wave .. " (it's wave " .. d.Wave .. ")", T.Warn end
	local R = GD.Run
	local okS, have, need, what = false, nil, nil, nil
	if R then
		local ok2, _, h, n, w = pcall(GD.Status, R.G, R.I, GD.Mine())
		okS, have, need, what = ok2, h, n, w
	end
	if not okS then have = nil end
	local auto = Cfg.GuideUpgrade and s.Spec and GD.Auto or nil
	if s.K == "place" and s.Tower then
		if have and what and what ~= "placed" then
			return have .. " of " .. need .. " " .. what .. "  ·  " .. (auto and (auto.Why or "buying them for you") or "upgrade them"), auto and auto.Warn and T.Warn or T.Sub
		end
		if have and auto and auto.Why then return have .. " of " .. need .. " placed  ·  " .. auto.Why, auto.Warn and T.Warn or T.Sub end
		local left = (have and need) and math.max(1, need - have) or (s.Count or 1)
		local okC, cost = pcall(AR.TowerCost, s.Tower)
		local cash = d.Cash
		local count = (have and (s.Count or 1) > 1) and (have .. " of " .. need .. " placed  ·  ") or ""
		if okC and type(cost) == "number" then
			cost = cost * left
			if type(cash) == "number" and cash < cost then return count .. "$" .. U.Short(cost) .. "  ·  $" .. U.Short(cost - cash) .. " to go", T.Warn end
			return count .. "$" .. U.Short(cost) .. "  ·  " .. (count ~= "" and "enough cash" or "you can afford it"), T.Good
		end
		return count .. "Place it and this moves on by itself", T.Sub
	end
	if s.K == "upgrade" and auto then
		local say = auto.Why or "buying it for you"
		if have and need and need > 1 then return have .. " of " .. need .. " " .. tostring(what) .. "  ·  " .. say, auto.Warn and T.Warn or T.Sub end
		return string.upper(string.sub(say, 1, 1)) .. string.sub(say, 2), auto.Warn and T.Warn or T.Sub
	end
	if s.K == "upgrade" then
		if have and need and need > 1 then return have .. " of " .. need .. " " .. tostring(what) .. "  ·  moves on by itself", T.Sub end
		return "Upgrade it and this moves on by itself", T.Sub
	end
	if s.K == "sell" then
		if have and need and have - need > 1 then return "Remove " .. (have - need) .. " more and this moves on", T.Sub end
		return "Remove it and this moves on by itself", T.Sub
	end
	return "Press Next when it's done", T.Sub
end
--// ==========================================================
--// OVERLAY WIDGETS  (what stays on the game screen while the window is hidden)
--// ==========================================================
local Over = {}   -- what fills each widget, by its id
local function Glass(parent, props, r)
	props.Parent, props.BackgroundColor3, props.BackgroundTransparency = parent, T.Pop, 0.05
	local f = Round(Click(props), r or 12)
	return f, Edge(f, 0.8)
end
-- what the automation is busy with right now, one short line each
function App.TopActivity()
	local items = {}
	if Cfg.AutoReplace then
		local work = App.ARWork()
		local w = work[1]
		if w then
			table.insert(items, (w.Busy and (w.Up and "Upgrading " or "Placing ") or "Waiting: ") .. w.Name .. ((not w.Busy and w.Why) and (" (" .. tostring(w.Why) .. ")") or "") .. (#work > 1 and ("  ·  " .. (#work - 1) .. " more") or ""))
		end
	end
	if Cfg.AutoAbility then
		local any, ready, soon = App.NextAbility()
		if any and ready == 0 and soon < math.huge and soon > 0 and soon <= 5 then table.insert(items, "Next ability in " .. math.ceil(soon) .. "s") end
	end
	return items
end
if not Live.Lobby then
	do -- top bar: the match at a glance, and your automation as pills you can click
		local w = OV.Add("topbar", "Top bar", Hud, Vector2.new(560, 48), function() return true end)
		local col = Frame({ Parent = w.F, Size = UDim2.new(), AutomaticSize = Enum.AutomaticSize.XY })
		Stack(col, 6).HorizontalAlignment = Enum.HorizontalAlignment.Center
		local bar = Glass(col, { Name = "Bar", Size = UDim2.fromOffset(0, 48), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = 1 }, 14)
		Pad(bar, 0, 10, 0, 10)
		Line(bar, 14)
		local open = Frame({ Parent = bar, Name = "Logo", Size = UDim2.fromOffset(28, 28), LayoutOrder = 1 })
		Logo(open, 28)
		local hit = Click({ Parent = open, Size = UDim2.fromScale(1, 1), ZIndex = 3 })
		hit.MouseButton1Click:Connect(function() App.ToggleWindow() end)
		Tip(hit, "Show or hide the window")
		local vals = {}
		for i, k in ipairs({ "Wave", "Cash", "Base", "Towers" }) do
			local f = Frame({ Parent = bar, Size = UDim2.fromOffset(i == 2 and 58 or 42, 48), LayoutOrder = 1 + i })
			Label({ Parent = f, Text = k, Font = T.Regular, TextSize = 10, TextColor3 = T.Muted, Position = UDim2.fromOffset(0, 7), Size = UDim2.new(1, 0, 0, 13) })
			vals[k] = Label({ Parent = f, Text = "–", Font = T.Bold, TextSize = 14, Position = UDim2.fromOffset(0, 20), Size = UDim2.new(1, 0, 0, 20) })
		end
		-- returns set(colour of its dot, or nil for off; text) and the pill
		local function pill(i, text, cb)
			local b = Round(Click({ Parent = bar, Name = text, BackgroundColor3 = T.White, BackgroundTransparency = 0.95, Size = UDim2.fromOffset(0, 28), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = 10 + i }), "full")
			Pad(b, 0, 12, 0, 10)
			Line(b, 7)
			local dot = Round(Frame({ Parent = b, BackgroundColor3 = T.Muted, Size = UDim2.fromOffset(7, 7), LayoutOrder = 1 }), "full")
			local l = Label({ Parent = b, Text = text, TextSize = 12, TextColor3 = T.Sub, Size = UDim2.fromOffset(0, 28), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = 2 })
			b.MouseEnter:Connect(function() b.BackgroundTransparency = 0.89 end)
			b.MouseLeave:Connect(function() b.BackgroundTransparency = 0.95 end)
			b.MouseButton1Click:Connect(function() U.Safe("top bar " .. text, cb) end)
			return function(color, words)
				dot.BackgroundColor3, l.TextColor3 = color or T.Muted, color and T.Text or T.Sub
				Say(l, words or text)
			end, b
		end
		local function toggle(key) return function() App.SetOption(key, not Cfg[key]) end end
		local replace = pill(1, "Replace", toggle("AutoReplace"))
		local abilities = pill(2, "Abilities", toggle("AutoAbility"))
		local skip = pill(3, "Skip", toggle("AutoSkip"))
		local rec, recPill = pill(4, "Rec", function() App.OpenOn("Strategy", "Macro") end)
		local lay = Round(Click({ Parent = bar, Name = "EditLayout", BackgroundColor3 = T.White, BackgroundTransparency = 1, Size = UDim2.fromOffset(30, 30), LayoutOrder = 20 }), 8)
		local set = Icon("settings", lay, UDim2.fromOffset(7, 7))
		lay.MouseEnter:Connect(function() lay.BackgroundTransparency = 0.9 set(T.Text) end)
		lay.MouseLeave:Connect(function() lay.BackgroundTransparency = 1 set(T.Sub) end)
		lay.MouseButton1Click:Connect(function() U.Safe("edit layout", OV.Edit, true) end)
		Tip(lay, "Edit layout")
		-- under the bar: what the automation is busy with, only while it is
		local now = Glass(col, { Name = "Now", Size = UDim2.fromOffset(0, 28), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = 2, Visible = false }, 8)
		Pad(now, 0, 12, 0, 12)
		local words = Label({ Parent = now, Text = "", TextSize = 12, TextColor3 = T.Sub, Size = UDim2.fromOffset(0, 28), AutomaticSize = Enum.AutomaticSize.X })
		Over.topbar = function()
			local d = App.Data
			Say(vals.Wave, d.Wave ~= nil and tostring(d.Wave) or "–")
			Say(vals.Cash, d.Cash ~= nil and ("$" .. U.Short(d.Cash)) or "–")
			local f = d.Hp and d.Max and d.Max > 0 and math.clamp(d.Hp / d.Max, 0, 1) or nil
			Say(vals.Base, f and (math.floor(f * 100 + 0.5) .. "%") or (d.Hp and U.Short(d.Hp) or "–"))
			vals.Base.TextColor3 = f and U.HealthColor(f) or T.Text
			Say(vals.Towers, tostring((App.MineCount())))
			local waiting = Cfg.AutoReplace and #AR.Queue or 0
			replace(Cfg.AutoReplace and (waiting > 0 and T.Warn or T.Good) or nil, waiting > 0 and ("Replace  " .. waiting) or "Replace")
			abilities(Cfg.AutoAbility and T.Good or nil)
			skip(Cfg.AutoSkip and T.Good or nil)
			recPill.Visible = SR.Recording and SR.Rec and true or false
			if recPill.Visible then rec(T.Bad, "Rec  " .. #SR.Rec.Steps) end
			local items = App.TopActivity()
			now.Visible = #items > 0
			if #items > 0 then Say(words, table.concat(items, "      ")) end
		end
	end
	do -- your towers down the side; click one for its card
		local ROW = 42
		-- your towers in the order you placed them, then the ones auto-replace is putting back
		local function items()
			local list, back = {}, {}
			for _, e in ipairs(Reg.List) do if e.Mine and not e.Blocked then table.insert(list, e) end end
			if Cfg.AutoReplace then for _, q in ipairs(AR.Queue) do table.insert(back, q) end end
			return list, back
		end
		local w = OV.Add("towers", "Tower rail", Hud, Vector2.new(204, 220), function()
			local a, b = items()
			return #a + #b > 0
		end)
		local wrap = Frame({ Parent = w.F, Size = UDim2.new(), AutomaticSize = Enum.AutomaticSize.XY })
		Line(wrap, 8)
		local rail = Frame({ Parent = wrap, Size = UDim2.fromOffset(204, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 1 })
		Stack(rail, 4)
		local card = Glass(wrap, { Name = "TowerCard", Size = UDim2.fromOffset(256, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 2, Visible = false })
		Pad(card, 12, 14, 12, 14)
		Stack(card, 0)
		local rows, live = {}, {}
		-- the ability on a tower you'd want to know about: "Ready", "8s", or "Aim"
		local function ability(obj)
			local list = AB.List(obj)
			local pick = list[1]
			for _, a in ipairs(list) do if a.Auto then pick = a break end end
			if not pick then return nil end
			if not pick.Auto then return "Aim", T.Sub end
			if AB.Ready(pick.Ab) then return "Ready", T.Good end
			local cd = AB.Cooldown(pick.Ab)
			return cd > 0 and (math.ceil(cd) .. "s") or "–", T.Warn
		end
		local function current() return App.RailSel ~= nil and AR.FindByHash(App.RailSel) or nil end
		local function drawCard(e)
			live = { Up = {}, Ab = {} }
			local h = Frame({ Parent = card, Size = UDim2.new(1, 0, 0, 48), LayoutOrder = 1 })
			Picture(h, e.Name, 40)
			Label({ Parent = h, Text = e.Name, Font = T.Bold, TextSize = 14, Position = UDim2.fromOffset(50, 2), Size = UDim2.new(1, -78, 0, 19) })
			Label({ Parent = h, Text = "#" .. tostring(e.Hash) .. "  ·  Level " .. App.LevelText(e.Level), Font = T.Regular, TextSize = 11, TextColor3 = T.Muted, Position = UDim2.fromOffset(50, 22), Size = UDim2.new(1, -50, 0, 15) })
			local x = Click({ Parent = h, Name = "Close", AnchorPoint = Vector2.new(1, 0), Position = UDim2.fromScale(1, 0), Size = UDim2.fromOffset(22, 22) })
			Icon("close", x, UDim2.fromOffset(3, 3))(T.Sub)
			x.MouseButton1Click:Connect(function() App.RailSel = nil App.Refresh() end)
			local hash = e.Hash
			for path = 1, #(AR.ParseLevel(e.Level) or {}) do
				local slot, t = Row(card, "", nil, 1 + path)
				live.Up[path] = { T = t, B = Button(slot, "", nil, 1, function() App.CardUpgrade(hash, path) end) }
			end
			for i, a in ipairs(AB.List(e.Obj)) do
				if i > 4 then break end
				table.insert(live.Ab, { A = a, B = Button((Row(card, a.Name, nil, 10 + i)), "", nil, 1, function() App.CardAbility(a) end) })
			end
			Switch((Row(card, "Replace if it dies", nil, 20)), AR.Allowed(e.Name), function(v) App.AllowTower(e.Name, v) end)
			local foot = Frame({ Parent = card, Size = UDim2.new(1, 0, 0, 38), LayoutOrder = 30 })
			Line(foot, 6)
			Button(foot, "Focus camera", nil, 1, function()
				local cur = current()
				if not cur then return end
				App.ToggleFocus(cur.M)
			end)
			Button(foot, "Queue, details", nil, 2, function()
				local cur = current()
				if not cur then return end
				App.Inspect(cur.M)
				App.SetOpen(true)
			end)
		end
		local function updateCard(e)
			local cash, lv = App.Data.Cash, AR.ParseLevel(e.Level) or {}
			for path, u in pairs(live.Up) do
				local cost, cur = AR.UpCost(e.Obj, e.Name, path), lv[path] or 0
				local can = cost and (cash == nil or cash >= cost)
				Say(u.T, "Path " .. path .. "    " .. cur .. (cost and ("  →  " .. (cur + 1)) or ""))
				Say(u.B, App.Buying(e.Hash, path) and "Buying…" or (cost and ("$" .. U.Short(cost)) or "Max"))
				u.B.TextColor3 = can and T.Good or T.Muted
			end
			for _, a in ipairs(live.Ab) do
				local text, col = "Not now", T.Muted
				if not a.A.Auto then
					text = "Aim in game"
				elseif AB.Ready(a.A.Ab) then
					text, col = "Use", T.Good
				else
					local cd = AB.Cooldown(a.A.Ab)
					if cd > 0 then text = "Ready in " .. math.ceil(cd) .. "s" end
				end
				Say(a.B, text)
				a.B.TextColor3 = col
			end
		end
		Over.towers = function()
			local list, back = items()
			-- as many rows as fit in about two thirds of the screen
			local max = math.clamp(math.floor((OV.ViewSize().Y / math.max(w.Scale.Scale, 0.1) * 0.62 - 18) / (ROW + 4)), 3, 16)
			local all = #list + #back
			local show = all > max and max - 1 or all
			local sig = { tostring(Cfg.TowerPics), show, all }
			for i, e in ipairs(list) do
				if i > show then break end
				local q = e.Hash ~= nil and UQ.Find(e.Hash)
				table.insert(sig, tostring(e.Hash) .. e.Name .. tostring(e.Level) .. (q and UQ.Text(q.Target) or ""))
			end
			for _, q in ipairs(back) do table.insert(sig, "back " .. q.Name) end
			Redraw(rail, table.concat(sig, "|"), function(f)
				rows = {}
				if App.RailHover then App.RailHover, Reg.Dirty = nil, true end
				-- on a plate of its own, so it's readable over any map
				Pad(Round(Label({ Parent = f, Name = "Title", Text = "Your towers  ·  " .. #list, Font = T.Bold, TextSize = 11, TextColor3 = T.Sub, BackgroundColor3 = T.Pop, BackgroundTransparency = 0.05, Size = UDim2.fromOffset(0, 22), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = 0 }), 8), 0, 10, 0, 10)
				for i = 1, show do
					local e, q = list[i], back[i - #list]
					local name = e and e.Name or q.Name
					local b, st = Glass(f, { Name = "Row" .. i, Size = UDim2.new(1, 0, 0, ROW), LayoutOrder = i }, 10)
					Picture(b, name, 32, { Position = UDim2.fromOffset(5, 5) }, e == nil)
					Label({ Parent = b, Text = name, Font = T.Bold, TextSize = 12, TextColor3 = e and T.Text or T.Sub, Position = UDim2.fromOffset(46, 5), Size = UDim2.new(1, -108, 0, 17) })
					local l = Label({ Parent = b, Text = "", Font = T.Regular, TextSize = 10, TextColor3 = T.Muted, Position = UDim2.fromOffset(46, 22), Size = UDim2.new(1, -108, 0, 14) })
					local p = Pill(b, "", T.Sub)
					p.AnchorPoint, p.Position = Vector2.new(1, 0.5), UDim2.new(1, -8, 0.5, 0)
					local r = { Hash = e and e.Hash, Q = q, St = st, L = l, Pill = p }
					-- pointing at a row lights its tower up on the map, even with the window closed
					local function model()
						local cur = r.Hash ~= nil and AR.FindByHash(r.Hash)
						return cur and cur.M or nil
					end
					b.MouseEnter:Connect(function()
						b.BackgroundColor3 = T.Toast
						if st.Transparency > 0 then st.Transparency = 0.6 end
						r.Lit = model()
						App.RailHover, Reg.Dirty = r.Lit, true
					end)
					b.MouseLeave:Connect(function()
						b.BackgroundColor3 = T.Pop
						if st.Transparency > 0 then st.Transparency = 0.8 end
						if r.Lit and App.RailHover == r.Lit then App.RailHover, Reg.Dirty = nil, true end
					end)
					b.MouseButton2Click:Connect(function() App.ToggleFocus(model()) end)
					b.MouseButton1Click:Connect(function()
						if r.Q then
							App.Flash(name .. " is being put back: " .. tostring(r.Q.Why or "waiting"), T.Sub)
						elseif r.Hash == nil then
							App.Flash("The game hasn't told Eleven this tower's number yet", T.Sub)
						else
							App.RailSel = not (App.RailSel ~= nil and Hash.Same(App.RailSel, r.Hash)) and r.Hash or nil
							App.Refresh()
						end
					end)
					rows[i] = r
				end
				if all > show then
					local b = Glass(f, { Name = "More", Size = UDim2.new(1, 0, 0, 28), Text = "+" .. (all - show) .. " more  ·  open the list", TextSize = 11, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Center, LayoutOrder = 99 }, 10)
					b.MouseButton1Click:Connect(function() App.OpenOn("Towers") end)
				end
			end)
			for i, r in ipairs(rows) do
				local e = list[i]
				if e then
					local q = e.Hash ~= nil and UQ.Find(e.Hash)
					Say(r.L, "Level " .. App.LevelText(e.Level) .. (q and ("  →  " .. UQ.Text(q.Target)) or ""))
					local text, col = ability(e.Obj)
					r.Pill.Visible = text ~= nil
					if text then SetPill(r.Pill, text, col) end
					local sel = App.RailSel ~= nil and Hash.Same(App.RailSel, e.Hash)
					r.St.Color, r.St.Transparency = sel and T.Edge or T.Lift, sel and 0 or 0.8
				else
					Say(r.L, r.Q == AR.Placing and "placing it now" or tostring(r.Q.Why or "waiting"))
					r.Pill.Visible = true
					SetPill(r.Pill, "Back", T.Warn)
				end
			end
			-- the card follows its tower, and closes when the tower is gone
			local e = current()
			if e and not e.Mine then e = nil end
			if App.RailSel ~= nil and not e then App.RailSel = nil end
			card.Visible = e ~= nil
			if not e then App.Sigs[card] = nil return end
			card.LayoutOrder = w.R.A[1] == 1 and 0 or 2   -- on the side towards the middle of the screen
			Redraw(card, table.concat({ tostring(e.Hash), e.Name, tostring(e.Level), #AB.List(e.Obj), tostring(AR.Allowed(e.Name)), tostring(Cfg.TowerPics) }, "|"), function() drawCard(e) end)
			updateCard(e)
		end
	end
	do -- the next upgrade in the queue, and how close you are to it
		local w = OV.Add("nextup", "Next upgrade", Hud, Vector2.new(260, 66), function() return #UQ.List > 0 end)
		local c = Glass(w.F, { Name = "Next", Size = UDim2.fromOffset(260, 66) })
		Label({ Parent = c, Text = "Next upgrade", Font = T.Regular, TextSize = 11, TextColor3 = T.Muted, Position = UDim2.fromOffset(14, 9), Size = UDim2.fromOffset(120, 14) })
		local more = Label({ Parent = c, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Muted, TextXAlignment = Enum.TextXAlignment.Right, Position = UDim2.fromOffset(134, 9), Size = UDim2.fromOffset(112, 14) })
		local title = Label({ Parent = c, Text = "", Font = T.Bold, TextSize = 12, Position = UDim2.fromOffset(14, 24), Size = UDim2.fromOffset(232, 17) })
		local bar = Progress(c, { Position = UDim2.fromOffset(14, 50), Size = UDim2.fromOffset(100, 5) })
		local sub = Label({ Parent = c, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Right, Position = UDim2.fromOffset(120, 45), Size = UDim2.fromOffset(126, 14) })
		c.MouseButton1Click:Connect(function() App.OpenOn("Automation", "Upgrades") end)
		Over.nextup = function()
			local q = UQ.List[1]
			if not q then return end
			Say(title, q.Name .. " #" .. tostring(q.Hash) .. "  →  " .. UQ.Text(q.Target))
			Say(more, #UQ.List > 1 and ("+" .. (#UQ.List - 1) .. " more") or "")
			local cur, path = AR.FindByHash(q.Hash), nil
			local lv = cur and AR.ParseLevel(cur.Level)
			if lv then for p = 1, #q.Target do if lv[p] and lv[p] < q.Target[p] then path = p break end end end
			local cost, cash = path and AR.UpCost(cur.Obj, cur.Name, path), App.Data.Cash
			if not Cfg.UpgradeQueue then
				bar(0)
				Say(sub, "paused")
			elseif cost and cash then
				bar(cash / math.max(cost, 1), cash >= cost and T.Good or T.Accent)
				Say(sub, cash >= cost and ("$" .. U.Short(cost) .. "  ·  buying") or ("$" .. U.Short(math.ceil(cost - cash)) .. " to go"))
			else
				bar(0)
				Say(sub, tostring(q.Why or "waiting"))
			end
		end
	end
	do -- your cash goals, under the top bar
		local w = OV.Add("goal", "Cash goal", Hud, Vector2.new(300, 46), function() return #App.Goals > 0 end)
		local c = Glass(w.F, { Name = "Goal", Size = UDim2.fromOffset(300, 46) })
		local n = Label({ Parent = c, Text = "", Font = T.Bold, TextSize = 12, Position = UDim2.fromOffset(14, 8), Size = UDim2.fromOffset(150, 16) })
		local s = Label({ Parent = c, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Right, Position = UDim2.fromOffset(150, 8), Size = UDim2.fromOffset(136, 16) })
		local bar = Progress(c, { Position = UDim2.fromOffset(14, 31), Size = UDim2.fromOffset(272, 5) })
		c.MouseButton1Click:Connect(function() App.OpenOn("Match", "Info") end)
		Over.goal = function()
			local g, cash = App.Goals[1], App.Data.Cash
			if not g then return end
			local cost, more = App.GoalCost(g), #App.Goals > 1 and ("  ·  +" .. (#App.Goals - 1)) or ""
			Say(n, "Goal: " .. g.Label)
			if cost and cash then
				Say(s, (cash >= cost and "you have it" or ("$" .. U.Short(math.ceil(cost - cash)) .. " to go")) .. more)
				bar(cash / math.max(cost, 1), cash >= cost and T.Good or T.Accent)
			else
				Say(s, (cost and ("$" .. U.Short(cost)) or "cost not known yet") .. more)
				bar(0)
			end
		end
	end
end
do -- the guide you're following: what to do now and what's next
	local w = OV.Add("guide", "Guide", Hud, Vector2.new(320, 220), function() return GD.Run ~= nil end)
	local c = Glass(w.F, { Name = "GuideCard", Size = UDim2.fromOffset(320, 0), AutomaticSize = Enum.AutomaticSize.Y })
	Pad(c, 12, 14, 12, 14)
	Stack(c, 8)
	local info, state, folded, setAuto
	App.BindSwitch("GuideUpgrade", function(v) if setAuto then setAuto(v) end end)
	local function draw(R, check, missing, showLoad)
		local g, n = R.G, #R.G.Steps
		setAuto = nil
		local s, done = g.Steps[R.I], R.I > n
		local h = Frame({ Parent = c, Size = UDim2.new(1, 0, 0, 34), LayoutOrder = 1 })
		Label({ Parent = h, Text = g.Name, Font = T.Bold, TextSize = 14, Size = UDim2.new(1, -70, 0, 18) })
		Label({ Parent = h, Text = done and "Finished" or ("Step " .. R.I .. " of " .. n), Font = T.Regular, TextSize = 11, TextColor3 = T.Muted, Position = UDim2.fromOffset(0, 19), Size = UDim2.new(1, -70, 0, 14) })
		for i, o in ipairs({ { folded and "zoom" or "min", function() folded = not folded App.Refresh() end }, { "x", function() App.EndGuide() end } }) do
			local b = Round(Click({ Parent = h, Name = o[1], BackgroundColor3 = T.White, BackgroundTransparency = 0.95, Position = UDim2.new(1, -60 + (i - 1) * 32, 0, 3), Size = UDim2.fromOffset(28, 28) }), 8)
			Icon(o[1], b, UDim2.fromOffset(6, 6))(T.Sub)
			b.MouseButton1Click:Connect(o[2])
		end
		Progress(c, { Size = UDim2.new(1, 0, 0, 4), LayoutOrder = 2 })(n > 0 and math.min(R.I - 1, n) / n or 0)
		if showLoad then
			local l, miss = Frame({ Parent = c, Size = UDim2.new(1, 0, 0, 28), LayoutOrder = 3 }), {}
			Line(l, 5)
			for i, x in ipairs(check) do
				if i <= 9 then Picture(l, x.Name, 28, { LayoutOrder = i }, x.Have == false) end
				if x.Have == false then table.insert(miss, x.Name) end
			end
			Label({ Parent = c, Text = missing == nil and "The towers it needs" or (#miss > 0 and ("Not in your loadout: " .. table.concat(miss, ", ")) or "Your loadout has every tower it needs"), Font = T.Regular, TextSize = 11,
				TextColor3 = missing == nil and T.Sub or (#miss > 0 and T.Warn or T.Good), TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 15), LayoutOrder = 4 })
		end
		info = Label({ Parent = c, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Sub, Size = UDim2.new(1, 0, 0, 15), LayoutOrder = 5, Visible = not folded })
		local now = Round(Frame({ Parent = c, BackgroundColor3 = T.Accent, BackgroundTransparency = 0.86, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 6 }), 10)
		Paint(now, function() now.BackgroundColor3 = T.Accent end)
		Pad(now, 10, 12, 10, 12)
		if not done and s.Tower then Picture(now, s.Tower, 36) else U.Avatar(now, done and "✓" or (s.K == "note" and "i" or "!"), 36) end
		local t = Frame({ Parent = now, Position = UDim2.fromOffset(46, 0), Size = UDim2.new(1, -46, 0, 0), AutomaticSize = Enum.AutomaticSize.Y })
		Stack(t, 2)
		local function line(text, order, font, size, color)
			return Label({ Parent = t, Text = text, Font = font, TextSize = size, TextColor3 = color, TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, size + 3), LayoutOrder = order })
		end
		if not done and s.Wave then line("Wave " .. s.Wave, 1, T.Bold, 11, T.Glow) end
		line(done and "That's every step. Nice." or GD.Describe(s), 2, T.Bold, 14, T.Text)
		if not done and s.Tip then line(s.Tip, 3, T.Regular, 11, T.Text) end
		state = line(done and "Press End to close the guide" or "", 4, T.Regular, 11, T.Sub)
		local levels = false   -- any step left that buys something?
		for i = R.I, n do levels = levels or g.Steps[i].Spec ~= nil end
		if levels and not folded then
			local a = Frame({ Parent = c, Name = "Auto", Size = UDim2.new(1, 0, 0, 24), LayoutOrder = 7 })
			Label({ Parent = a, Text = "Buy the upgrades for me", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Size = UDim2.new(1, -60, 1, 0) })
			local slot = Frame({ Parent = a, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.fromScale(1, 0.5), Size = UDim2.fromOffset(0, 24), AutomaticSize = Enum.AutomaticSize.X })
			Line(slot, 0, true)
			setAuto = Switch(slot, Cfg.GuideUpgrade, function(v) App.SetOption("GuideUpgrade", v) end)
		end
		local b = Frame({ Parent = c, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 8 })
		Line(b, 8, true)
		if R.I > 1 then Button(b, "Back", nil, 1, function() GD.Back() App.Refresh() end) end
		Button(b, done and "End" or "Next", "primary", 2, function()
			local run = GD.Run
			if run and run.I > #run.G.Steps then
				GD.End()
				App.Flash("Guide finished. Nice.", T.Good)
			else
				GD.Next()
			end
			App.Refresh()
		end)
		if not folded then
			for i = R.I + 1, math.min(n, R.I + 3) do
				local x = g.Steps[i]
				local r = Frame({ Parent = c, Size = UDim2.new(1, 0, 0, 20), LayoutOrder = 8 + i - R.I })
				if x.Tower then Picture(r, x.Tower, 18, { Position = UDim2.fromOffset(0, 1) }) end
				Label({ Parent = r, Text = (x.Wave and ("Wave " .. x.Wave .. "  ·  ") or "") .. GD.Describe(x), Font = T.Regular, TextSize = 11, TextColor3 = T.Muted, Position = UDim2.fromOffset(26, 0), Size = UDim2.new(1, -26, 1, 0) })
			end
		end
		-- a step that just moved on by itself lights up for a moment
		if R.MovedAt and os.clock() - R.MovedAt < 1 then
			now.BackgroundTransparency = 0.5
			Tween(now, 0.6, { BackgroundTransparency = 0.86 })
		end
	end
	Over.guide = function()
		local R = GD.Run
		if not R then return end
		local check, missing = GD.LoadoutCheck(R.G)
		local showLoad = #check > 0 and (Live.Lobby or R.I <= 1 or (missing or 0) > 0) and not folded
		Redraw(c, table.concat({ tostring(R.Rev or 0), tostring(R.G.Id), R.I, #R.G.Steps, tostring(R.G.Updated), tostring(missing), tostring(showLoad), tostring(folded), tostring(Cfg.TowerPics), T.AccentName }, "|"), function() draw(R, check, missing, showLoad) end)
		local d, bits, other = App.Data, {}, false
		if R.G.Map and R.G.Map ~= "" then
			local here = not Live.Lobby and SR.MapName() or nil
			other = here and here ~= SR.UNKNOWN and not SR.MapSame(here, R.G.Map) or false
			table.insert(bits, other and ("For " .. R.G.Map .. ", this is " .. here) or R.G.Map)
		end
		if Live.Lobby then
			table.insert(bits, "Lobby")
		else
			if d.Wave ~= nil then table.insert(bits, "Wave " .. tostring(d.Wave)) end
			if d.Cash ~= nil then table.insert(bits, "$" .. U.Short(d.Cash)) end
		end
		Say(info, table.concat(bits, "  ·  "))
		info.TextColor3 = other and T.Warn or T.Sub
		local s = R.G.Steps[R.I]
		if s then
			local text, color = App.GuideState(s)
			Say(state, text)
			state.TextColor3 = color
		end
	end
end

-- the floating button: opens the window while it's hidden. Drag it anywhere
App.Launch = Frame({ Parent = Hud, Name = "Launcher", AnchorPoint = HALF, Position = UDim2.fromOffset(52, 124), Size = UDim2.fromOffset(52, 52), Visible = false })
do
	local scale = New("UIScale", { Parent = App.Launch })
	local b = Round(Click({ Parent = App.Launch, Name = "Button", BackgroundColor3 = T.White, Size = UDim2.fromScale(1, 1) }), 16)
	b.BackgroundTransparency = 0
	New("UIGradient", { Parent = b, Color = ColorSequence.new(T.WinTop, T.WinBot), Rotation = 90 })
	local st = Stroke(b, 0.3, T.Edge)
	Paint(st, function() st.Color = T.Edge end)
	table.insert(FX.Breath, { st, function() return true end })
	Logo(b, 28, UDim2.fromOffset(12, 12))
	-- its place is kept as a share of the screen, so it stays put on any size of screen
	function App.PlaceLauncher()
		local vp, at = OV.ViewSize(), type(Cfg.LauncherPos) == "table" and Cfg.LauncherPos or {}
		App.Launch.Position = UDim2.fromOffset(math.clamp(OV.Number(at[1], 0, 1, 52 / vp.X) * vp.X, 30, vp.X - 30), math.clamp(OV.Number(at[2], 0, 1, 124 / vp.Y) * vp.Y, 30, vp.Y - 30))
	end
	App.PlaceLauncher()
	local moved = false
	Draggable(b, function()
		local p = App.Launch.Position
		moved = false
		return function(d)
			if d.Magnitude < 6 and not moved then return end
			moved = true
			App.Launch.Position = UDim2.fromOffset(p.X.Offset + d.X, p.Y.Offset + d.Y)
		end, function()
			if not moved then return end
			local vp, at = OV.ViewSize(), App.Launch.Position
			Cfg.LauncherPos = { math.floor(at.X.Offset / vp.X * 1000 + 0.5) / 1000, math.floor(at.Y.Offset / vp.Y * 1000 + 0.5) / 1000 }
			Store.Save()
			App.PlaceLauncher()
		end
	end)
	b.MouseEnter:Connect(function() Tween(scale, M.Fast, { Scale = 1.06 }) end)
	b.MouseLeave:Connect(function() Tween(scale, M.Fast, { Scale = 1 }) end)
	b.MouseButton1Down:Connect(function() Tween(scale, M.Press, { Scale = 0.95 }) end)
	b.MouseButton1Click:Connect(function() if not moved then App.SetOpen(true) end end)
	function App.ShowLauncher(v)
		if v and not App.Launch.Visible then
			scale.Scale = 0.6
			Tween(scale, M.Pop, { Scale = 1 })
		end
		App.Launch.Visible = v
	end
end

-- a strip over the game while you teach an aimed ability or pick a tower
App.Prompt = Round(Frame({ Parent = Top, Name = "Prompt", BackgroundColor3 = T.Pop, BackgroundTransparency = 0.04, AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -170), Size = UDim2.fromOffset(540, 0), AutomaticSize = Enum.AutomaticSize.Y, Visible = false, ZIndex = 30 }), 14)
do
	local st = Stroke(App.Prompt, 0.2, T.Edge)
	Paint(st, function() st.Color = T.Edge end)
	Pad(App.Prompt, 10, 12, 10, 16)
	local scale = New("UIScale", { Parent = App.Prompt })
	local words = Label({ Parent = App.Prompt, Text = "", TextSize = 13, TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, -84, 0, 28) })
	local b = Button(App.Prompt, "Cancel", "danger", 1, function()
		if App.Mode == "pick" then App.EndPick() end
		if AA.Teaching then
			local name = AA.Teaching.Name
			AA.StopTeach("cancelled")
			App.AimTaught(false, "Stopped teaching " .. tostring(name) .. ".")
		end
		App.Refresh()
	end)
	b.AnchorPoint, b.Position = Vector2.new(1, 0.5), UDim2.fromScale(1, 0.5)
	function App.UpdatePrompt()
		local text
		if App.Mode == "pick" then
			text = "Click one of your towers to pick it. Esc cancels."
		elseif AA.Teaching then
			text = "Teaching " .. tostring(AA.Teaching.Name) .. ": use it on any " .. tostring(AA.Teaching.Tower or "of these towers") .. " and aim it where you normally would."
		end
		App.Prompt.Visible = text ~= nil and not App.Booting
		if text then
			Say(words, text)
			scale.Scale = math.min(OV.Global(), (OV.ViewSize().X - 24) / 540)
		end
	end
end

function App.UpdateOverlay()
	OV.Sync()
	for _, w in ipairs(OV.List) do
		local fn = Over[w.Id]
		if fn and w.F.Visible then
			local ok, err = pcall(fn)
			if not ok then App.Oops("widget " .. w.Id, err) end
		end
	end
	-- with the top bar hidden too, the button always shows, so there's a way back in
	local bar = OV.W.topbar
	App.ShowLauncher(not App.Open and not App.Booting and not OV.Editing and (Cfg.Launcher or not bar or bar.R.H) and true or false)
	App.UpdatePrompt()
	App.UpdateMarks()
	if OV.Editing then OV.PlaceBoxes() end
end

--// ==========================================================
--// EDIT LAYOUT  (drag a widget to move it, its corner dot to resize it, Hide / Show)
--// ==========================================================
OV.Dim = Click({ Parent = Hud, Name = "Dim", BackgroundColor3 = rgb(8, 9, 13), BackgroundTransparency = 0.42, Size = UDim2.fromScale(1, 1), ZIndex = 0, Visible = false })
OV.Boxes = Frame({ Parent = Top, Name = "Boxes", Size = UDim2.fromScale(1, 1), Visible = false })
OV.Tool = Round(Frame({ Parent = Top, Name = "EditBar", BackgroundColor3 = T.Pop, BackgroundTransparency = 0.03, AnchorPoint = HALF, Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(470, 0), AutomaticSize = Enum.AutomaticSize.Y, ZIndex = 20, Visible = false }), 14)
do
	Edge(OV.Tool, 0.76)
	OV.ToolScale = New("UIScale", { Parent = OV.Tool })
	Pad(OV.Tool, 16, 18, 16, 18)
	Stack(OV.Tool, 0)
	local h = Click({ Parent = OV.Tool, Name = "Head", Size = UDim2.new(1, 0, 0, 40), LayoutOrder = 1 })
	Label({ Parent = h, Text = "Edit layout", Font = T.Bold, TextSize = 15, Size = UDim2.new(1, -170, 0, 22) })
	Label({ Parent = h, Text = "Every Eleven widget on your screen", Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, Position = UDim2.fromOffset(0, 21), Size = UDim2.new(1, -170, 0, 16) })
	local right = Frame({ Parent = h, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, 4), Size = UDim2.fromOffset(160, 28) })
	Line(right, 8, true)
	OV.UndoBtn = Button(right, "Undo", nil, 1, function() OV.Undo() end)
	Button(right, "Done", "primary", 2, function() OV.Edit(false) end)
	Draggable(h, function()
		local p = OV.Tool.Position
		return function(d) OV.Tool.Position = UDim2.new(p.X.Scale, p.X.Offset + d.X, p.Y.Scale, p.Y.Offset + d.Y) end
	end)
	Note(OV.Tool, "Drag a widget to move it, and its corner dot to resize it. Edges and other widgets pull it into line. Ctrl+Z takes the last change back, Esc or Done finishes.", 2)
	Split(OV.Tool, 3)
	OV.PresetSet2 = Choice(Row(OV.Tool, "Preset", "Puts every widget back", 4), OV.PRESET_NAMES, (OV.Data()).Preset, 1, function(v) OV.PickPreset(v) end)
	OV.SizeSet2 = Choice(Row(OV.Tool, "Size", nil, 5), OV.SIZE_NAMES, OV.SizeName(), 1, function(v)
		OV.Keep()
		Cfg.OverlayScale = OV.SIZES[v]
		Store.Save()
		App.Refresh()
	end)
end
-- while you edit, the layout from before each change is kept, so it can be taken back
OV.Past = {}
function OV.Look()
	local o, side = OV.Data()
	return S.HttpService:JSONEncode({ P = o.Preset, W = side, Z = Cfg.OverlayScale })
end
function OV.Keep()
	if not OV.Editing then return end
	local now = OV.Look()
	if OV.Past[#OV.Past] ~= now then table.insert(OV.Past, now) end
	if #OV.Past > 40 then table.remove(OV.Past, 1) end
	OV.PaintUndo()
end
function OV.PaintUndo() OV.UndoBtn.TextColor3 = #OV.Past > 0 and T.Text or T.Faint end
function OV.Undo()
	if not OV.Editing or OV.Moving then return end
	local now, last = OV.Look(), nil
	repeat last = table.remove(OV.Past) until last == nil or last ~= now   -- a click that changed nothing doesn't count
	OV.PaintUndo()
	if not last then App.Flash("Nothing to undo", T.Sub) return end
	local ok, was = pcall(function() return S.HttpService:JSONDecode(last) end)
	if not ok or type(was) ~= "table" then return end
	local o = OV.Data()
	o.Preset, o[Live.Lobby and "L" or "M"], Cfg.OverlayScale = was.P, type(was.W) == "table" and was.W or {}, tonumber(was.Z) or 0
	Store.Save()
	OV.PresetSet(o.Preset)
	OV.PresetSet2(o.Preset)
	OV.SizeSet2(OV.SizeName())
	App.Refresh()
	task.delay(0.1, function() if OV.Editing then OV.PlaceBoxes() end end)
end
function OV.PickPreset(name)
	OV.Keep()
	local o = OV.Data()
	o.Preset = name
	o[Live.Lobby and "L" or "M"] = {}
	Store.Save()
	OV.PresetSet(name)
	OV.PresetSet2(name)
	App.Flash("Layout: " .. name .. ". Every widget is back in its place.")
	App.Refresh()
end
function OV.Show(id, v)
	OV.Keep()
	local r = OV.Rec(id)
	r.H = not v
	OV.SetRec(id, r)
	App.Refresh()
	local w = OV.W[id]
	if v and w and not OV.Editing then
		local ok, has = pcall(w.Shown)
		if ok and not has then App.Flash(w.Name .. " is on. It shows up as soon as there's something in it.", T.Sub) end
	end
end
-- where a widget is on the screen. One that's hidden or empty right now takes its usual size
function OV.Rect(w)
	local size = w.F.AbsoluteSize
	if w.F.Visible and size.X > 20 and size.Y > 20 then return OV.Abs(w.F, w.Gui), size end
	size = w.Ghost * w.Scale.Scale
	local r, vp = w.R, OV.ViewSize()
	return Vector2.new(math.clamp(r.A[1] * (vp.X - size.X) + r.X, 0, math.max(0, vp.X - size.X)), math.clamp(r.A[2] * (vp.Y - size.Y) + r.Y, 0, math.max(0, vp.Y - size.Y))), size
end
OV.Box = {}
function OV.MakeBox(w)
	local x = {}
	local box = Round(Click({ Parent = OV.Boxes, Name = w.Id, BackgroundColor3 = T.Accent, BackgroundTransparency = 0.88 }), 8)
	local st = Stroke(box, 0, T.Accent)
	st.Thickness = 2
	local tag = Pill(box, w.Name, T.White)
	tag.BackgroundTransparency, tag.Position = 0, UDim2.fromOffset(6, 6)
	Paint(box, function() box.BackgroundColor3, st.Color, tag.BackgroundColor3, tag.TextColor3 = T.Accent, T.Accent, T.Accent, T.On end)
	local eye = Button(box, "Hide", nil, 1, function() OV.Show(w.Id, w.R.H) end)
	eye.AnchorPoint, eye.Position, eye.Size = Vector2.new(1, 0), UDim2.new(1, -6, 0, 6), UDim2.fromOffset(0, 22)
	eye.BackgroundColor3, eye.BackgroundTransparency = T.Lift, 0.8
	local dot = Round(Click({ Parent = box, Name = "Resize", BackgroundColor3 = T.White, AnchorPoint = HALF, Size = UDim2.fromOffset(14, 14), ZIndex = 3 }), "full")
	dot.BackgroundTransparency = 0
	function x.Place()
		local at, size = OV.Rect(w)
		box.Position, box.Size = UDim2.fromOffset(at.X, at.Y), UDim2.fromOffset(size.X, size.Y)
		-- the dot sits on the corner that moves when the widget grows
		dot.Position = UDim2.fromScale(w.R.A[1] == 1 and 0 or 1, w.R.A[2] == 1 and 0 or 1)
		st.Transparency = w.R.H and 0.6 or 0
		Say(eye, w.R.H and "Show" or "Hide")
	end
	Draggable(box, function()
		local from, size = OV.Rect(w)
		local left, top = from.X, from.Y
		local moved = false
		return function(d)
			moved, OV.Moving = true, w
			left, top = OV.Snap(w, from + d, size)
			w.F.AnchorPoint, w.F.Position = Vector2.zero, UDim2.fromOffset(left, top)
			box.Position = UDim2.fromOffset(left, top)
		end, function()
			OV.Moving = nil
			if not moved then return end
			OV.Keep()
			local r = OV.Rec(w.Id)
			r.A, r.X, r.Y = OV.PinFor(left, top, size)
			OV.SetRec(w.Id, r)
			App.Refresh()
		end
	end)
	Draggable(dot, function()
		local r, wide = OV.Rec(w.Id), math.max(60, box.AbsoluteSize.X)
		local from = r.S
		local k = r.A[1] == 1 and -1 or (r.A[1] == 0.5 and 2 or 1)
		OV.Keep()
		return function(d)
			r.S = math.clamp(from * (1 + d.X * k / wide), 0.6, 1.8)
			OV.SetRec(w.Id, r)
			OV.Sync()
			x.Place()
		end, function() App.Refresh() end
	end, true)
	OV.Box[w.Id] = x
	return x
end
function OV.PlaceBoxes()
	for _, w in ipairs(OV.List) do
		if OV.Moving ~= w then (OV.Box[w.Id] or OV.MakeBox(w)).Place() end
	end
end
function OV.Edit(on)
	if OV.Editing == on or App.Booting then return end
	if on then
		if App.HudOff then App.ToggleHud(true) end
		OV.WasOpen = App.Open
		App.SetOpen(false)
	end
	OV.Editing, OV.Moving, OV.Past = on, nil, {}
	OV.PaintUndo()
	OV.Dim.Visible, OV.Boxes.Visible, OV.Tool.Visible = on, on, on
	OV.Tool.Position = UDim2.fromScale(0.5, 0.5)
	if on then
		local scale = math.clamp(math.min(1, (OV.ViewSize().X - 24) / 470), 0.5, 1)
		OV.Dim.BackgroundTransparency, OV.ToolScale.Scale = 1, scale * 0.92
		Tween(OV.Dim, M.Enter, { BackgroundTransparency = 0.42 })
		Tween(OV.ToolScale, M.Pop, { Scale = scale })
		OV.SizeSet2(OV.SizeName())
		OV.PresetSet2((OV.Data()).Preset)
	elseif OV.WasOpen then
		App.SetOpen(true)
	end
	App.Refresh()
	-- sizes settle a moment after the widgets are drawn
	if on then task.delay(0.1, function() if OV.Editing then OV.PlaceBoxes() end end) end
end

--// ==========================================================
--// ON YOUR TOWERS: name tags + outlines
--// A tag is a round pill over the tower with a point down to it, like a speech bubble. On its left a disc in the
--// tower's hash colour with its initials; the ring around the disc is its health (green, amber, red). Then its name
--// and level, and its hash under them. The outline traces the tower in its hash colour; the tower you pick or
--// point at in the window gets a soft fill and a white edge, and its tag gets a ring in its colour.
--// They show while the window is open, or all the time with the "always" settings.
--// ==========================================================
function App.Adornee(m)
	if m:IsA("BasePart") then return m end
	return m.PrimaryPart or m:FindFirstChildWhichIsA("BasePart", true)
end
function App.TagsOn() return Cfg.Tags and (Cfg.TagsAlways or App.Open) end
function App.GlowOn() return Cfg.Glow and (Cfg.GlowAlways or App.Open) end
function App.Hot(m) return App.RailHover == m or (App.Open and (App.Sel == m or App.Hover == m)) end
function App.Tag(e)
	local t = App.Tags[e.M]
	if not t then
		local part = App.Adornee(e.M)
		if not part then return end
		local top = 3
		local ok, cf, size = pcall(function()
			if e.M:IsA("Model") then return e.M:GetBoundingBox() end
			return e.M.CFrame, e.M.Size
		end)
		if ok and cf and size then top = (cf.Position.Y + size.Y / 2) - part.Position.Y + 0.4 end
		t = {}
		t.Gui = U.New("BillboardGui", {
			Name = "ElevenTag", Adornee = part, AlwaysOnTop = true, LightInfluence = 0, MaxDistance = 220, ClipsDescendants = false,
			Size = UDim2.fromOffset(300, 64), SizeOffset = Vector2.new(0, 0.5), StudsOffsetWorldSpace = Vector3.new(0, top, 0), ResetOnSpawn = false,
		})
		-- everything sits in a box that shrinks with the distance, so the tag keeps its size next to the tower
		t.Box = U.Frame({ Parent = t.Gui, AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, 0), Size = UDim2.fromOffset(240, 50) })
		t.Scale = U.New("UIScale", { Parent = t.Box, Scale = 1 })
		t.Part = part
		-- the point under the pill
		t.Tail = U.Frame({ Parent = t.Box, BackgroundColor3 = T.Ink, BackgroundTransparency = 0.12, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.5, 0, 1, -8), Size = UDim2.fromOffset(10, 10), Rotation = 45 })
		U.Corner(2).Parent = t.Tail
		-- the pill
		t.Pill = U.Frame({ Parent = t.Box, AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -8), Size = UDim2.fromOffset(0, 36), AutomaticSize = Enum.AutomaticSize.X,
			BackgroundColor3 = T.Ink, BackgroundTransparency = 0.12 })
		U.Corner(UDim.new(1, 0)).Parent = t.Pill
		U.Pad(0, 14, 0, 5).Parent = t.Pill
		U.List(Enum.FillDirection.Horizontal, 8, nil, Enum.VerticalAlignment.Center).Parent = t.Pill
		t.Stroke = U.Stroke(1, T.White, 1.5)
		t.Stroke.Parent = t.Pill
		-- the disc: initials on the hash colour, health as the ring around it
		t.Disc = U.Frame({ Parent = t.Pill, BackgroundTransparency = 0, Size = UDim2.fromOffset(26, 26), LayoutOrder = 1 })
		U.Corner(UDim.new(1, 0)).Parent = t.Disc
		t.Ring = U.Stroke(0, T.Good, 2.5)
		t.Ring.Parent = t.Disc
		t.Init = U.Text({ Parent = t.Disc, Font = T.Bold, TextSize = 10, TextColor3 = T.White, TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.fromScale(1, 1), TextTruncate = Enum.TextTruncate.None })
		local rows = U.Frame({ Parent = t.Pill, Size = UDim2.fromOffset(0, 30), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = 2 })
		U.List(Enum.FillDirection.Vertical, 0, nil, Enum.VerticalAlignment.Center).Parent = rows
		t.Top = U.Text({ Parent = rows, RichText = true, Font = T.Bold, TextSize = 13, TextColor3 = T.Text, AutomaticSize = Enum.AutomaticSize.X, Size = UDim2.fromOffset(0, 16), LayoutOrder = 1, TextTruncate = Enum.TextTruncate.None })
		t.Hash = U.Text({ Parent = rows, Font = T.Font, TextSize = 10, TextColor3 = T.Sub, AutomaticSize = Enum.AutomaticSize.X, Size = UDim2.fromOffset(0, 12), LayoutOrder = 2, TextTruncate = Enum.TextTruncate.None })
		t.Gui.Parent = App.Host
		App.Tags[e.M] = t
	end
	t.Seen = App.Frame
	local hot = App.Hot(e.M)
	local col = e.Color or T.Muted
	t.Gui.Enabled = true
	t.Disc.BackgroundColor3 = col
	local init = U.Initials(e.Name)
	if t.Init.Text ~= init then t.Init.Text = init end
	local txt = U.Esc(e.Name)
	if e.Level then txt ..= '  <font size="11" color="' .. T.Hex(T.Sub) .. '">' .. U.Esc(App.LevelText(e.Level)) .. "</font>" end
	if t.Top.Text ~= txt then t.Top.Text = txt end
	local h = e.Hash ~= nil and ("#" .. tostring(e.Hash)) or "no hash"
	if t.Hash.Text ~= h then t.Hash.Text = h end
	t.Hash.TextColor3 = e.Hash ~= nil and col:Lerp(T.White, 0.35) or T.Muted
	local okH, hp, max = pcall(Hash.Health, e.Obj, e.M)
	if okH and hp and max and max > 0 then
		local f = math.clamp(hp / max, 0, 1)
		t.Ring.Color = U.HealthColor(f)
		t.Ring.Transparency = 0
	else
		t.Ring.Color = T.White
		t.Ring.Transparency = 0.75
	end
	t.Pill.BackgroundTransparency = hot and 0.02 or 0.12
	t.Tail.BackgroundTransparency = hot and 0.02 or 0.12
	t.Stroke.Color = col
	t.Stroke.Transparency = hot and 0 or 1
	t.Hot = hot
	App.ScaleTag(t)
end
-- tags shrink as the camera moves away (like the towers do) and stop growing when it comes close
App.TAG_NEAR = 40   -- studs from the camera where a tag shows at its full size
function App.ScaleTag(t, campos)
	if not t.Gui.Enabled or not t.Part then return end
	if not campos then
		local cam = workspace.CurrentCamera
		if not cam then return end
		campos = cam.CFrame.Position
	end
	local ok, pos = pcall(function() return t.Part.Position end)
	if not ok then return end
	local d = (pos - campos).Magnitude
	local sc = math.clamp(App.TAG_NEAR / math.max(d, 1), 0.3, 1.05) * (t.Hot and 1.1 or 1)
	if math.abs(t.Scale.Scale - sc) > 0.005 then t.Scale.Scale = sc end
end
function App.ScaleTags()
	local cam = workspace.CurrentCamera
	if not cam then return end
	local campos = cam.CFrame.Position
	for _, t in pairs(App.Tags) do App.ScaleTag(t, campos) end
end
function App.Light(e, rank)
	local h = App.Lights[e.M]
	local hot = App.Hot(e.M)
	if not (hot or App.GlowOn()) or rank > 31 then
		if h then h.Enabled = false App.LightSeen[e.M] = App.Frame end
		return
	end
	if not h then
		h = U.New("Highlight", { Name = "ElevenGlow", Adornee = e.M, DepthMode = Enum.HighlightDepthMode.AlwaysOnTop, Parent = App.World })
		App.Lights[e.M] = h
	end
	local col = e.Color or T.Muted
	h.Enabled = true
	if hot then
		h.FillColor = col
		h.FillTransparency = 0.6
		h.OutlineColor = T.White
		h.OutlineTransparency = 0
	else
		h.FillColor = col
		h.FillTransparency = 1
		h.OutlineColor = col
		h.OutlineTransparency = 0.1
	end
	App.LightSeen[e.M] = App.Frame
end
-- show / hide the tags and outlines after a setting or the window changed
function App.WorldRefresh()
	Reg.Dirty = true
	pcall(App.Sync)
end

--// ==========================================================
--// SYNC  (the tower list -> tags, outlines, the open tower)
--// ==========================================================
function App.Sync()
	if Live.Lobby then return end
	App.Frame += 1
	local shown = {}
	for _, e in ipairs(Reg.List) do
		if e.Mine and not e.Blocked then table.insert(shown, e) end   -- only your own towers are tagged and outlined
	end
	-- outlines (Roblox draws 31 at most): the picked and pointed-at first, then the nearest
	local camPos = workspace.CurrentCamera and workspace.CurrentCamera.CFrame.Position
	local dist = {}
	for _, e in ipairs(shown) do
		local p = camPos and D.Pivot(e.M)
		dist[e] = p and (p - camPos).Magnitude or math.huge
	end
	local ranked = table.clone(shown)
	local function prio(e) return (e.M == App.Sel and 0) or ((e.M == App.Hover or e.M == App.RailHover) and 1) or 2 end
	table.sort(ranked, function(a, b)
		local pa, pb = prio(a), prio(b)
		if pa ~= pb then return pa < pb end
		return dist[a] < dist[b]
	end)
	for i, e in ipairs(ranked) do App.Light(e, i) end
	for m, h in pairs(App.Lights) do
		if App.LightSeen[m] ~= App.Frame then h:Destroy() App.Lights[m] = nil App.LightSeen[m] = nil end
	end
	if App.TagsOn() then
		for _, e in ipairs(shown) do App.Tag(e) end
	end
	for m, t in pairs(App.Tags) do
		if t.Seen ~= App.Frame then t.Gui:Destroy() App.Tags[m] = nil end
	end
	-- the open tower follows its model (an upgrade replaces it)
	if App.Sel then
		local e = App.FindEntry(App.Sel)
		if not e then
			for _, x in ipairs(Reg.List) do
				if App.SelHash ~= nil and Hash.Same(x.Hash, App.SelHash) then e = x break end
			end
			if not e and App.SelHash == nil and App.SelPos then
				local bd = 3
				for _, x in ipairs(Reg.List) do
					local p = D.Pivot(x.M)
					if p and (p - App.SelPos).Magnitude < bd then e, bd = x, (p - App.SelPos).Magnitude end
				end
			end
			if e then
				if App.Focused == App.Sel then App.Focus(e.M, true) end
				App.Sel = e.M
			elseif not App.Sel.Parent or (App.SelHash ~= nil and next(Hash.Snap) ~= nil) then
				App.CloseInspector()
			end
		end
		if e then
			App.SelEntry = e
			App.SelHash = e.Hash
			App.SelPos = D.Pivot(e.M) or App.SelPos
		end
	end
	-- so does the camera when it's on a tower you picked in the rail
	if App.Focused and not App.Focused.Parent then
		local e = App.FocusHash ~= nil and AR.FindByHash(App.FocusHash)
		if e and e.M ~= App.Focused then App.Focus(e.M, true) else App.Unfocus() end
	end
end

--// ==========================================================
--// CAMERA + PICK
--// ==========================================================
function App.Focus(m, quiet)
	local part = m and App.Adornee(m)
	local cam = workspace.CurrentCamera
	if part and cam then
		local e = App.FindEntry(m)
		App.Focused, App.FocusHash = m, e and e.Hash
		cam.CameraSubject = part
		if not quiet then App.Flash("Camera on " .. (e and e.Name or m.Name) .. ". Esc brings it back.", T.Accent) end
	end
end
function App.Unfocus()
	if not App.Focused then return end
	App.Focused, App.FocusHash = nil, nil
	local hum = LP.Character and LP.Character:FindFirstChildOfClass("Humanoid")
	if hum and workspace.CurrentCamera then workspace.CurrentCamera.CameraSubject = hum end
end
function App.RayHit()
	local cam = workspace.CurrentCamera
	local mp = S.UserInputService:GetMouseLocation()
	local ray = cam:ViewportPointToRay(mp.X, mp.Y)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { LP.Character, cam }
	local r = workspace:Raycast(ray.Origin, ray.Direction * 1500, params)
	if r and r.Instance then
		local m = D.TowerFrom(r.Instance)
		if m and m:IsA("Model") and D.Size(m) <= 90 then return m end
	end
	local best, bd = nil, 70
	for _, e in ipairs(Reg.List) do
		local p = D.Pivot(e.M)
		if p then
			local v, on = cam:WorldToViewportPoint(p)
			if on then
				local d = (Vector2.new(v.X, v.Y) - mp).Magnitude
				if d < bd then best, bd = e.M, d end
			end
		end
	end
	if best then return best end
	return r and r.Instance and D.TowerFrom(r.Instance) or nil
end
-- pick a tower in the world: the window gets out of the way meanwhile
function App.BeginPick()
	App.Mode, App.PickClosed = "pick", App.Open
	App.SetOpen(false)
	App.Refresh()
end
function App.EndPick()
	App.Mode = nil
	if App.PickClosed then App.SetOpen(true) end
	App.PickClosed = nil
	App.Refresh()
end

--// ==========================================================
--// REPORT
--// ==========================================================
function App.Report()
	local out = { "Eleven " .. VERSION .. " report  " .. os.date("%Y-%m-%d %H:%M:%S") .. "  place " .. game.PlaceId }
	local pf = Perf.Summary()
	table.insert(out, string.format("performance (last %ds): %.2f ms per frame, %.1f ms per second, slowest %.1f ms, %d requests sent",
		pf.Secs, pf.PerFrame, pf.PerSec, pf.Worst, pf.Sent))
	table.insert(out, string.format("list: modules=%d tables=%d metas=%s swept=%d live=%d gc-objects=%d  |  remote hook=%s calls=%d",
		#Hash.Sources, #Hash.Registries, tostring(next(Hash.Metas) ~= nil), #Hash.Swept, Hash.Stats.Live, Hash.Stats.Gc, Hash.Stats.Spy, Hash.Stats.Calls))
	table.insert(out, string.format("settings: file=%s%s%s  ui-scale=%s  accent=%s", tostring(Store.Can),
		Store.LoadError and ("  load-error=" .. Store.LoadError) or "", Store.Skipped and ("  skipped=" .. Store.Skipped) or "", tostring(Cfg.UIScale), tostring(Cfg.Accent)))
	do
		local e = Prof.Get()
		table.insert(out, string.format("profile: %s (%s)  of %d  linked-here=%s%s%s", e and e.Name or "?", Prof.Cur, Prof.Idx and #Prof.Idx.List or 0,
			tostring(Prof.LinkOf() ~= nil), Prof.LoadError and ("  load-error=" .. Prof.LoadError) or "", Prof.SaveError and ("  save-error=" .. Prof.SaveError) or ""))
	end
	table.insert(out, "")
	table.insert(out, "CONTAINERS")
	for c, why in pairs(D.Containers) do
		if c.Parent then table.insert(out, "  " .. c:GetFullName() .. "  [" .. why .. "]  children=" .. #c:GetChildren()) end
	end
	table.insert(out, "")
	table.insert(out, "TOWERS")
	for _, e in ipairs(Reg.List) do
		table.insert(out, string.format("  #%s  %s  lv=%s  src=%s  mine=%s  blocked=%s  %s", tostring(e.Hash), e.Name, tostring(e.Level), e.Src, tostring(e.Mine), tostring(e.Blocked), e.M:GetFullName()))
	end
	table.insert(out, "")
	table.insert(out, "WORKSPACE (top level)")
	for _, c in ipairs(workspace:GetChildren()) do
		if not c:IsA("BasePart") then
			local kids = c:GetChildren()
			local sample = {}
			for i = 1, math.min(4, #kids) do
				local k = kids[i]
				local attrs = {}
				for a, v in pairs(k:GetAttributes()) do
					table.insert(attrs, a .. "=" .. U.Fmt(v))
					if #attrs >= 5 then break end
				end
				table.insert(sample, k.ClassName .. ":" .. k.Name .. (#attrs > 0 and ("{" .. table.concat(attrs, ",") .. "}") or ""))
			end
			table.insert(out, "  " .. c.ClassName .. " " .. c.Name .. "  (" .. #kids .. ")  " .. table.concat(sample, "  "))
		end
	end
	local rem = S.ReplicatedStorage:FindFirstChild("Remotes")
	if rem then
		local names = {}
		for _, r in ipairs(rem:GetChildren()) do if Hash.Watched(r) then table.insert(names, r.Name) end end
		table.insert(out, "")
		table.insert(out, "REMOTES: " .. table.concat(names, ", "))
	end
	table.insert(out, "")
	table.insert(out, "LOADOUT (" .. tostring(AR.LoadoutFrom) .. ")")
	for _, n in ipairs(AR.Loadout) do table.insert(out, "  " .. n .. (AR.Allowed(n) and "" or "  (auto-replace off)")) end
	table.insert(out, "")
	table.insert(out, string.format("AUTO-REPLACE  on=%s  re-upgrade=%s  replace-sold=%s  format=%s  hook=%s  game-checks=%s",
		tostring(Cfg.AutoReplace), tostring(Cfg.ReUpgrade), tostring(Cfg.ReplaceSold), AR.Tpl and (AR.TplSaved and "saved" or "learned") or "none",
		tostring(AR.Hooked()), AR.GameMods and "yes" or "no"))
	table.insert(out, string.format("  %d replaced  %d upgrades  %d died  %d sold  ·  tracking %d  ·  limbo %d  ·  cash %s",
		AR.Stats.Replaced, AR.Stats.Upgrades, AR.Stats.Died, AR.Stats.Sold, AR.Count(AR.Known), AR.Count(AR.Limbo), tostring(AR.Cash())))
	for _, q in ipairs(AR.Queue) do
		table.insert(out, string.format("  waiting: %s (%s)  tries=%d  %s", q.Name, tostring(q.PlaceName), q.Tries, q == AR.Placing and "placing now" or tostring(q.Why)))
	end
	for job in pairs(AR.UpJobs) do table.insert(out, "  upgrading: " .. job.Name .. " (" .. job.Why .. ")") end
	for h, c in pairs(AR.Targets) do
		local e = AR.FindByHash(h)
		table.insert(out, string.format("  put back: %s #%s  now %s  was %s%s", c.Name, h, e and tostring(e.Level) or "gone", c.Target and table.concat(c.Target, " | ") or "?", c.Why and ("  (last stop: " .. c.Why .. ")") or ""))
	end
	table.insert(out, "")
	table.insert(out, string.format("ABILITIES  on=%s  used=%d", tostring(Cfg.AutoAbility), AB.Used))
	table.insert(out, "")
	for key, cd in pairs(AB.FullCd) do
		if cd > 0 then table.insert(out, string.format("  %s  cooldown %.1fs%s", key, cd, AB.ChainLast[key] and "  chained" or "")) end
	end
	table.insert(out, "")
	table.insert(out, "CASH GOALS")
	for _, g in ipairs(App.Goals) do table.insert(out, "  " .. g.Label .. "  $" .. tostring(App.GoalCost(g))) end
	table.insert(out, "")
	table.insert(out, string.format("UPGRADE QUEUE  on=%s  bought=%d", tostring(Cfg.UpgradeQueue), UQ.Bought))
	for i, q in ipairs(UQ.List) do
		local cur = AR.FindByHash(q.Hash)
		table.insert(out, string.format("  %d. %s #%s  %s -> %s  (%s)", i, q.Name, tostring(q.Hash), cur and tostring(cur.Level) or "?", UQ.Text(q.Target), tostring(q.Why)))
	end
	table.insert(out, "")
	table.insert(out, string.format("PICTURES  on=%s  can=%s  downloaded=%d  failed=%d", tostring(Cfg.TowerPics), tostring(App.ImgCan()), App.Img.Got, App.Img.Failed))
	table.insert(out, string.format("MACRO  recording=%s  saved=%d  as-guides=%d  place-call=%s  sell-call=%s", tostring(SR.Recording), #SR.Saved, App.MacroGuides(),
		AR.Tpl and "learned" or (AR.DefaultTpl() and "default" or "none"), AR.SellTpl and "learned" or (AR.SellCall() and "default" or "none")))
	if SR.Rec then table.insert(out, string.format("  recording %s: %d steps, %d waiting to match", tostring(SR.Rec.Map), #SR.Rec.Steps, #SR.Pending)) end
	do
		GD.Load()
		local R = GD.Run
		table.insert(out, string.format("GUIDES  saved=%d  following=%s  buys-upgrades=%s  bought=%d%s", #GD.List, R and (R.G.Name .. " step " .. R.I .. " of " .. #R.G.Steps) or "-",
			tostring(Cfg.GuideUpgrade), GD.Auto.Bought, GD.Auto.Why and ("  (" .. GD.Auto.Why .. ")") or ""))
		local o, side = OV.Data()
		local moved = {}
		for id, r in pairs(side) do if type(r) == "table" then table.insert(moved, id .. (r.H and " (hidden)" or "")) end end
		table.insert(out, string.format("WINDOW  open=%s  page=%s  size=%s  zoomed=%s  background=%s  calm=%s  tags=%s%s  outline=%s%s", tostring(App.Open), tostring(Cfg.Page), tostring(Cfg.UIScale), tostring(Cfg.Zoomed),
			tostring(Cfg.Scene), tostring(Cfg.Calm), tostring(Cfg.Tags), Cfg.TagsAlways and " (always)" or "", tostring(Cfg.Glow), Cfg.GlowAlways and " (always)" or ""))
		table.insert(out, string.format("OVERLAY  layout=%s  size=%s  button=%s  changed=%s", tostring(o.Preset), OV.SizeName(), tostring(Cfg.Launcher), #moved > 0 and table.concat(moved, ", ") or "nothing"))
		table.insert(out, "ICONS  " .. (App.IconSheet and ("loaded " .. tostring(App.IconSheet)) or (App.IconLoading and "loading") or ("drawn instead: " .. tostring(App.IconWhy or "unknown"))))
	end
	if not Live.Lobby then
		local okM, lines = pcall(SR.MapReport)
		if okM then for _, l in ipairs(lines) do table.insert(out, l) end else table.insert(out, "MAP  error: " .. tostring(lines)) end
	end
	local _, vsFrom = VS.Call()
	do
		local ens = AA.Enemies()
		local paths, pts = AA.Paths(), 0
		for _, l in ipairs(paths) do pts += #l.P end
		local dirs = {}
		for _, d in ipairs(AA.EnemyDirs()) do table.insert(dirs, d:GetFullName()) end
		table.insert(out, string.format("AIMED  enemies=%d  from=%s%s  paths=%d (%d points)%s", #ens, AA.EnemySrc and AA.EnemySrc.Name or "-",
			#dirs > 0 and ("  folders=" .. table.concat(dirs, ",")) or "", #paths, pts, paths[1] and ("  first=" .. paths[1].Name) or ""))
		if type(Cfg.AimCalls) == "table" then
			for k, tpl in pairs(Cfg.AimCalls) do
				if type(tpl) == "table" then
					table.insert(out, string.format("  %s  %s  %s  aim=%s%s", k, tostring(tpl.Kind), tpl.Click and "clicks" or tostring(tpl.Remote),
						AA.ModeOf(k, tpl.Kind) or "-", AA.Broken[k] and ("  stopped: " .. AA.Broken[k]) or ""))
				end
			end
		end
		if AA.LastErr or AA.LastReply then
			table.insert(out, "  last: " .. tostring(AA.LastErr or "ok") .. "  game replied: " .. tostring(AA.LastReply or "-"))
		end
	end
	table.insert(out, string.format("AUTO SKIP  on=%s  mode=%s  waves=%s  votes=%d  vote=%s  (%s)", tostring(Cfg.AutoSkip), tostring(Cfg.SkipMode), Cfg.SkipWaves ~= "" and Cfg.SkipWaves or "-", VS.Votes, vsFrom, tostring(VS.Why)))
	table.insert(out, "")
	table.insert(out, "WAVE SOURCES" .. (Cfg.WaveSource and ("  (pinned: " .. Cfg.WaveSource .. ")") or ""))
	for _, c in ipairs(Tele.WaveCands) do
		local ok, v = pcall(c.Get)
		table.insert(out, string.format("  %s  %-6s %s%s", tostring(ok and v or "?"), c.Kind, c.Label,
			(c.Kind == "screen" and not Tele.Visible(c.Inst)) and "  (hidden)" or ""))
	end
	table.insert(out, "")
	table.insert(out, "BASE HEALTH SOURCES" .. (Cfg.BaseSource and ("  (pinned: " .. Cfg.BaseSource .. ")") or "") .. (Tele.HpUsed and ("  (using: " .. Tele.HpUsed.Label .. ")") or ""))
	for i, c in ipairs(Tele.HpCands) do
		if i > 20 then break end
		local ok, hp, max = pcall(c.Get)
		table.insert(out, string.format("  %s  %-6s %s%s", ok and App.HpText(hp, max) or "?", c.Kind, c.Label, (c.Kind == "screen" and not Tele.Visible(c.Inst)) and "  (hidden)" or ""))
	end
	if #Tele.HpCands == 0 then table.insert(out, "  none found") end
	table.insert(out, "")
	table.insert(out, "ACTIVITY")
	for i = #Con.Activity, 1, -1 do local a = Con.Activity[i] table.insert(out, "  " .. a.Clock .. " " .. a.Kind .. " " .. a.Text) end
	table.insert(out, "")
	table.insert(out, "CONSOLE")
	for _, l in ipairs(Con.Lines) do table.insert(out, "  " .. l[3] .. " " .. l[1] .. " " .. l[2]) end
	local s = table.concat(out, "\n")
	print(s)
	U.Copy(s)
	return s
end

--// ==========================================================
--// SHOW AND HIDE THE WINDOW
--// ==========================================================
do
	local group, popTw, slideTw, turn = nil, nil, nil, 0
	-- to fade the whole window at once, it sits inside a CanvasGroup for that moment
	local function ungroup()
		if not group then return end
		Surface.Parent, Surface.Size = Pane, UDim2.fromScale(1, 1)
		group:Destroy()
		group = nil
	end
	local function fade(from, to, how)
		ungroup()
		group = New("CanvasGroup", { Parent = Pane, Name = "Fade", AnchorPoint = HALF, Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.new(1, 4, 1, 4), BackgroundTransparency = 1, BorderSizePixel = 0, GroupTransparency = from })
		Surface.Size = UDim2.new(1, -4, 1, -4)
		Surface.Parent = group
		Tween(group, how, { GroupTransparency = to })
	end
	-- the sidebar slides in one page after the other
	local function cascade()
		for _, e in ipairs(App.Slides) do
			e[1].Position = e[2] - UDim2.fromOffset(14, 0)
			Tween(e[1], M.Drift, { Position = e[2] })
		end
		for i, item in ipairs(App.NavList) do
			item.Inner.Position, item.Label.TextTransparency = UDim2.fromOffset(-14, 0), 1
			task.delay((i - 1) * 0.05, function()
				if not Live.Alive then return end
				Tween(item.Inner, M.Drift, { Position = UDim2.new() })
				Tween(item.Label, M.Drift, { TextTransparency = 0 })
			end)
		end
	end
	function App.SetOpen(v)
		v = v and true or false
		if App.Open == v or (v and App.Booting) then return end
		App.Open = v
		turn += 1
		local mine = turn
		if popTw then popTw:Cancel() popTw = nil end
		if slideTw then slideTw:Cancel() slideTw = nil end
		PaneScale.Scale, Pane.Position = 1, UDim2.fromScale(0.5, 0.5)
		App.HideTip()
		if v then App.Fit() else App.Hover = nil App.ClearSearch() end
		if Cfg.Calm then
			ungroup()
			Win.Visible = v
		elseif v then
			Win.Visible = true
			Pane.Position = UDim2.new(0.5, 0, 0.5, 10)
			slideTw = Tween(Pane, M.Open, { Position = UDim2.fromScale(0.5, 0.5) })
			fade(1, 0, M.Open)
			cascade()
			task.delay(M.Open.Time + 0.05, function() if mine == turn and Live.Alive then ungroup() end end)
		else
			fade(0, 1, M.Exit)
			popTw = Tween(PaneScale, M.Exit, { Scale = 0.96 })
			task.delay(M.Exit.Time, function()
				if mine ~= turn or not Live.Alive then return end
				Win.Visible = false
				ungroup()
				PaneScale.Scale = 1
			end)
		end
		App.WorldRefresh()   -- the tags and outlines follow the window
		App.Refresh()
	end
end
function App.ToggleWindow()
	if App.Booting then return end
	if OV.Editing then OV.Edit(false) return end
	App.SetOpen(not App.Open)
end

--// ==========================================================
--// LOADING SCREEN
--// The mark rises, the greeting types itself, then each step spins, gets its tick and the time it really took.
--// steps: { name, shortest time it shows, what it does }. done() runs when it has faded out.
--// ==========================================================
function App.Intro(steps, run, done)
	App.Booting = true
	local W, H, parts, hurry = 270, 282 + #steps * 22, {}, false
	local blur = New("BlurEffect", { Parent = S.Lighting, Name = "ElevenBlur", Size = 0 })
	local box = Frame({ Parent = Top, Name = "Boot", Size = UDim2.fromScale(1, 1), ZIndex = 60 })
	local dim = Frame({ Parent = box, BackgroundColor3 = rgb(5, 5, 8), BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1) })
	local root = Frame({ Parent = box, AnchorPoint = HALF, Position = UDim2.fromScale(0.5, 0.47), Size = UDim2.fromOffset(W, H) })
	local vp = OV.ViewSize()
	New("UIScale", { Parent = root, Scale = math.clamp(math.min((vp.X - 24) / W, (vp.Y - 24) / H), 0.5, 1) })
	-- a piece of the screen that can rise and fade in by itself
	local function part(y, h)
		local g = New("CanvasGroup", { Parent = root, BackgroundTransparency = 1, BorderSizePixel = 0, GroupTransparency = 1, Position = UDim2.fromOffset(0, y + 14), Size = UDim2.fromOffset(W, h) })
		table.insert(parts, { g, y })
		return g, function(how) Tween(g, how, { GroupTransparency = 0, Position = UDim2.fromOffset(0, y) }) end
	end

	local mark, showMark = part(0, 140)
	local glow = Frame({ Parent = mark, AnchorPoint = HALF, Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(136, 136) })
	local glowScale = New("UIScale", { Parent = glow })
	for i = 1, 6 do
		local ball = Round(Frame({ Parent = glow, AnchorPoint = HALF, Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromScale(0.4 + i * 0.1, 0.4 + i * 0.1), BackgroundColor3 = T.Accent, BackgroundTransparency = 0.94 }), "full")
		Paint(ball, function() ball.BackgroundColor3 = T.Accent end)
	end
	local gem = Logo(mark, 64, UDim2.new(0.5, -32, 0.5, -32))
	gem.ZIndex = 2
	local key = NumberSequenceKeypoint.new
	local gleam = Round(Frame({ Parent = gem, BackgroundColor3 = T.White, Size = UDim2.fromScale(1, 1), ZIndex = 3 }), 19)
	local gleamG = New("UIGradient", { Parent = gleam, Rotation = 35, Offset = Vector2.new(-1, 0), Transparency = NumberSequence.new({ key(0, 1), key(0.43, 1), key(0.5, 0.35), key(0.57, 1), key(1, 1) }) })

	local name, showName = part(146, 30)
	Wordmark(name, 22, { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.fromScale(0.5, 0), Size = UDim2.new(0, 0, 1, 0) })
	local sub, showSub = part(178, 20)
	local hour = tonumber(os.date("%H")) or 12
	local hello = (hour >= 5 and hour < 12 and "Good morning, " or (hour >= 12 and hour < 18 and "Good afternoon, " or "Good evening, ")) .. LP.DisplayName
	local typed = Frame({ Parent = sub, Size = UDim2.fromScale(1, 1) })
	Line(typed, 2).HorizontalAlignment = Enum.HorizontalAlignment.Center
	local words = Label({ Parent = typed, Text = "", TextSize = 13, TextColor3 = T.Sub, Size = UDim2.new(0, 0, 1, 0), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = 1 })
	local caret = Frame({ Parent = typed, BackgroundColor3 = T.Accent, Size = UDim2.fromOffset(2, 13), LayoutOrder = 2 })

	local bar, showBar = part(214, 16)
	local track = Round(Frame({ Parent = bar, BackgroundColor3 = T.Track, AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.fromScale(0, 0.5), Size = UDim2.new(1, -48, 0, 2) }), "full")
	local fill = Round(Frame({ Parent = track, BackgroundColor3 = T.White, Size = UDim2.fromScale(0, 1) }), "full")
	Shade(fill, "Flow")
	local pct = Label({ Parent = bar, Text = "0%", Font = T.Mono, TextSize = 11, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Right, Position = UDim2.new(1, -42, 0, 0), Size = UDim2.new(0, 42, 1, 0) })

	local rows = {}
	for i, step in ipairs(steps) do
		local f, show = part(240 + (i - 1) * 22, 22)
		local r = { Show = show }
		local spin = Round(Frame({ Parent = f, Position = UDim2.new(0, 2, 0.5, -6), Size = UDim2.fromOffset(12, 12) }), "full")
		local st = Stroke(spin, 0, T.Faint)
		st.Thickness = 1.5
		local arc = New("UIGradient", { Parent = st, Rotation = i * 47, Transparency = NumberSequence.new({ key(0, 1), key(0.45, 1), key(1, 0) }) })
		local text = Label({ Parent = f, Text = step[1], TextSize = 12, TextColor3 = T.Faint, Position = UDim2.fromOffset(24, 0), Size = UDim2.new(1, -90, 1, 0) })
		local time = Label({ Parent = f, Text = "", Font = T.Mono, TextSize = 11, TextColor3 = T.Muted, TextTransparency = 1, TextXAlignment = Enum.TextXAlignment.Right, Position = UDim2.new(1, -62, 0, 0), Size = UDim2.new(0, 60, 1, 0) })
		function r.Start()
			st.Color, text.TextColor3 = T.Accent, T.Text
			table.insert(FX.Spin, { arc, 420 })
		end
		function r.Done(secs)
			spin:Destroy()
			local tick = Frame({ Parent = f, AnchorPoint = HALF, Position = UDim2.new(0, 8, 0.5, 0), Size = UDim2.fromOffset(16, 16) })
			local sc = New("UIScale", { Parent = tick, Scale = 0.4 })
			Icon("check", tick)(T.Good)
			Tween(sc, M.Pop, { Scale = 0.85 })
			text.TextColor3, time.Text = T.Sub, math.floor(secs * 1000 + 0.5) .. " ms"
			Tween(time, M.Base, { TextTransparency = 0 })
		end
		rows[i] = r
	end

	-- Skip: the steps still run, just without the pauses in between
	local foot, showFoot = part(250 + #steps * 22, 30)
	local skip = Button(foot, "Skip", "ghost", 1, function(b) hurry, b.Visible = true, false end)
	skip.AnchorPoint, skip.Position = Vector2.new(0.5, 0), UDim2.fromScale(0.5, 0)

	-- the glow breathes, the caret blinks, the number counts up and a gleam crosses the mark
	local from, goal, shown, over = os.clock(), 0, 0, false
	local function live(_, dt)
		local s = os.clock() - from
		glowScale.Scale = 0.96 + 0.06 * math.sin(s * 1.96)
		caret.BackgroundTransparency = s * 2 % 2 < 1 and 0 or 1
		shown += (goal - shown) * math.min(1, dt * 10)
		pct.Text = math.floor(shown + 0.5) .. "%"
		gleamG.Offset = Vector2.new(math.clamp((s - 0.75) / 0.65, 0, 1) * 2 - 1, 0)
	end
	FX.Steps[live] = true
	-- takes everything down again, whatever state it's in
	function App.StopIntro()
		if over then return end
		over = true
		FX.Steps[live] = nil
		box:Destroy()
		blur:Destroy()
		App.Booting = false
	end
	local function finish()
		if over then return end
		App.StopIntro()
		if Live.Alive then done() end
	end
	App.Refresh()   -- the overlay makes room
	task.spawn(function()
		-- waits, and says whether to go on afterwards
		local function pause(t)
			local t0 = os.clock()
			repeat task.wait() until hurry or over or not Live.Alive or os.clock() - t0 >= t
			return Live.Alive and not over
		end
		local ok, err = pcall(function()
			Tween(blur, M.Drift, { Size = 20 })
			Tween(dim, M.Enter, { BackgroundTransparency = 0.3 })
			showMark(M.Rise)
			if not pause(0.35) then return end
			showName(M.Rise)
			if not pause(0.12) then return end
			showSub(M.Enter)
			task.spawn(function()
				for i = 1, utf8.len(hello) or 0 do
					words.Text = string.sub(hello, 1, utf8.offset(hello, i + 1) - 1)
					if not pause(0.035) then return end
				end
			end)
			showBar(M.Enter)
			for _, r in ipairs(rows) do
				r.Show(M.Enter)
				if not pause(0.05) then return end
			end
			showFoot(M.Enter)
			for i, r in ipairs(rows) do
				r.Start()
				local at = os.clock()
				run(i)
				local took = os.clock() - at
				if not pause(math.max(0.05, steps[i][2] - took)) then return end
				r.Done(took)
				goal = i / #rows * 100
				Tween(fill, M.Leave, { Size = UDim2.fromScale(i / #rows, 1) })
			end
			if not pause(0.45) then return end
			for _, e in ipairs(parts) do Tween(e[1], M.Leave, { GroupTransparency = 1, Position = UDim2.fromOffset(0, e[2] - 8) }) end
			Tween(dim, M.Leave, { BackgroundTransparency = 1 })
			Tween(blur, M.Leave, { Size = 0 })
			task.wait(M.Leave.Time)
		end)
		if not ok then Con.Log("WARN", "loading screen: " .. tostring(err)) end
		finish()
	end)
	task.delay(20, finish)   -- whatever happens, it never stays up
end
-- "Play it again" on the Settings page: only the show, nothing is loaded again
function App.PlayIntro()
	if App.Booting then return end
	if Cfg.Calm then App.Flash("Reduce motion is on, so there's no loading screen", T.Sub) return end
	App.SetOpen(false)
	App.Intro(App.STEPS, function() end, function() App.SetOpen(true) end)
end

--// ==========================================================
--// INPUT
--// ==========================================================
On(S.UserInputService.InputBegan, function(input, gp)
	local bind = App.Binding
	if bind and input.UserInputType == Enum.UserInputType.Keyboard then
		App.Binding = nil
		local name, taken = input.KeyCode.Name, nil
		for _, k in ipairs(App.KEYS) do if k[1] ~= bind.Key and Cfg[k[1]] == name then taken = k[2] end end
		if name == "Escape" or name == "Unknown" then
			App.Flash("Key unchanged", T.Sub)
		elseif name == "Backspace" and bind.Free then
			Cfg[bind.Key] = "None"
			Store.Save()
			if bind.Key == "HudKey" and App.HudOff then App.ToggleHud(true) end   -- never hidden without a way back
			App.Flash(bind.Title .. ": no key", T.Sub)
		elseif taken then
			App.Flash(name .. " is already the key for: " .. taken, T.Warn)
		else
			Cfg[bind.Key] = name
			Store.Save()
			App.Flash(bind.Title .. ": " .. name, T.Good)
		end
		pcall(function() bind.Btn.Text = App.KeyName(bind.Key) end)
		return
	end
	-- clicking anywhere else while a key is being picked cancels it
	if bind and (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) and os.clock() - bind.At > 0.2 then
		task.defer(function()
			if App.Binding == bind then
				App.Binding = nil
				pcall(function() bind.Btn.Text = App.KeyName(bind.Key) end)
			end
		end)
	end
	if input.KeyCode.Name == Cfg.UnloadKey and not gp then
		G.Eleven.Unload()
		return
	end
	if input.KeyCode.Name == Cfg.ToggleKey and not gp then
		App.ToggleWindow()
		return
	end
	if input.UserInputType == Enum.UserInputType.Keyboard and not App.Booting then
		local uis = S.UserInputService
		if (input.KeyCode == Enum.KeyCode.F or input.KeyCode == Enum.KeyCode.Z) and (uis:IsKeyDown(Enum.KeyCode.LeftControl) or uis:IsKeyDown(Enum.KeyCode.RightControl)) then
			if input.KeyCode == Enum.KeyCode.Z and OV.Editing then
				OV.Undo()
				return
			elseif input.KeyCode == Enum.KeyCode.F and App.Open and not uis:GetFocusedTextBox() then
				task.defer(App.FocusSearch)
				return
			end
		end
		if not gp and not Live.Lobby and App.Ready then
			for i = 3, #App.KEYS do
				local k = App.KEYS[i]
				if Cfg[k[1]] ~= "None" and input.KeyCode.Name == Cfg[k[1]] then
					if k[3] then App.SetOption(k[3], not Cfg[k[3]]) else App.ToggleHud() end
					return
				end
			end
		end
	end
	if input.KeyCode == Enum.KeyCode.Escape then
		-- Esc while you type only leaves the text box
		local typing = S.UserInputService:GetFocusedTextBox()
		if typing or os.clock() - (App.TypedAt or -10) < 0.15 then
			if (typing or App.TypedIn) == App.SearchBox then App.ClearSearch() end
			return
		end
		if OV.Editing then
			OV.Edit(false)
		elseif App.Mode then
			App.EndPick()
			App.Flash("Pick cancelled", T.Sub)
		elseif App.Focused then
			App.Unfocus()
			App.Refresh()
		elseif App.Open and App.Sel and App.Page == "Towers" then
			App.CloseInspector()
		elseif App.Open then
			if not gp then App.SetOpen(false) end
		elseif App.RailSel ~= nil then
			App.RailSel = nil
			App.Refresh()
		end
		return
	end
	if App.Mode == "pick" and (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) then
		if App.OverEleven(Vector2.new(input.Position.X, input.Position.Y)) then return end
		local m = App.RayHit()
		App.EndPick()
		if m then
			App.Inspect(m)
			App.SetOpen(true)
			local h = Hash.Get(m)
			App.Flash(h ~= nil and ("Picked #" .. tostring(h)) or "Picked. This tower has no hash in the game's data.", h ~= nil and T.Good or T.Warn)
		else
			App.Flash("Nothing pickable there", T.Bad)
		end
	end
end)
On(S.UserInputService.TextBoxFocusReleased, function(b) App.TypedAt, App.TypedIn = os.clock(), b end)
-- the game's window changed size
if workspace.CurrentCamera then
	On(workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"), function()
		App.Fit()
		App.PlaceLauncher()
		App.Refresh()
	end)
end

--// ==========================================================
--// LOOP
--// ==========================================================
-- (no workspace-wide DescendantAdded here: a match adds ~170 parts a second - enemies, shots, effects - and each
-- one used to force a full rebuild. The list refreshes twice a second instead, sooner when Eleven changes something)
App.T = { Stats = 0, Scan = 0, Sweep = 0, AR = 0, Prune = os.clock() }
function App.Prune()
	local now = os.clock()
	if now - App.T.Prune <= 30 then return end
	App.T.Prune = now
	Theme.Prune()
	for o in pairs(App.Sigs) do if not o.Parent then App.Sigs[o] = nil end end
end
function App.Tick()
	local now = os.clock()
	local okT, wave, cash, hp, max = pcall(Tele.Read)
	local exact = AR.GameCash()
	if exact then cash = exact end
	App.Data = { Wave = okT and wave or nil, Cash = (okT or exact) and cash or nil, Hp = okT and hp or nil, Max = okT and max or nil }
	if #App.Goals > 0 then U.Safe("cash goals", App.CheckGoals, exact or App.Data.Cash) end
	local okAB, errAB = pcall(AB.Step)
	if not okAB then Con.Log("WARN", "auto-ability: " .. tostring(errAB)) end
	pcall(SR.MapStep)
	pcall(GD.Step)
	pcall(SR.Autosave)
	local okR, started, have = pcall(SR.AutoStep)
	if okR and started then
		App.Flash("Recording this match" .. ((have or 0) > 0 and (" (your " .. U.Plural(have, "tower") .. " already placed are the first steps)") or "") .. ". It's saved when you leave.", T.Sub)
	elseif not okR then
		Con.Log("WARN", "record every match: " .. tostring(started))
	end
	local okVS, errVS = pcall(VS.Step)
	if not okVS then Con.Log("WARN", "auto skip: " .. tostring(errVS)) end
	-- loadout: rescan now and then (sooner while it hasn't been found)
	if now - AR.LoadoutScanAt > (AR.LoadoutFrom == "not found yet" and 30 or 120) then task.spawn(AR.ScanLoadout) end
	App.Refresh()   -- the overlay, and the page that's open
	App.Prune()
end
function App.Beat()
	if not App.Ready then return end
	local now = os.clock()
	if Live.Lobby then
		if now - App.T.Stats > 0.5 then
			App.T.Stats = now
			App.Refresh()
			App.Prune()
		end
		return
	end
	if now - App.T.Sweep > 3 then
		App.T.Sweep = now
		task.spawn(function() pcall(Hash.Sweep) end)
	end
	pcall(App.ScaleTags)
	if now - App.T.Stats > 0.5 then
		App.T.Stats = now
		local ok, err = pcall(App.Tick)
		if not ok then Con.Log("WARN", "tick: " .. tostring(err)) end
	end
	if now - App.T.AR > 1 then
		App.T.AR = now
		local ok, err = pcall(AR.Step)
		if not ok then Con.Log("WARN", "auto-replace step: " .. tostring(err)) end
	end
	if now - App.T.Scan > 5 then
		App.T.Scan = now
		pcall(D.Scan)
	end
	if (Reg.Dirty and now - Reg.Last > 0.25) or now - Reg.Last > 0.5 then
		local ok, err = pcall(Reg.Rebuild)
		if not ok then Con.Log("WARN", "rebuild: " .. tostring(err)) end
		ok, err = pcall(App.Sync)
		if not ok then Con.Log("WARN", "sync: " .. tostring(err)) end
		ok, err = pcall(AR.Track)
		if not ok then Con.Log("WARN", "auto-replace: " .. tostring(err)) end
		if SR.Recording then pcall(SR.Track) end
	end
end
On(S.RunService.Heartbeat, function()
	if not Live.Alive then return end
	local t0 = os.clock()
	local ok, err = pcall(App.Beat)
	if not ok then Con.Log("WARN", "frame: " .. tostring(err)) end
	Perf.Add((os.clock() - t0) * 1000, true)
end)

--// ==========================================================
--// UNLOAD + BOOT
--// ==========================================================
G.Eleven = {
	Unload = function()
		if not Live.Alive then return end
		Live.Alive = false
		for _, c in ipairs(Live.Conns) do pcall(function() c:Disconnect() end) end
		G.ElevenSpy = nil
		G.ElevenCapture = nil
		G.ElevenWatch = nil
		for _, q in ipairs(AR.Queue) do q.Cancelled = true end
		if SR.Recording then pcall(SR.Stop) end
		pcall(AA.StopTeach)
		pcall(App.Unfocus)
		pcall(Store.Flush)
		if App.StopIntro then pcall(App.StopIntro) end
		for _, t in pairs(App.Tags) do pcall(function() t.Gui:Destroy() end) end
		for _, g in ipairs({ App.Hud, App.Root, App.Top, App.World }) do pcall(function() g:Destroy() end) end
		print("[Eleven] unloaded")
	end,
	Hash = Hash, Registry = Reg, Containers = D.Containers, Version = VERSION, AR = AR, AB = AB, AA = AA, App = App, Con = Con, Cfg = Cfg, Tele = Tele, D = D, UQ = UQ, SR = SR, VS = VS, RC = RC, GD = GD,
}

for _, g in ipairs({ App.Hud, App.Root, App.Top, App.World }) do g.Parent = App.Host end

-- what starting up does, in order. The loading screen shows each one while it really runs
App.STEPS = {
	{ "Load settings", 0.2, function()
		Con.Log("INFO", "Eleven " .. VERSION .. " loaded  ·  " .. Cfg.ToggleKey .. " hides the window  ·  " .. Cfg.UnloadKey .. " quits")
		Con.Log("INFO", string.format("executor: hook %s  ·  gc %s  ·  clipboard %s",
			typeof(hookmetamethod) == "function" and "yes" or "no", typeof(getgc) == "function" and "yes" or "no",
			(typeof(setclipboard) == "function" or typeof(toclipboard) == "function") and "yes" or "no"))
		if Store.Renamed then Con.Log("INFO", "renamed your old settings file " .. Store.OldFile .. " to " .. Store.File) end
		if Store.LoadError then Con.Log("WARN", "couldn't read " .. Store.File .. " (" .. Store.LoadError .. ") - using the defaults") end
		if Store.Skipped then Con.Log("INFO", "ignored " .. Store.Skipped .. " setting(s) in " .. Store.File .. " that weren't valid") end
	end },
	-- always watch the tower remotes (cheap: only place / upgrade / sell calls are looked at), so the placement format,
	-- sells and upgrade paths are learned before auto-replace is ever switched on
	{ "Connect to the game", 0.3, function()
		if Cfg.PlaceFormat and not Live.Lobby then
			local okT, loaded = pcall(AR.LoadTpl)
			Con.Log("INFO", (okT and loaded) and "auto-replace remembered the placement format from last time" or "the saved placement format no longer fits - place one tower by hand")
		end
		if not Hash.InstallSpy() then Con.Log("INFO", "no remote hook on this executor (" .. Hash.Stats.Spy .. ") - auto-replace can only replace towers seen at low health") end
		local rem = S.ReplicatedStorage:FindFirstChild("Remotes")
		if rem then
			local names = {}
			for _, r in ipairs(rem:GetChildren()) do if Hash.Watched(r) then table.insert(names, r.Name) end end
			if #names > 0 then Con.Log("INFO", "tower remotes: " .. table.concat(names, ", ")) end
		end
	end },
	{ Live.Lobby and "Load your guides" or "Find your towers", 0.3, function()
		if Live.Lobby then GD.Load() SR.Load() return end
		pcall(D.Scan)
		pcall(Reg.Rebuild)
		pcall(App.Sync)
	end },
	{ "Read game data", 0.25, function()
		if Live.Lobby then return end
		task.spawn(AR.ScanLoadout)
		pcall(Tele.Read)
	end },
	{ "Build the window", 0.2, function()
		App.Fit()
		App.SetScene(Cfg.Scene)
		App.Go(Cfg.Page)
	end },
}
do
	local ran, started, shown = {}, false, false
	-- each step runs once, and a slow one is never waited for longer than 4 seconds
	local function run(i)
		if ran[i] then return end
		ran[i] = true
		local finished = false
		task.spawn(function()
			local ok, err = pcall(App.STEPS[i][3])
			if not ok then Con.Log("WARN", "starting up, " .. App.STEPS[i][1] .. ": " .. tostring(err)) end
			finished = true
		end)
		local t0 = os.clock()
		while not finished and Live.Alive and os.clock() - t0 < 4 do task.wait() end
		if i == #App.STEPS and not started and Live.Alive then   -- everything is there: the loops take over
			started = true
			App.Ready = true
			if not Live.Lobby then task.spawn(UQ.Loop) end
		end
	end
	local function show()
		if shown or not Live.Alive then return end
		shown = true
		for i in ipairs(App.STEPS) do run(i) end   -- if the loading screen was cut short
		App.Booting = false
		if Live.Restarted then
			local e = Prof.Get()
			App.SetOpen(true)
			App.Flash("Now using the profile " .. (e and e.Name or "Main") .. ".", T.Good)
		else
			if Cfg.AutoOpen then App.SetOpen(true) end
			App.Flash("Eleven " .. VERSION .. " is ready. " .. Cfg.ToggleKey .. (Cfg.AutoOpen and " hides the window." or " opens the window."), T.Good)
		end
		for _, f in ipairs(App.FlashLater or {}) do App.Flash(f[1], f[2], f[3]) end
		App.FlashLater = nil
		App.Refresh()
		-- carry on with the guide you began in the lobby
		task.delay(0.6, function()
			if not Live.Alive then return end
			local okR, resumed = pcall(GD.Resume)
			if okR and resumed and GD.Run then
				App.Refresh()
				if not Live.Lobby and GD.Run.I == 1 then App.Flash("Following " .. GD.Run.G.Name .. ". The guide card shows the first step.", T.Good) end
			end
		end)
	end
	if Cfg.Calm or Live.Restarted then task.spawn(show) else App.Intro(App.STEPS, run, show) end
end
if not Live.Lobby then
	-- the match ending sends you back to the lobby: save the recording on the way out
	pcall(function()
		On(LP.OnTeleport, function(state)
			if state == Enum.TeleportState.Started and SR.Recording then
				local okS, rec = pcall(SR.Stop)
				if okS and rec then Con.Log("INFO", "macro recorder: saved " .. rec.Name .. " on the way out") end
			end
		end)
	end)
	-- teaching an aimed ability: where on the map you click
	On(S.UserInputService.InputBegan, function(input)
		if not AA.Teaching then return end
		local ty = input.UserInputType
		if ty == Enum.UserInputType.MouseButton1 or ty == Enum.UserInputType.Touch then
			local pos = Vector2.new(input.Position.X, input.Position.Y)
			if App.OverEleven(pos) then return end
			local ok, err = pcall(AA.OnClick, pos)
			if not ok then Con.Log("WARN", "aimed ability: " .. tostring(err)) end
		end
	end)
	task.delay(1.5, function() if Live.Alive then Hash.DeepScan(true) end end)
end
Live.Booted = true
G.ElevenBooting = nil
-- the game fills in / changes the loadout slots on you: pick that up straight away
On(LP.AttributeChanged, function(attr)
	if not Live.Lobby and string.match(attr, "^Loadout") then
		AR.LoadoutScanAt = -math.huge
		task.defer(AR.ScanLoadout)
	end
end)
