--[[
	Eleven  ·  tower HUD and automation for Tower Defense X

	What it does
	  · Lists your towers live (hash, level, health, damage / cash / healing) and lets you inspect any of them.
	  · Auto-replace: a tower of yours that DIES is placed again on the same spot and upgraded back to its old
	    level along the same paths you used. A tower you SELL is left alone unless you ask for it.
	  · Auto-ability: fires every ability that needs no aiming the moment it's ready and affordable.
	  · An overlay on the game screen (top bar, notifications, guide) you can move and resize, floating tags and glow on your towers.

	How the tower list works (stateless - nothing is "bound" to a model, so nothing can be lost)
	  1. Once, Eleven finds the GAME'S OWN tower list: a GetTowers()-style module function,
	     or (via getgc) the table the client keeps its tower objects in.
	  2. Every refresh it reads that list again from scratch: each tower object gives its hash, its current
	     model, its level and whether it's yours. Tower folders are read the same way as a fallback.
	  An upgrade that swaps a model simply appears as the new model on the next refresh.

	Controls:  RightShift = hide / show    End = unload    red light (click twice) = unload
	           yellow = minimise    green = zoom    drag the title area to move    Esc = cancel / unfocus
]]

local VERSION = "1.14.1"   -- bump on every release (major.minor.patch[-alpha|-beta]) and note it in the README changelog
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
local Con, Hash, D, Reg, Tele, App, AR, AB, UQ, SR, VS, AJ, AA, GD = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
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
	WaveSource = false, BaseSource = false, PlaceFormat = false, SellFormat = false, AutoAbility = false, AbilityOff = {}, StatusHud = true, HudPos = false,
	ARSkip = {}, LoadoutExtra = {}, Pinned = false, WinPos = false, Page = "Overview",
	Accent = "Iris", UIScale = 1, Toasts = true, Sort = "Hash", Zoomed = false, UpgradeQueue = true, ChainAbilities = true, ReplayWaves = true, LoadAfterTeleport = true,
	AutoSkip = false, SkipMode = "all", SkipWaves = "", SkipFormat = false,
	LobbyWindow = true, AutoJoin = false, JoinPick = "Matchmaking · Easy", JoinDelay = 10, JoinCalls = false, LobbyPage = "Auto join",
	AimCalls = false, AimMode = {}, RecordAll = false, RecordKeep = 25, MapPrints = {}, GuideRun = false, GuidePos = false,
	Overlay = false, OverlayScale = 0,
}
local DEFAULTS = {}
for k, v in pairs(Cfg) do DEFAULTS[k] = type(v) == "table" and table.clone(v) or v end
-- options whose "off" value is false but whose real value is a table or a string
local FLEX = { WaveSource = "string", BaseSource = "string", PlaceFormat = "table", SellFormat = "table", SkipFormat = "table", JoinCalls = "table", HudPos = "table", Pinned = "table", WinPos = "table", AimCalls = "table", GuideRun = "table", GuidePos = "table", Overlay = "table" }
local LISTS = { AbilityOff = true, ARSkip = true, LoadoutExtra = true }
local MAPS = { AimMode = true, MapPrints = true }   -- text -> text
local Store = { File = "Eleven.json", OldFile = "PrismHolo.json" }
-- profiles: each keeps its own settings. Eleven.json is the "Main" profile's file and also keeps the shared settings
local Prof = {
	SHARED = {
		JoinCalls = true, PlaceFormat = true, SellFormat = true, SkipFormat = true, WaveSource = true, BaseSource = true, AimCalls = true, MapPrints = true,   -- what Eleven learned about the game
		HudPos = true, WinPos = true, GuidePos = true, Pinned = true, Page = true, LobbyPage = true, Zoomed = true,        -- where things are on screen
		ToggleKey = true, UnloadKey = true,                                                              -- the keys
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
			local data = S.HttpService:JSONDecode(readfile(file))
			if type(data) ~= "table" then error("not a settings table") end
			for k, v in pairs(data) do
				if Store.Accept(k, v) then Cfg[k] = v else Store.Skipped = (Store.Skipped or 0) + 1 end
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
	-- surfaces, darkest to lightest
	Bg = rgb(14, 15, 20), Side = rgb(18, 19, 25), Card = rgb(24, 25, 33), Raised = rgb(33, 35, 45), Hover = rgb(41, 43, 55),
	Ink = rgb(8, 9, 13), White = Color3.new(1, 1, 1),
	-- text
	Text = rgb(242, 243, 248), Sub = rgb(160, 164, 182), Muted = rgb(108, 112, 132),
	-- states
	Good = rgb(52, 211, 153), Warn = rgb(251, 191, 36), Bad = rgb(248, 113, 113), Info = rgb(56, 189, 248),
	ACCENTS = {
		{ "Iris", rgb(124, 108, 255) }, { "Ocean", rgb(59, 130, 246) }, { "Mint", rgb(45, 212, 167) },
		{ "Sunset", rgb(255, 138, 76) }, { "Rose", rgb(255, 92, 138) },
	},
	Font = Enum.Font.GothamMedium, Regular = Enum.Font.Gotham, Bold = Enum.Font.GothamBold, Black = Enum.Font.GothamBlack, Mono = Enum.Font.Code,
}
function T.SetAccent(name)
	local pick = T.ACCENTS[1]
	for _, a in ipairs(T.ACCENTS) do if a[1] == name then pick = a end end
	T.AccentName, T.Accent = pick[1], pick[2]
	T.AccentHi = T.Accent:Lerp(T.White, 0.18)
	T.AccentLo = T.Accent:Lerp(T.Ink, 0.35)
end
T.SetAccent(Cfg.Accent)
-- older names the engine code uses
T.Label, T.Sec, T.Ter, T.Dim, T.Faint = T.Text, T.Sub, T.Muted, T.Sub, T.Muted
T.Green, T.Yellow, T.Red, T.Cyan, T.Violet = T.Good, T.Warn, T.Bad, T.Info, rgb(167, 139, 250)
do -- Roblox's Builder Sans; Gotham on older clients
	local function pick(name, fallback)
		local ok, f = pcall(function() return Enum.Font[name] end)
		return (ok and f) or fallback
	end
	T.Regular = pick("BuilderSans", T.Regular)
	T.Font = pick("BuilderSansMedium", T.Font)
	T.Bold = pick("BuilderSansBold", T.Bold)
	T.Black = pick("BuilderSansExtraBold", T.Black)
	T.Mono = pick("RobotoMono", T.Mono)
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
function T.NameColor(name)
	local n = 0
	local s = string.lower(tostring(name or ""))
	for i = 1, #s do n = (n * 31 + string.byte(s, i)) % 1000003 end
	return Color3.fromHSV((n * 0.61803398875) % 1, 0.5, 0.95)
end
function T.Hex(c) return string.format("#%02X%02X%02X", math.floor(c.R * 255 + 0.5), math.floor(c.G * 255 + 0.5), math.floor(c.B * 255 + 0.5)) end
function T.Logo() -- the brand gradient
	return ColorSequence.new({
		ColorSequenceKeypoint.new(0, T.Accent:Lerp(T.White, 0.1)),
		ColorSequenceKeypoint.new(1, Color3.fromHSV((select(1, T.Accent:ToHSV()) + 0.12) % 1, 0.65, 1)),
	})
end

-- theme bindings: properties that follow the accent colour, repainted when you pick another one
local Theme = { Binds = {}, Painters = {} }
function Theme.Bind(inst, prop, fn)
	local b = Theme.Binds[inst]
	if not b then b = {} Theme.Binds[inst] = b end
	b[prop] = fn
	inst[prop] = fn()
	return inst
end
function Theme.Paint(inst, fn) Theme.Painters[inst] = fn fn() return fn end
function Theme.Prune()
	for inst in pairs(Theme.Binds) do if not inst.Parent then Theme.Binds[inst] = nil end end
	for inst in pairs(Theme.Painters) do if not inst.Parent then Theme.Painters[inst] = nil end end
end
function Theme.Apply()
	Theme.Prune()
	for inst, b in pairs(Theme.Binds) do for prop, fn in pairs(b) do pcall(function() inst[prop] = fn() end) end end
	for _, fn in pairs(Theme.Painters) do pcall(fn) end
end

--// ==========================================================
--// UI KIT
--// ==========================================================
local U = {}
function U.New(class, props, kids)
	local o = Instance.new(class)
	local parent = props and props.Parent
	if props then for k, v in pairs(props) do if k ~= "Parent" then o[k] = v end end end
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
	props.BackgroundTransparency = props.BackgroundTransparency or 1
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
		local f = U.Frame({ Parent = gui, BackgroundColor3 = T.Card, BackgroundTransparency = 0.04, AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, 360, 0, 16), Size = UDim2.fromOffset(330, 62), ClipsDescendants = true })
		U.Corner(12).Parent = f
		U.Stroke(0.88).Parent = f
		local logo = U.Frame({ Parent = f, BackgroundColor3 = col, BackgroundTransparency = 0, Position = UDim2.new(0, 14, 0.5, -15), Size = UDim2.fromOffset(30, 30) })
		U.Corner(9).Parent = logo
		U.Text({ Parent = logo, Text = "11", Font = T.Black, TextSize = 14, TextColor3 = T.White, TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.fromScale(1, 1) })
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
-- in the lobby Eleven opens a smaller window (auto join, strategies, settings) and does no match work.
-- Settings -> Troubleshooting -> "Open in the lobby" off: only a notice, like before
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
		if G.ElevenTeach or G.ElevenJoinWatch or G.ElevenAimTeach then return true end   -- teaching / joining: every call counts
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
			if G.ElevenTeach then pcall(AJ.OnCall, remote, method, args, res) end
			if G.ElevenAimTeach then pcall(AA.OnCall, remote, method, args) end
			if G.ElevenJoinWatch and AJ.Seen then AJ.Seen[remote] = { T = os.clock(), Res = res } end
		end
		if Cfg.SpyLog then pcall(Hash.OnRemote, remote, method, args, res) end
	end
	G.ElevenCapture = function(remote)
		if G.ElevenTeach or G.ElevenJoinWatch then return true end   -- what the game hands back can matter (a group id)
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
function Tele.WaveFromText(o)
	local t = string.lower(o.ContentText ~= "" and o.ContentText or o.Text)
	local n = string.match(t, "wave%s*[:#]?%s*(%d+)") or string.match(t, "round%s*[:#]?%s*(%d+)")
	if n then return tonumber(n) end
	-- a bare number inside something named "wave" (e.g. Frame "Wave" > TextLabel "145" or "145/200")
	local named = string.find(string.lower(o.Name), "wave", 1, true) or (o.Parent and string.find(string.lower(o.Parent.Name), "wave", 1, true))
	if named then
		n = string.match(t, "^%s*(%d+)%s*$") or string.match(t, "^%s*(%d+)%s*/")
		if n then return tonumber(n) end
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
			local ok, v = pcall(c.Get)
			v = ok and tonumber(v) or nil
			if v then
				if Cfg.WaveSource and c.Label == Cfg.WaveSource then
					Tele.WaveUsed = c
					return v
				end
				-- visible text on your screen beats hidden text and loose values
				local score = c.Kind == "screen" and (Tele.Visible(c.Inst) and 3 or -1) or 1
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
AR.Targets = {}   -- [tostring(hash)] = { Target, THist } of replacements: an upgrade swaps the model, the hash stays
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
	if not b or #a ~= #b then return a end
	local out = {}
	for i = 1, #a do out[i] = math.max(a[i], b[i]) end
	return out
end
-- remember an upgrade Eleven bought, for re-upgrading the tower if it dies (the remote hook skips Eleven's own calls,
-- so this is the only place they're recorded)
function AR.NoteUpgrade(h, path)
	local key = tostring(h)
	AR.Hist[key] = AR.Hist[key] or {}
	table.insert(AR.Hist[key], path)
end
-- bring a freshly re-placed tower back to the old tower's level, following the old upgrade order
function AR.Reupgrade(q, e)
	if not (Cfg.ReUpgrade and e) then return end
	local target, hist = q.Levels, q.Hist
	if not target and (not hist or #hist == 0) then
		Con.Log("INFO", q.Name .. ": no upgrade info from the old tower - leaving it at its base level")
		return
	end
	local h = e.Hash
	if h == nil then
		Con.Log("WARN", q.Name .. ": the new tower has no hash - can't re-upgrade it")
		return
	end
	task.spawn(function()
		local idx, done, refused, misses = 1, 0, 0, 0
		local job = { Name = q.Name, Why = "upgrading", Since = os.clock() }
		AR.UpJobs[job] = true
		-- no time limit: keeps going (and waits for cash) as long as the tower is alive
		while Live.Alive and Cfg.AutoReplace and Cfg.ReUpgrade do
			pcall(Reg.Rebuild)
			local cur = AR.FindByHash(h)
			if not cur then
				Con.Log("WARN", q.Name .. " disappeared while re-upgrading")
				break
			end
			if AR.PlacingFirst() then
				job.Why = "waiting - replacing towers first"
				task.wait(1)
			else
				local lv = AR.ParseLevel(cur.Level)
				local path
				if target and lv and #lv == #target then
					-- level-driven: keep going until every path matches the old tower
					local wantHist = hist and hist[idx]
					if wantHist and lv[wantHist] and lv[wantHist] < target[wantHist] then
						path = wantHist
					else
						for p = 1, #target do if lv[p] < target[p] then path = p break end end
					end
					if not path then break end
				elseif hist and hist[idx] then
					path = hist[idx]            -- level unreadable: replay your old clicks in order
				else
					break
				end
				local can, cantWhy = AR.UpCheck(cur.Obj, cur.Name, path)
				if can == false then
					-- the game would refuse it right now: don't send anything, look again in a second
					job.Why = cantWhy
					task.wait(1)
				else
				local beforeLv, beforeCash = cur.Level, AR.Cash()
				AR.Upgrade(h, path, "reupgrade")
				-- wait for the new level to show (up to 4s). Never send another request meanwhile:
				-- a second one would buy a second level
				local t0 = os.clock()
				repeat
					task.wait(0.3)
					local okL, l = pcall(Hash.ObjLevel, cur.Obj)
				until (okL and l ~= nil and l ~= beforeLv) or os.clock() - t0 > ((type(cur.Obj) == "table" and okL) and 4 or 1.2)
				pcall(Reg.Rebuild)
				local after = AR.FindByHash(h)
				local afterCash = AR.Cash()
				local leveled = after and after.Level ~= nil and after.Level ~= beforeLv
				local paid = beforeCash and afterCash and afterCash < beforeCash
				local unknown = (beforeLv == nil) and (beforeCash == nil)
				-- when the level can be read, only a level change counts: cash can drop for other reasons
				-- (a replacement being placed), and counting that would skip a step of the upgrade path
				local success
				if beforeLv ~= nil and after and after.Level ~= nil then success = leveled else success = leveled or paid or unknown end
				if success then
					job.Why = "upgrading"
					refused, misses = 0, 0
					idx += 1
					done += 1
					AR.Stats.Upgrades += 1
					AR.NoteUpgrade(h, path)
				elseif can then
					-- the game's own checks passed and it still said no: a few tries, then stop instead of
					-- sending the same refused request every two seconds for the rest of the match
					refused += 1
					if refused >= 6 then
						Con.Log("WARN", q.Name .. ": the game refused the upgrade 6 times in a row - stopping the re-upgrade")
						Con.Event("warn", q.Name .. ": re-upgrade stopped - the game kept refusing it")
						break
					end
					job.Why = "the game didn't take the upgrade - trying again"
					task.wait(2)
				else
					misses += 1
					job.Why = "waiting for cash"
					task.wait(math.min(3 + misses, 10))   -- not enough cash yet: try again, a little slower each time
				end
				end
			end
		end
		AR.UpJobs[job] = nil
		if done > 0 then
			Con.Log("HASH", string.format("re-upgraded %s (%d upgrade%s)", q.Name, done, done == 1 and "" or "s"))
			Con.Event("upgraded", string.format("Re-upgraded %s  ·  %s", q.Name, U.Plural(done, "upgrade")))
			App.Flash("Re-upgraded " .. q.Name, T.Green)
		end
	end)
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
-- one step for the top entry. Returns how long to wait before the next step
function UQ.Step()
	local q = UQ.List[1]
	if not q then return 0.5 end
	if not Cfg.UpgradeQueue then q.Why = "paused" return 0.5 end
	local cur = AR.FindByHash(q.Hash)
	if not cur then
		UQ.Drop(q, "is gone, so it was taken off the upgrade queue", T.Warn, "warn")
		return 0.2
	end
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
	local before = cur.Level
	AR.Upgrade(q.Hash, path, "queue")
	-- wait for the new level to show before anything else is sent, so one step never buys two levels
	local t0 = os.clock()
	repeat
		task.wait(0.3)
		local okL, l = pcall(Hash.ObjLevel, cur.Obj)
	until not Live.Alive or (okL and l ~= nil and l ~= before) or os.clock() - t0 > ((type(cur.Obj) == "table" and okL) and 4 or 1.2)
	pcall(Reg.Rebuild)
	local after = AR.FindByHash(q.Hash)
	if after and after.Level ~= nil and after.Level ~= before then
		q.Refused, q.Misses = 0, 0
		UQ.Bought += 1
		AR.NoteUpgrade(q.Hash, path)
		if SR.Recording then pcall(SR.OnUpgrade, q.Hash, path, 1) end   -- you queued it, so it's part of your plan
		Con.Log("HASH", string.format("upgrade queue: %s #%s path %d -> %s", q.Name, tostring(q.Hash), path, tostring(after.Level)))
		return 0.1
	end
	if can == true then
		-- the game's own checks passed and it still said no: usually that path is maxed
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
		local ok, wait = pcall(UQ.Step)
		if not ok then
			Con.Log("WARN", "upgrade queue: " .. tostring(wait))
			wait = 2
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
			and not (App.Root and d:IsDescendantOf(App.Root)) then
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
	if SR.OnRemap then SR.OnRemap(old, new) end
end
-- tie each recorded placement to the tower that appeared for it (same type, same spot, just placed)
function SR.Track()
	if not SR.Recording or #SR.Pending == 0 then return end
	local now = os.clock()
	for i = #SR.Pending, 1, -1 do
		local p = SR.Pending[i]
		if now - p.T > 15 then
			table.remove(SR.Pending, i)
			Con.Log("WARN", "macro replay: no tower appeared for step " .. p.Step .. " (" .. p.Name .. ")")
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
	-- towers you already have become the first steps, so a recording started mid-match still replays whole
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
		if SR.Saved[i].Auto and not (SR.Play and SR.Play.Rec == SR.Saved[i]) then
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
-- "Record every match": starts once per match, a few seconds in (the tower list is ready by then), unless a
-- strategy is playing. Pressing Stop yourself stops it for the rest of that match
function SR.AutoStep()
	if not Cfg.RecordAll or Live.Lobby or SR.Recording or SR.Playing() then return nil end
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
--// STRATEGY REPLAY
--// ----------------------------------------------------------
-- Plays a saved strategy back in the order it was recorded, one step at a time. A step waits for its wave (when
-- following the waves) and for the game's own checks (cash, tower limits, the spot), then is sent once and
-- checked: a placement counts once its tower shows up, an upgrade once the level changes, a sell once the tower
-- is gone. Each tower placed is tied to the step that placed it, so later steps find it by step, never by hash.
-- A step that can't be done is skipped after a while, along with the later steps for the same tower.
SR.Play = nil
function SR.Playing()
	local P = SR.Play
	return P ~= nil and (P.State == "running" or P.State == "paused")
end
function SR.MapDiffers(rec)
	local now = SR.MapName()
	return rec.Map ~= nil and not SR.MapSame(rec.Map, now) and rec.Map ~= SR.UNKNOWN and now ~= SR.UNKNOWN, now
end
function SR.Begin(rec)
	if SR.Playing() then return false, "a replay is already running" end
	-- a match recorded by itself steps aside for a replay (what was done so far is saved)
	if SR.Recording and SR.Rec and SR.Rec.Auto then pcall(SR.Stop) end
	if SR.Recording then return false, "stop recording first" end
	if type(rec) ~= "table" or type(rec.Steps) ~= "table" or #rec.Steps == 0 then return false, "this macro has no steps" end
	if not (AR.Tpl or AR.DefaultTpl()) then return false, "Eleven doesn't know how to place towers here yet: place one tower by hand first" end
	SR.Play = {
		Rec = rec, I = 1, Map = {}, Bound = {}, Want = {}, Skipped = {}, Gone = {}, Done = 0, SkipCount = 0, Placed = 0,
		State = "running", Started = os.clock(), Why = "starting",
	}
	SR.PlayRev = (SR.PlayRev or 0) + 1
	Con.Log("INFO", "replay: started " .. rec.Name .. " (" .. #rec.Steps .. " steps, " .. (Cfg.ReplayWaves and "following the waves" or "as fast as cash allows") .. ")")
	Con.Event("info", "Replaying " .. rec.Name)
	return true
end
function SR.Pause()
	local P = SR.Play
	if P and P.State == "running" then P.State, P.Why = "paused", "paused" SR.PlayRev = (SR.PlayRev or 0) + 1 end
end
function SR.Resume()
	local P = SR.Play
	if P and P.State == "paused" then P.State, P.Why = "running", "resuming" SR.PlayRev = (SR.PlayRev or 0) + 1 end
end
function SR.Halt()
	local P = SR.Play
	if not SR.Playing() then return end
	P.State, P.Why = "stopped", "stopped at step " .. P.I .. " of " .. #P.Rec.Steps
	SR.PlayRev = (SR.PlayRev or 0) + 1
	Con.Log("INFO", "replay: " .. P.Why)
	Con.Event("info", "Stopped replaying " .. P.Rec.Name .. " at step " .. P.I .. " of " .. #P.Rec.Steps)
end
function SR.NextStep(P)
	P.Done += 1
	P.I += 1
	P.Cur = nil
	SR.PlayRev = (SR.PlayRev or 0) + 1
	return 0.05
end
-- quiet: the later steps of a tower that was skipped or is gone (one notice for the tower is enough)
function SR.SkipStep(P, why, quiet)
	local s = P.Rec.Steps[P.I]
	P.Skipped[P.I] = why
	P.SkipCount += 1
	local text = "skipped step " .. P.I .. " (" .. (s and SR.Describe(P.Rec, s) or "?") .. "): " .. why
	Con.Log("INFO", "replay: " .. text)
	if not quiet then
		Con.Event("warn", "Replay " .. text)
		App.Flash("Replay " .. text, T.Warn)
	end
	P.I += 1
	P.Cur = nil
	SR.PlayRev = (SR.PlayRev or 0) + 1
	return 0.05
end
-- a tower of yours of this type standing on the spot that no step has claimed yet
function SR.FreeTowerAt(P, pos, name, radius)
	local best, bd
	for _, e in ipairs(Reg.List) do
		if e.Mine and e.Hash ~= nil and not P.Bound[tostring(e.Hash)] and not AR.Gone[e.M] and not AR.Limbo[e.M] then
			local p = D.Pivot(e.M)
			local d = p and AR.Flat(p, pos)
			if d and d < (radius or 1.5) and (AR.Key(e.Name) == AR.Key(name) or d < 1) and (not bd or d < bd) then best, bd = e, d end
		end
	end
	return best
end
-- tie a tower to the step that placed it. placed: Eleven placed it, so hand auto-replace the exact spot too
function SR.Bind(P, i, e, raw, s, placed)
	P.Map[i] = e.Hash
	P.Bound[tostring(e.Hash)] = i
	local lv = AR.ParseLevel(e.Level)
	local want = {}
	for p = 1, (lv and #lv or 2) do want[p] = 0 end
	P.Want[i] = want
	if placed then
		local k = AR.Known[e.M]
		if not k then
			k = { M = e.M }
			AR.Known[e.M] = k
		end
		k.PlaceName, k.Raw, k.PlacePos, k.Rot = s.Tower, raw, (typeof(raw) == "CFrame" and raw.Position or raw), s.Rot
	end
end
-- auto-replace put a tower back: it has a new hash but it's still the same step
function SR.OnRemap(old, new)
	local P = SR.Play
	if not P then return end
	local i = P.Bound[tostring(old)]
	if i then
		P.Bound[tostring(old)] = nil
		P.Bound[tostring(new)] = i
		P.Map[i] = new
	end
end
function SR.BeingReplaced(h)
	if AR.Placing and Hash.Same(AR.Placing.OldHash, h) then return true end
	for _, q in ipairs(AR.Queue) do if Hash.Same(q.OldHash, h) then return true end end
	return false
end
-- the step's tower, or nil + what to do: "wait" (auto-replace is putting it back) or "gone"
function SR.StepTower(P, s, cur)
	local h = P.Map[s.Ref]
	if h == nil then return nil, "gone" end
	local e = AR.FindByHash(h)
	if e then return e, h end
	if SR.BeingReplaced(h) then cur.Since = os.clock() return nil, "wait" end
	-- it may have just died: give auto-replace a moment to notice before writing it off
	if Cfg.AutoReplace and os.clock() - cur.Since < 15 then return nil, "wait" end
	return nil, "gone"
end
function SR.DoPlace(P, s, cur)
	local raw = AR.Dec(s.Pos)
	local pos = typeof(raw) == "CFrame" and raw.Position or raw
	if typeof(pos) ~= "Vector3" then return SR.SkipStep(P, "no spot was saved for it") end
	-- already standing there (you placed it, it showed up late, or you restarted the replay): use it
	local have = SR.FreeTowerAt(P, pos, s.Tower)
	if have then
		SR.Bind(P, P.I, have, raw, s, cur.Sent)
		if cur.Sent then P.Placed += 1 end
		return SR.NextStep(P)
	end
	if cur.Hold and os.clock() < cur.Hold then P.Why = "placed, waiting for it to show up" return 0.5 end
	if cur.Sent and cur.Tries >= 3 then return SR.SkipStep(P, "the game took it but the tower never showed up") end
	local ok, why = AR.CanPlace(s.Tower)
	if not ok then
		if string.find(why, "cash", 1, true) then
			cur.Since = os.clock()   -- waiting for cash never counts towards giving up
			P.Why = why
			return 0.5
		end
		if os.clock() - cur.Since > 30 then return SR.SkipStep(P, why) end
		P.Why = why
		return 1
	end
	local q = { Name = s.Tower, PlaceName = s.Tower, Raw = raw, Pos = pos, Rot = s.Rot, For = "replay" }
	if AR.SpotOk(q, AR.Spot(q)) == false then
		if os.clock() - cur.Since > 30 then return SR.SkipStep(P, "its spot stayed blocked") end
		P.Why = "spot taken - waiting for it to clear"
		return 1
	end
	cur.Tries += 1
	P.Why = "placing " .. s.Tower
	local before = AR.Snapshot()
	local tpl = AR.Tpl or AR.DefaultTpl()
	local okP, res = AR.Place(q)
	if okP and tpl and tpl.Method == "FireServer" then res = true end   -- a RemoteEvent never answers
	local t0, placed = os.clock(), nil
	repeat
		task.wait(0.25)
		pcall(Reg.Rebuild)
		placed = AR.NewNear(pos, before, 2.5, s.Tower) or SR.FreeTowerAt(P, pos, s.Tower, 1)
	until placed or not Live.Alive or os.clock() - t0 > ((okP and res) and 6 or 1.5)
	if placed then
		SR.Bind(P, P.I, placed, raw, s, true)
		P.Placed += 1
		return SR.NextStep(P)
	end
	if okP and res then
		-- the game said yes: give the tower time to show up before ever placing again (no doubles)
		cur.Sent, cur.Hold = true, os.clock() + 10
		P.Why = "placed, waiting for it to show up"
		return 0.5
	end
	cur.Refused += 1
	if cur.Refused >= 3 then return SR.SkipStep(P, okP and "the game refused it 3 times" or ("error: " .. tostring(res))) end
	P.Why = "the game refused it - trying again"
	return 2
end
function SR.DoUpgrade(P, s, cur)
	local e, h = SR.StepTower(P, s, cur)
	if not e then
		if h == "wait" then P.Why = "waiting for its tower to be put back" return 1 end
		P.Gone[s.Ref] = true
		return SR.SkipStep(P, "its tower (step " .. s.Ref .. ") is gone")
	end
	local lv = AR.ParseLevel(e.Level)
	if not lv then
		if os.clock() - cur.Since > 20 then return SR.SkipStep(P, "can't read its level") end
		P.Why = "can't read its level"
		return 1
	end
	local want = P.Want[s.Ref] or {}
	P.Want[s.Ref] = want
	local target = (want[s.Path] or 0) + 1
	-- it already has this level (you bought it, the upgrade queue did, or auto-replace re-upgraded it): done
	if (lv[s.Path] or 0) >= target then
		want[s.Path] = target
		return SR.NextStep(P)
	end
	local can, why = AR.UpCheck(e.Obj, e.Name, s.Path)
	if can == false then P.Why = why return 0.5 end
	P.Why = "upgrading " .. e.Name .. " path " .. s.Path
	local before = e.Level
	AR.Upgrade(h, s.Path, "replay")
	local t0 = os.clock()
	repeat
		task.wait(0.3)
		local okL, l = pcall(Hash.ObjLevel, e.Obj)
	until not Live.Alive or (okL and l ~= nil and l ~= before) or os.clock() - t0 > ((type(e.Obj) == "table" and okL) and 4 or 1.2)
	pcall(Reg.Rebuild)
	local after = AR.FindByHash(h)
	if after and after.Level ~= nil and after.Level ~= before then
		AR.NoteUpgrade(h, s.Path)
		local lv2 = AR.ParseLevel(after.Level)
		if lv2 and (lv2[s.Path] or 0) >= target then
			want[s.Path] = target
			return SR.NextStep(P)
		end
		return 0.1
	end
	if can == true then
		cur.Refused += 1
		if cur.Refused >= 4 then return SR.SkipStep(P, "the game didn't take path " .. s.Path .. " (it may be maxed)") end
		P.Why = "the game didn't take it - trying again"
		return 2
	end
	cur.Misses += 1
	P.Why = "waiting for cash"
	return math.min(2 + cur.Misses, 8)
end
function SR.DoSell(P, s, cur)
	local e, h = SR.StepTower(P, s, cur)
	if not e then
		if h == "wait" then P.Why = "waiting for its tower to be put back" return 1 end
		return SR.NextStep(P)   -- already gone: nothing to sell
	end
	if cur.Tries >= 3 then return SR.SkipStep(P, "the game didn't sell it") end
	cur.Tries += 1
	P.Why = "selling " .. e.Name
	local okS, err = AR.Sell(h, "replay")
	if not okS then return SR.SkipStep(P, tostring(err)) end
	local t0 = os.clock()
	repeat
		task.wait(0.25)
		pcall(Reg.Rebuild)
	until not AR.FindByHash(h) or not Live.Alive or os.clock() - t0 > 4
	if not AR.FindByHash(h) then
		P.Bound[tostring(h)] = nil
		P.Map[s.Ref] = nil
		return SR.NextStep(P)
	end
	P.Why = "the game didn't sell it yet - trying again"
	return 2
end
-- one step. Returns how long to wait before the next one
function SR.PlayStep()
	local P = SR.Play
	if not P or P.State ~= "running" then return 0.5 end
	local rec = P.Rec
	local s = rec.Steps[P.I]
	if not s then
		P.State, P.Why = "done", "finished"
		SR.PlayRev = (SR.PlayRev or 0) + 1
		local text = "Finished replaying " .. rec.Name .. "  ·  " .. U.Plural(P.Done, "step") .. (P.SkipCount > 0 and (", " .. P.SkipCount .. " skipped") or "")
		Con.Log("INFO", "replay: " .. text)
		Con.Event("info", text)
		App.Flash(text, T.Good)
		return 0.5
	end
	local cur = P.Cur
	if not cur or cur.I ~= P.I then
		cur = { I = P.I, Since = os.clock(), Tries = 0, Refused = 0, Misses = 0 }
		P.Cur = cur
	end
	if s.K ~= "place" then
		if type(s.Ref) ~= "number" or P.Skipped[s.Ref] or P.Gone[s.Ref] then return SR.SkipStep(P, "its tower (step " .. tostring(s.Ref) .. ") isn't there", true) end
	end
	-- replacing dead towers comes first
	if AR.PlacingFirst() or next(AR.UpJobs) ~= nil then P.Why = "waiting - auto-replace goes first" return 1 end
	-- following the waves: nothing before the wave it was done in. Towers you already had when the recording
	-- started were placed before that wave, so they go as soon as you can afford them
	if Cfg.ReplayWaves and not s.Start and type(s.Wave) == "number" then
		local w = tonumber((App.Data or {}).Wave)
		if w and w < s.Wave then
			cur.Since = os.clock()
			P.Why = "waiting for wave " .. s.Wave
			return 0.5
		end
	end
	if s.K == "place" then return SR.DoPlace(P, s, cur) end
	if s.K == "upgrade" then return SR.DoUpgrade(P, s, cur) end
	if s.K == "sell" then return SR.DoSell(P, s, cur) end
	return SR.SkipStep(P, "unknown step type " .. tostring(s.K), true)
end
function SR.PlayLoop()
	while Live.Alive do
		local ok, wait = pcall(SR.PlayStep)
		if not ok then
			Con.Log("WARN", "replay: " .. tostring(wait))
			wait = 2
		end
		task.wait(type(wait) == "number" and wait or 0.5)
	end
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
-- how far step i is, judging by your towers: done?, have, need (for the window: "2 of 4 placed")
function GD.Status(g, i, mine)
	local s = g.Steps[i]
	if not s or not s.Tower or (s.K ~= "place" and s.K ~= "upgrade" and s.K ~= "sell") then return false end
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
	if s.K == "sell" then return have.Count <= want, have.Count, want end
	if s.K == "place" and have.Count < want then return false, have.Count, want, "placed" end
	if not s.Spec then return s.K == "place", have.Count, want, "placed" end
	-- at the level: as many as this step and the ones before it at the same level ask for
	local need = 0
	if s.All then
		need = math.max(1, have.Count)
	else
		local key = GD.SpecText(s.Spec)
		for j = 1, i do
			local x = g.Steps[j]
			if (x.K == "place" or x.K == "upgrade") and x.Spec and x.Tower and GD.Key(x.Tower) == k and GD.SpecText(x.Spec) == key then need += x.Count or 1 end
		end
	end
	local n = 0
	for _, lv in ipairs(have.Levels) do if GD.Meets(lv, s.Spec) then n += 1 end end
	return n >= need, n, need, "at " .. GD.SpecText(s.Spec)
end
-- is step i done? (abilities and notes never are by themselves: you press Next)
function GD.Done(g, i, mine)
	return (GD.Status(g, i, mine)) == true
end
-- start following a guide. In the lobby it shows your loadout, and carries on in your next match
function GD.Begin(g, at)
	if not g or #g.Steps == 0 then return false, "this guide has no steps yet" end
	GD.Run = { G = g, I = math.clamp(at or 1, 1, #g.Steps + 1), Manual = {}, Started = os.clock() }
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
	if R.I <= #R.G.Steps then R.Manual[R.I] = true R.I += 1 end
	R.Hold = nil
	R.Rev = (R.Rev or 0) + 1
	GD.SaveRun()
end
function GD.Back()
	local R = GD.Run
	if not R or R.I <= 1 then return end
	R.I -= 1
	R.Manual[R.I] = nil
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
-- a saved macro as a guide: its towers become the loadout, its steps the lines ("place 2 2-0 farm")
function GD.FromMacro(rec)
	local loadout, seen, list = {}, {}, {}
	local lv = {}   -- [place step] = { p1, p2 }
	local function same(a, b) return (a == nil and b == nil) or (a ~= nil and b ~= nil and a[1] == b[1] and a[2] == b[2]) end
	for _, s in ipairs(rec.Steps or {}) do
		local last = list[#list]
		if s.K == "place" then
			local t = tostring(s.Tower)
			if not seen[GD.Key(t)] and #loadout < 6 then seen[GD.Key(t)] = true table.insert(loadout, t) end
			lv[s.I] = { 0, 0 }
			table.insert(list, { K = "place", Tower = t, Count = 1, Refs = { s.I } })
		elseif s.K == "upgrade" then
			local p = rec.Steps[s.Ref]
			local l = lv[s.Ref]
			if p and l then
				l[s.Path == 2 and 2 or 1] += 1
				local now = { l[1], l[2] }
				if last and last.K == "place" and #last.Refs == 1 and last.Refs[1] == s.Ref then last.Lv = now   -- straight after its place: "place 1 2-0 farm"
				elseif last and last.K == "upgrade" and last.Ref == s.Ref then last.Lv = now
				else table.insert(list, { K = "upgrade", Tower = tostring(p.Tower), Ref = s.Ref, Count = 1, Lv = now }) end
			end
		elseif s.K == "sell" then
			local p = rec.Steps[s.Ref]
			if p then table.insert(list, { K = "sell", Tower = tostring(p.Tower), Count = 1 }) end
		end
	end
	-- the same line again straight after: one line with a bigger number
	local merged = {}
	for _, e in ipairs(list) do
		local m = merged[#merged]
		if m and m.K == e.K and m.Tower == e.Tower and same(m.Lv, e.Lv) and e.K ~= "upgrade" then
			m.Count += e.Count
		elseif m and m.K == "upgrade" and e.K == "upgrade" and m.Tower == e.Tower and same(m.Lv, e.Lv) and m.Ref ~= e.Ref then
			m.Count += 1
			m.Ref = e.Ref
		else
			table.insert(merged, { K = e.K, Tower = e.Tower, Count = e.Count, Lv = e.Lv, Ref = e.Ref })
		end
	end
	local lines = {}
	for _, e in ipairs(merged) do
		local lvt = e.Lv and (" " .. e.Lv[1] .. "-" .. e.Lv[2]) or ""
		if e.K == "place" then table.insert(lines, "place " .. e.Count .. lvt .. " " .. e.Tower)
		elseif e.K == "upgrade" then table.insert(lines, "upgrade " .. e.Count .. lvt .. " " .. e.Tower)
		else table.insert(lines, "remove " .. e.Count .. " " .. e.Tower) end
	end
	GD.Load()
	local g = { Id = GD.NewId(), Name = string.sub(tostring(rec.Name or "Macro"), 1, 40), Map = (rec.Map and rec.Map ~= SR.UNKNOWN) and rec.Map or "", Mode = "",
		Loadout = loadout, Text = table.concat(lines, "\n"), Created = os.date("%Y-%m-%d %H:%M") }
	g.Updated = g.Created
	GD.Refresh(g)
	table.insert(GD.List, 1, g)
	GD.Write()
	GD.Rev = (GD.Rev or 0) + 1
	return g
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
--// AUTO JOIN  (lobby)
--// ----------------------------------------------------------
-- Eleven never clicks through the game's menus. You teach it once: pick what you're about to join, press Teach,
-- and do it by hand. While teaching, the remote hook sees every call the game sends.
--  * Play Solo (Survival · Easy): the one call that starts the match is kept, as before.
--  * Play Group (Matchmaking · Easy, Party · Easy): taught step by step - PLAY GROUP, the Matchmaking / Party tab,
--    Change mode, the mode, Start Game. Each step keeps the button you pressed and the calls the game sent for it.
--    Joining presses the same buttons (it finds the Party tab or the Elite row by their text, so one teach covers
--    the others) and only sends a step's calls itself when the press didn't make the game send them. A value the
--    game handed back earlier (a group id) is filled in fresh each time, and your own name / UserId are saved as
--    "you", so a taught join works for anyone.
-- What you taught can be copied as a code (ELEVENJOIN1:...). Codes pasted into AJ.BUILTIN ship with Eleven, so
-- players don't have to teach anything.
AJ.DIFFS = { "Easy", "Intermediate", "Elite", "Expert" }
AJ.PRESETS = { "Survival · Easy", "Survival · Intermediate", "Survival · Elite", "Survival · Expert" }   -- Play Solo
AJ.WAYS = { "Matchmaking", "Party", "Solo" }
AJ.MODES = { "Easy", "Intermediate", "Elite", "Expert", "Tower Battles Part 2" }   -- Play Group -> Change mode
AJ.WAIT = { Matchmaking = 180, Party = 30, Solo = 30 }    -- seconds without a teleport before trying again
AJ.TEACH = { Matchmaking = 120, Party = 120, Solo = 60 }  -- seconds to do it by hand
AJ.Teaching, AJ.Why, AJ.Tries = nil, "off", 0
AJ.GOOD = { "play", "solo", "start", "queue", "match", "join", "teleport", "game", "mode", "lobby", "party", "elevator", "difficulty", "group", "create", "host", "ready", "begin" }
-- never part of a join, and never sent again: noise, and anything that spends, gives or invites
-- (a word ending in $ only matches that whole word: "log$" is Log or Logs, never Logic)
AJ.BAD = { "chat", "mouse", "camera", "input", "ping$", "analytic", "sound", "setting", "emote$", "animation", "replicat", "heartbeat", "log$",
	"purchase", "buy$", "shop", "gift", "trade", "redeem", "robux", "product", "gamepass", "invite", "kick", "report", "reward", "claim", "daily", "spin$", "crate" }
-- undoes a join: left out of a taught run
AJ.STOP = { "leave", "cancel", "quit", "exit", "decline", "close", "stop" }
AJ.PREFIX = "ELEVENJOIN1:"
AJ.BUILTIN = {}   -- ELEVENJOIN1 codes built into Eleven, so players can join without teaching
AJ.Built = {}

-- "Matchmaking · Easy" -> "Matchmaking"; anything else is Play Solo
function AJ.WayOf(label)
	label = tostring(label or "")
	for _, w in ipairs({ "Matchmaking", "Party" }) do
		local pre = w .. " · "
		if string.sub(label, 1, #pre) == pre then return w end
	end
	return "Solo"
end
-- "Matchmaking · Easy" -> "Easy", "Survival · Elite" -> "Elite"
function AJ.ModeOf(label)
	label = tostring(label or "")
	local way = AJ.WayOf(label)
	if way ~= "Solo" then return string.sub(label, #(way .. " · ") + 1) end
	local last = label
	for seg in string.gmatch(label, "[^·]+") do last = seg end
	return (string.gsub(last, "^%s*(.-)%s*$", "%1"))
end
function AJ.LabelFor(way, mode)
	mode = tostring(mode or "Easy")
	if way == "Solo" then return table.find(AJ.DIFFS, mode) and ("Survival · " .. mode) or mode end
	return way .. " · " .. mode
end
-- the rows the Auto join page lists for a way: the usual ones, then anything else taught (or built in) for it
function AJ.Labels(way)
	local out, seen = {}, {}
	if way == "Solo" then
		for _, l in ipairs(AJ.PRESETS) do table.insert(out, l) seen[l] = true end
	else
		for _, m in ipairs(AJ.MODES) do local l = way .. " · " .. m table.insert(out, l) seen[l] = true end
	end
	local extra = {}
	for l in pairs(AJ.Calls()) do if not seen[l] and AJ.WayOf(l) == way then table.insert(extra, l) end end
	table.sort(extra)
	for _, l in ipairs(extra) do table.insert(out, l) end
	return out
end

-- any value a remote call can carry, as JSON (tables nested up to 4 deep, instances by path). You (your player,
-- name and UserId) are saved as "you", and a value an earlier call handed back (refs) as "what call N returned".
function AJ.Enc(v, depth, refs)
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
			local ek, ex = AJ.Enc(k, depth + 1), AJ.Enc(x, depth + 1, refs)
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
function AJ.Dec(e, ctx)
	if type(e) ~= "table" then return nil end
	if e.t == "nil" then return nil end
	if e.t == "me" then return LP end
	if e.t == "myid" then return LP.UserId end
	if e.t == "myname" then return LP.Name end
	if e.t == "ref" then
		local r = ctx and ctx[tonumber(e.s) or 0]
		if e.k ~= nil then r = type(r) == "table" and r[AJ.Dec(e.k)] or nil end
		return r
	end
	if e.t == "tbl" then
		local out = {}
		for _, kv in ipairs(e.k or {}) do
			local k = AJ.Dec(kv[1], ctx)
			if k ~= nil then out[k] = AJ.Dec(kv[2], ctx) end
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
function AJ.EncArgs(args, refs)
	local enc = {}
	for i = 1, args.n or #args do
		local e = AJ.Enc(args[i], 0, refs)
		if e == nil and args[i] ~= nil then return nil end
		enc[i] = e or { t = "nil" }
	end
	return enc
end
function AJ.ArgsOf(s, ctx)
	local args = { n = tonumber(s.N) or 0 }
	for i = 1, args.n do
		local e = type(s.Args) == "table" and (s.Args[i] or s.Args[tostring(i)])
		args[i] = AJ.Dec(e, ctx)
	end
	return args
end

-- what you taught (Eleven.json)
function AJ.Mine() return type(Cfg.JoinCalls) == "table" and Cfg.JoinCalls or {} end
-- what Eleven knows: built in, then yours on top. One you worked out never hides one taught by hand.
function AJ.Calls()
	local out = {}
	for k, v in pairs(AJ.Built) do out[k] = v end
	for k, v in pairs(AJ.Mine()) do
		local b = out[k]
		if not (type(v) == "table" and v.From and b and not b.From) then out[k] = v end
	end
	return out
end
function AJ.FindRemote(path)
	local inst = game
	for part in string.gmatch(tostring(path), "[^%.]+") do inst = inst and inst:FindFirstChild(part) end
	if inst and (inst:IsA("RemoteFunction") or inst:IsA("RemoteEvent")) then return inst end
	return nil
end
-- a saved join, ready to send: a list of { Remote, Method, N, Args (saved), Gap }, or nil + why
function AJ.Get(label)
	local c = AJ.Calls()[label]
	if type(c) ~= "table" then return nil, "not taught yet" end
	if c.Guided then
		if type(c.Stages) ~= "table" or #c.Stages == 0 then return nil, "not taught yet" end
		return c.Stages, c
	end
	local list = type(c.Steps) == "table" and c.Steps or { c }
	if #list == 0 or type(list[1].Remote) ~= "string" then return nil, "not taught yet" end
	local steps = {}
	for i, s in ipairs(list) do
		local inst = AJ.FindRemote(s.Remote)
		if not inst then return nil, "the game's remote " .. tostring(s.Remote) .. " isn't there any more - teach it again" end
		steps[i] = { Remote = inst, Method = s.Method, N = s.N, Args = s.Args, Gap = tonumber(s.Gap) or 0 }
	end
	return steps, c
end

-- "Survival · Easy" -> { "survival", "easy" }
function AJ.Words(label)
	local out = {}
	for w in string.gmatch(string.lower(tostring(label or "")), "[%w]+") do if #w > 2 then table.insert(out, w) end end
	return out
end
-- the strings a call carries (inside tables too)
function AJ.Strings(v, out, depth)
	out, depth = out or {}, depth or 0
	if type(v) == "string" then table.insert(out, string.lower(v))
	elseif type(v) == "table" and depth < 4 then
		for k, x in pairs(v) do
			AJ.Strings(k, out, depth + 1)
			AJ.Strings(x, out, depth + 1)
		end
	end
	return out
end
-- "PlaySoloGame" -> { "play", "solo", "game" }, so "log" can't match "soLOGame"
function AJ.Tokens(name)
	name = string.gsub(tostring(name), "(%l)(%u)", "%1 %2")
	name = string.gsub(name, "(%u)(%u%l)", "%1 %2")
	local out = {}
	for t in string.gmatch(string.lower(name), "%a+") do table.insert(out, t) end
	return out
end
function AJ.HasWord(name, words)
	for _, t in ipairs(AJ.Tokens(name)) do
		for _, w in ipairs(words) do
			local whole = string.match(w, "^(.-)%$$")
			if whole then
				if t == whole or t == whole .. "s" then return true end
			elseif string.sub(t, 1, #w) == w then return true end
		end
	end
	return false
end
-- how much a call looks like "start this match"
function AJ.Score(call, label)
	if AJ.HasWord(call.Remote.Name, AJ.BAD) then return -100 end
	local name = string.lower(call.Remote.Name)
	local score = 0
	for _, w in ipairs(AJ.GOOD) do if string.find(name, w, 1, true) then score += 3 break end end
	local strs = AJ.Strings(call.Args)
	for _, w in ipairs(AJ.Words(label)) do
		for _, s in ipairs(strs) do
			if string.find(s, w, 1, true) then score += 10 break end
		end
	end
	return score
end
function AJ.Teach(label)
	if not AR.Hooked() then return false, "teaching needs the remote hook, and this executor doesn't have one" end
	label = tostring(label or "")
	if label == "" then return false, "pick what you're about to join first" end
	-- a copy of what was there, so Cancel can put it back
	local snap = {}
	for k, v in pairs(AJ.Mine()) do snap[k] = v end
	local t = { Label = label, Way = AJ.WayOf(label), Started = os.clock(), Calls = {}, Best = nil, Snap = snap }
	if t.Way ~= "Solo" then
		t.Guided, t.Cur, t.Pre, t.LastAct, t.Stages = true, 1, {}, os.clock(), {}
		for i, st in ipairs(AJ.STAGES) do t.Stages[i] = { Key = st.Key, Calls = {} } end
	end
	AJ.Teaching = t
	G.ElevenTeach = true
	Con.Log("INFO", "auto join: watching for " .. label)
	return true
end
function AJ.StopTeach()
	local t = AJ.Teaching
	AJ.Teaching = nil
	G.ElevenTeach = nil
	return t
end
-- Cancel while teaching: nothing from this try is kept
function AJ.AbortTeach()
	local t = AJ.StopTeach()
	if t and t.Snap then
		Cfg.JoinCalls = next(t.Snap) and t.Snap or false
		Store.Save()
		AJ.Rev = (AJ.Rev or 0) + 1
	end
	return t
end
-- every remote call the game sends while teaching (from the hook; res is what an InvokeServer returned)
function AJ.OnCall(remote, method, args, res)
	local t = AJ.Teaching
	if not t or #t.Calls > 400 then return end
	local copy = { n = args.n or #args }
	for i = 1, copy.n do copy[i] = args[i] end
	local call = { Remote = remote, Method = method, Args = copy, T = os.clock() }
	if method == "InvokeServer" and type(res) == "table" then call.Res = res end
	call.Score = AJ.Score(call, t.Label)
	call.Stop = AJ.HasWord(remote.Name, AJ.STOP)
	table.insert(t.Calls, call)
	if t.Guided then
		-- a call belongs to the button pressed just before it
		if call.Score > -100 and not call.Stop then
			local k = math.min(t.Cur - 1, #t.Stages)
			table.insert(k >= 1 and t.Stages[k].Calls or t.Pre, call)
		end
		return
	end
	if t.Way == "Solo" then
		if call.Score >= 3 and (not t.Best or call.Score >= t.BestScore) then
			t.Best, t.BestScore = call, call.Score
			AJ.Learn(t.Label, call, call.Score)
		end
	elseif call.Score >= 3 and not call.Stop then
		AJ.SaveRun(t)   -- now: a party can teleport any moment
	end
end

-- swap one word in a string, matching its case ("Easy" -> "Elite", "easy" -> "elite", "EasyMode" -> "EliteMode").
-- exact: only when the whole string is that word.
function AJ.SwapStr(s, from, to, exact)
	local ls, lf = string.lower(s), string.lower(from)
	local function cased(seg)
		if seg == string.upper(seg) and seg ~= string.lower(seg) then return string.upper(to) end
		if seg == string.lower(seg) then return string.lower(to) end
		return to
	end
	if ls == lf then return cased(s), true end
	if exact then return s, false end
	local i, j = string.find(ls, lf, 1, true)
	if not i then return s, false end
	local before, after, first = string.sub(s, i - 1, i - 1), string.sub(s, j + 1, j + 1), string.sub(s, i, i)
	local okB = i == 1 or not string.match(before, "%a") or (string.match(first, "%u") ~= nil and string.match(before, "%l") ~= nil)
	local okA = j == #s or not string.match(after, "%a") or string.match(after, "%u") ~= nil
	if not (okB and okA) then return s, false end
	return string.sub(s, 1, i - 1) .. cased(string.sub(s, i, j)) .. string.sub(s, j + 1), true
end
-- swaps: { { from, to, exact }, ... } applied to every string inside v
function AJ.SwapDeep(v, swaps, depth)
	depth = depth or 0
	if type(v) == "string" then
		local any = false
		for _, sw in ipairs(swaps) do
			local nv, hit = AJ.SwapStr(v, sw[1], sw[2], sw[3])
			v = nv
			any = any or hit
		end
		return v, any
	end
	if type(v) == "table" and depth < 4 then
		local out, any = {}, false
		for k, x in pairs(v) do
			local nx, hit = AJ.SwapDeep(x, swaps, depth + 1)
			out[k] = nx
			any = any or hit
		end
		return out, any
	end
	return v, false
end
-- the old single-word swap (Play Solo): whole strings only
function AJ.Swap(v, from, to, depth)
	return AJ.SwapDeep(v, { { from, to, true } }, depth)
end

--// Play Solo: one call
function AJ.Save(label, remote, method, args, extra)
	local enc = AJ.EncArgs(args)
	if not enc then return false end
	local calls = AJ.Mine()
	local c = { Remote = remote:GetFullName(), Method = method, N = args.n or #args, Args = enc, At = os.date("%Y-%m-%d %H:%M") }
	for k, v in pairs(extra or {}) do c[k] = v end
	calls[label] = c
	Cfg.JoinCalls = calls
	return true
end
function AJ.Learn(label, call, score)
	if not AJ.Save(label, call.Remote, call.Method, call.Args, { Score = score }) then
		Con.Log("WARN", "auto join: couldn't save the call from " .. call.Remote.Name)
		return
	end
	-- the difficulty is in the call as text: work out the others from it (marked as worked out, not taught)
	local derived = 0
	for _, from in ipairs(AJ.DIFFS) do
		local strs = AJ.Strings(call.Args)
		if table.find(strs, string.lower(from)) then
			for _, to in ipairs(AJ.DIFFS) do
				if to ~= from then
					local newLabel = string.gsub(label, from, to)
					local existing, built = AJ.Mine()[newLabel], AJ.Built[newLabel]
					if newLabel ~= label and not (existing and not existing.From) and not (built and not built.From) then
						local args = { n = call.Args.n }
						for i = 1, call.Args.n do args[i] = (AJ.Swap(call.Args[i], from, to)) end
						if AJ.Save(newLabel, call.Remote, call.Method, args, { From = label }) then derived += 1 end
					end
				end
			end
			break
		end
	end
	Store.Save()
	pcall(Store.Flush)   -- now: the teleport may come any moment
	Con.Log("INFO", "auto join: learned " .. label .. " from " .. call.Remote.Name .. (derived > 0 and (" (+" .. derived .. " worked out)") or ""))
	Con.Event("info", "Auto join learned " .. label)
	AJ.Rev = (AJ.Rev or 0) + 1
end

--// Play Group: a run of calls
function AJ.Key(c)
	local ok, s = pcall(function() return S.HttpService:JSONEncode(AJ.EncArgs(c.Args) or {}) end)
	return c.Remote:GetFullName() .. "|" .. tostring(c.Method) .. "|" .. (ok and s or tostring(c.T))
end
-- the calls worth sending again, in order: no noise (bad names, remotes the game calls all the time), nothing
-- that undoes a join, no double presses. nil when nothing looked like starting a match.
function AJ.Build(t)
	local count = {}
	for _, c in ipairs(t.Calls) do count[c.Remote] = (count[c.Remote] or 0) + 1 end
	local steps, good, lastKey = {}, 0, nil
	for _, c in ipairs(t.Calls) do
		if c.Score > -100 and not c.Stop and count[c.Remote] <= 8 then
			local key = AJ.Key(c)
			if key ~= lastKey then
				table.insert(steps, c)
				lastKey = key
				if c.Score >= 3 then good += 1 end
			end
		end
	end
	if good == 0 then return nil end
	-- too long: drop the calls that look least like a join first
	while #steps > 12 do
		local drop = 1
		for i, c in ipairs(steps) do if c.Score < 3 then drop = i break end end
		table.remove(steps, drop)
	end
	return steps
end
-- an id the game handed back (long text, or a big number), not a mode name or a yes/no
function AJ.IdLike(v)
	if type(v) == "string" then
		if #v < 6 or #v > 200 then return false end
		local l = string.lower(v)
		for _, w in ipairs(AJ.MODES) do if l == string.lower(w) then return false end end
		for _, w in ipairs(AJ.WAYS) do if l == string.lower(w) then return false end end
		return true
	end
	return type(v) == "number" and v == v and math.abs(v) >= 1000 and math.abs(v) < 1e15
end
function AJ.RefsFrom(res, i, refs)
	local r = type(res) == "table" and res[1]
	if r == nil then return end
	if AJ.IdLike(r) then refs[r] = { t = "ref", s = i } return end
	if type(r) == "table" then
		local n = 0
		for k, x in pairs(r) do
			n += 1
			if n > 30 then break end
			if (type(k) == "string" or type(k) == "number") and AJ.IdLike(x) then refs[x] = { t = "ref", s = i, k = AJ.Enc(k) } end
		end
	end
end
function AJ.SaveSteps(label, steps, swaps, extra)
	local refs, out, prevT = {}, {}, nil
	for i, c in ipairs(steps) do
		local args = c.Args
		if swaps then
			local copy = { n = args.n }
			for k = 1, args.n do copy[k] = (AJ.SwapDeep(args[k], swaps)) end
			args = copy
		end
		local enc = AJ.EncArgs(args, refs)
		if not enc then return false end
		local gap = prevT and math.clamp(c.T - prevT, 0.3, 2) or 0
		prevT = c.T
		out[i] = { Remote = c.Remote:GetFullName(), Method = c.Method, N = args.n, Args = enc, Gap = math.floor(gap * 10 + 0.5) / 10 }
		if c.Res then AJ.RefsFrom(c.Res, i, refs) end
	end
	local mine = AJ.Mine()
	local e = { Steps = out, At = os.date("%Y-%m-%d %H:%M"), Way = AJ.WayOf(label) }
	for k, v in pairs(extra or {}) do e[k] = v end
	mine[label] = e
	Cfg.JoinCalls = mine
	return true
end
function AJ.Hits(steps, word, exact)
	for _, c in ipairs(steps) do
		for k = 1, c.Args.n do
			local _, hit = AJ.SwapDeep(c.Args[k], { { word, word, exact } })
			if hit then return true end
		end
	end
	return false
end
-- the mode (and Matchmaking / Party) is in the calls as text: work out the others from it
function AJ.DeriveSteps(label, steps)
	local way, mode = AJ.WayOf(label), AJ.ModeOf(label)
	local other = way == "Matchmaking" and "Party" or "Matchmaking"
	local modeHit = table.find(AJ.DIFFS, mode) ~= nil and AJ.Hits(steps, mode, false)
	local wayHit = AJ.Hits(steps, way, true)
	local mine, built, n = AJ.Mine(), AJ.Built, 0
	local function try(newLabel, swaps)
		if newLabel == label then return end
		local m, b = mine[newLabel], built[newLabel]
		if (m and not m.From) or (b and not b.From) then return end   -- taught by hand or built in: keep it
		if AJ.SaveSteps(newLabel, steps, swaps, { From = label }) then n += 1 end
	end
	if modeHit then
		for _, d in ipairs(AJ.DIFFS) do if d ~= mode then try(way .. " · " .. d, { { mode, d } }) end end
	end
	if wayHit then
		try(other .. " · " .. mode, { { way, other, true } })
		if modeHit then
			for _, d in ipairs(AJ.DIFFS) do if d ~= mode then try(other .. " · " .. d, { { way, other, true }, { mode, d } }) end end
		end
	end
	return n
end
function AJ.SaveRun(t, final)
	local steps = AJ.Build(t)
	if not steps then return false end
	if not AJ.SaveSteps(t.Label, steps, nil, nil) then
		Con.Log("WARN", "auto join: couldn't save what the game sent for " .. t.Label)
		return false
	end
	t.Derived = AJ.DeriveSteps(t.Label, steps)
	t.Saved, t.Steps = true, #steps
	Store.Save()
	pcall(Store.Flush)
	AJ.Rev = (AJ.Rev or 0) + 1
	if final then
		Con.Log("INFO", "auto join: learned " .. t.Label .. " (" .. #steps .. " calls" .. (t.Derived > 0 and (", +" .. t.Derived .. " worked out") or "") .. ")")
		Con.Event("info", "Auto join learned " .. t.Label)
	end
	return true
end
--// Play Group, step by step
AJ.STAGES = {
	{ Key = "open", Say = "press PLAY GROUP" },
	{ Key = "tab", Say = "pick the %s tab" },
	{ Key = "change", Say = "press Change mode" },
	{ Key = "mode", Say = "pick %s" },
	{ Key = "start", Say = "press Start Game" },
}
function AJ.StageSay(st, label)
	local spec
	for _, s in ipairs(AJ.STAGES) do if s.Key == st.Key then spec = s end end
	if not spec then return tostring(st.Key) end
	if st.Key == "tab" then return string.format(spec.Say, string.upper(AJ.WayOf(label))) end
	if st.Key == "mode" then return string.format(spec.Say, AJ.ModeOf(label)) end
	return spec.Say
end
function AJ.Short(text)
	text = tostring(text or "")
	local first = string.match(text, "^([^·]+)") or text
	first = string.gsub(first, "^%s*(.-)%s*$", "%1")
	if #first > 24 then first = string.sub(first, 1, 22) .. ".." end
	return first ~= "" and first or "a button"
end
-- the text on a button and inside it: "Easy · Map Voting"
function AJ.TextOf(b)
	local out = {}
	local function add(v)
		local s = string.gsub(tostring(v or ""), "<[^>]+>", "")
		s = string.gsub(s, "^%s*(.-)%s*$", "%1")
		if s ~= "" and #out < 6 and not table.find(out, s) then table.insert(out, s) end
	end
	if b:IsA("TextButton") or b:IsA("TextLabel") then add(b.Text) end
	for _, d in ipairs(b:GetDescendants()) do
		if #out >= 6 then break end
		if d:IsA("TextLabel") or d:IsA("TextButton") then add(d.Text) end
	end
	return table.concat(out, " · ")
end
-- 2: one piece of the text is the word ("PARTY", "Elite · Map Voting"), 1: the word is in it, 0: no
function AJ.TextScore(text, want)
	want = string.lower(tostring(want or ""))
	if want == "" then return 0 end
	for seg in string.gmatch(tostring(text), "[^·]+") do
		if string.lower((string.gsub(seg, "^%s*(.-)%s*$", "%1"))) == want then return 2 end
	end
	local _, hit = AJ.SwapStr(tostring(text), want, want, false)
	return hit and 1 or 0
end
-- where a button is, from PlayerGui down, and what it says
function AJ.ButtonId(b)
	local pg = LP:FindFirstChildOfClass("PlayerGui")
	local names, cur = {}, b
	while cur and cur ~= pg and cur ~= game do
		table.insert(names, 1, cur.Name)
		cur = cur.Parent
	end
	if not pg or cur ~= pg then return nil end
	return { Path = names, Text = AJ.TextOf(b) }
end
-- the game's button under the mouse (never Eleven's own window: that's not in PlayerGui)
function AJ.ButtonAt(pos)
	local pg = LP:FindFirstChildOfClass("PlayerGui")
	if not pg then return nil end
	local ok, list = pcall(function() return pg:GetGuiObjectsAtPosition(pos.X, pos.Y) end)
	if not ok or type(list) ~= "table" then return nil end
	for _, o in ipairs(list) do
		local cur = o
		while cur and cur ~= pg do
			if cur:IsA("GuiButton") then return cur end
			cur = cur.Parent
		end
	end
	return nil
end
-- find a taught button again. want: the text it must have (the tab or mode being joined) - then it may be a
-- different button next to the taught one (the Party tab beside Matchmaking, the Elite row below Easy).
function AJ.FindButton(id, want)
	local pg = LP:FindFirstChildOfClass("PlayerGui")
	if not (pg and type(id) == "table" and type(id.Path) == "table" and #id.Path > 0) then return nil end
	local names = id.Path
	local level = { pg }
	for i = 1, #names - 1 do
		local nxt = {}
		for _, inst in ipairs(level) do
			for _, c in ipairs(inst:GetChildren()) do if c.Name == names[i] then table.insert(nxt, c) end end
		end
		level = nxt
		if #level == 0 then break end
	end
	local same = {}
	for _, parent in ipairs(level) do
		for _, c in ipairs(parent:GetChildren()) do
			if c.Name == names[#names] and c:IsA("GuiButton") then table.insert(same, c) end
		end
	end
	local function best(list)
		local top, topScore = nil, 0
		for _, b in ipairs(list) do
			local sc = AJ.TextScore(AJ.TextOf(b), want)
			if sc > topScore then top, topScore = b, sc end
			if sc == 2 then break end
		end
		return top
	end
	if want then
		local b = best(same)
		if b then return b end
		for _, parent in ipairs(level) do
			for _, root in ipairs({ parent, parent.Parent }) do
				if root and root ~= pg.Parent and root ~= game then
					local list = {}
					for _, d in ipairs(root:GetDescendants()) do if d:IsA("GuiButton") then table.insert(list, d) end end
					b = best(list)
					if b then return b end
				end
			end
		end
		return nil   -- never guess: the wrong tab or mode is worse than none
	end
	if #same == 1 then return same[1] end
	for _, b in ipairs(same) do if AJ.TextOf(b) == id.Text then return b end end
	if same[1] then return same[1] end
	-- the menu was rebuilt under other names: the same text anywhere
	if type(id.Text) == "string" and id.Text ~= "" then
		local n = 0
		for _, d in ipairs(pg:GetDescendants()) do
			n += 1
			if n > 20000 then break end
			if d:IsA("GuiButton") and AJ.TextOf(d) == id.Text then return d end
		end
	end
	return nil
end
-- press a game button: its own click handlers, or a real click where it is on screen
function AJ.Press(b)
	local fired = 0
	local function fire(sig)
		local ok, conns = pcall(getconnections, b[sig])
		if not ok or type(conns) ~= "table" then return end
		for _, c in ipairs(conns) do
			local okF = pcall(function()
				if type(c.Fire) == "function" then c:Fire()
				elseif type(c.Function) == "function" then task.spawn(c.Function) end
			end)
			if okF then fired += 1 end
		end
	end
	if typeof(getconnections) == "function" then
		fire("Activated")
		fire("MouseButton1Click")
		if fired == 0 then fire("MouseButton1Down") fire("MouseButton1Up") end
	end
	if fired == 0 and typeof(firesignal) == "function" then
		if pcall(firesignal, b.MouseButton1Click) then fired += 1 end
		pcall(firesignal, b.Activated)
	end
	if fired == 0 then
		local ok = pcall(function()
			local vim = game:GetService("VirtualInputManager")
			local p, sz = b.AbsolutePosition, b.AbsoluteSize
			local inset = S.GuiService:GetGuiInset()
			local x, y = p.X + sz.X / 2, p.Y + sz.Y / 2 + inset.Y
			vim:SendMouseButtonEvent(x, y, 0, true, game, 1)
			task.wait(0.05)
			vim:SendMouseButtonEvent(x, y, 0, false, game, 1)
		end)
		if ok then fired += 1 end
	end
	if fired > 0 then Perf.Sent() end
	return fired > 0
end
-- a click while teaching (from UserInputService)
function AJ.OnClick(pos)
	local t = AJ.Teaching
	if not (t and t.Guided) then return end
	if App.OverEleven and App.OverEleven(pos) then return end
	local b = AJ.ButtonAt(pos)
	if b then AJ.TeachClick(b) end
end
function AJ.TeachClick(b)
	local t = AJ.Teaching
	if not (t and t.Guided) or t.Cur > #t.Stages then return false end
	local now = os.clock()
	if t.LastBtn == b and now - (t.LastClick or 0) < 0.5 then return false end   -- a double click
	local id = AJ.ButtonId(b)
	if not id then return false end
	t.LastBtn, t.LastClick, t.LastAct = b, now, now
	-- a button that acts on mouse down sends its call a moment before Eleven sees the click: it's this step's
	local from = t.Cur > 1 and t.Stages[t.Cur - 1].Calls or t.Pre
	local st = t.Stages[t.Cur]
	for i = #from, 1, -1 do
		if from[i].T >= now - 0.15 then table.insert(st.Calls, 1, table.remove(from, i)) end
	end
	st.Button, st.Done = id, true
	Con.Log("INFO", "auto join: step " .. t.Cur .. " is " .. AJ.Short(id.Text) .. " (" .. table.concat(id.Path, ".") .. ")")
	t.Cur += 1
	if t.Cur > #t.Stages then t.FinishAt = now + 1.5 end   -- Start Game's call comes right after the press
	AJ.SaveGuided(t)   -- now: a party can teleport any moment
	AJ.Rev = (AJ.Rev or 0) + 1
	return true
end
function AJ.SkipStage()
	local t = AJ.Teaching
	if not (t and t.Guided) or t.Cur > #t.Stages then return false end
	t.Stages[t.Cur].Done, t.Stages[t.Cur].Skipped = true, true
	t.Cur += 1
	t.LastAct = os.clock()
	if t.Cur > #t.Stages then t.FinishAt = os.clock() + 1.5 end
	AJ.Rev = (AJ.Rev or 0) + 1
	return true
end
-- a step's calls without noise (remotes the game calls all the time) or double presses
function AJ.CleanCalls(t, list)
	local count = {}
	for _, c in ipairs(t.Calls) do count[c.Remote] = (count[c.Remote] or 0) + 1 end
	local out, lastKey = {}, nil
	for _, c in ipairs(list) do
		if count[c.Remote] <= 8 then
			local key = AJ.Key(c)
			if key ~= lastKey then table.insert(out, c) lastKey = key end
		end
	end
	return out
end
function AJ.SaveGuidedEntry(label, stages, swaps, extra)
	local refs, gi, out, prevT = {}, 0, {}, nil
	for i, st in ipairs(stages) do
		local calls = {}
		for _, c in ipairs(st.Calls) do
			gi += 1
			local args = c.Args
			if swaps then
				local copy = { n = args.n }
				for k = 1, args.n do copy[k] = (AJ.SwapDeep(args[k], swaps)) end
				args = copy
			end
			local enc = AJ.EncArgs(args, refs)
			if not enc then return false end
			local gap = prevT and math.clamp(c.T - prevT, 0.3, 2) or 0
			prevT = c.T
			table.insert(calls, { Remote = c.Remote:GetFullName(), Method = c.Method, N = args.n, Args = enc, Gap = math.floor(gap * 10 + 0.5) / 10 })
			if c.Res then AJ.RefsFrom(c.Res, gi, refs) end
		end
		out[i] = { Key = st.Key, Button = st.Button, Calls = calls, Skipped = st.Skipped or nil }
	end
	local mine = AJ.Mine()
	local e = { Guided = true, Stages = out, At = os.date("%Y-%m-%d %H:%M"), Way = AJ.WayOf(label) }
	for k, v in pairs(extra or {}) do e[k] = v end
	mine[label] = e
	Cfg.JoinCalls = mine
	return true
end
-- the other modes and the other tab, from one teach. The buttons are found by their text when joining; the calls
-- are swapped when they name the mode / tab. When no call names it, a derived join presses buttons only (sending
-- the taught calls would pick the taught mode).
function AJ.DeriveGuided(label, stages)
	local flat = {}
	for _, st in ipairs(stages) do for _, c in ipairs(st.Calls) do table.insert(flat, c) end end
	local way, mode = AJ.WayOf(label), AJ.ModeOf(label)
	local other = way == "Matchmaking" and "Party" or "Matchmaking"
	local modeHit = AJ.Hits(flat, mode, table.find(AJ.DIFFS, mode) == nil)
	local wayHit = AJ.Hits(flat, way, true)
	local mine, built, n = AJ.Mine(), AJ.Built, 0
	local function try(newWay, newMode)
		local newLabel = newWay .. " · " .. newMode
		if newLabel == label then return end
		local m, b = mine[newLabel], built[newLabel]
		if (m and not m.From) or (b and not b.From) then return end   -- taught by hand or built in: keep it
		local swaps, sure = {}, true
		if newWay ~= way then
			if wayHit then table.insert(swaps, { way, newWay, true }) else sure = false end
		end
		if newMode ~= mode then
			if modeHit and table.find(AJ.DIFFS, mode) and table.find(AJ.DIFFS, newMode) then table.insert(swaps, { mode, newMode }) else sure = false end
		end
		local extra = { From = label }
		if not sure then extra.ButtonsOnly = true end
		if AJ.SaveGuidedEntry(newLabel, stages, #swaps > 0 and swaps or nil, extra) then n += 1 end
	end
	for _, w in ipairs({ way, other }) do
		for _, m in ipairs(AJ.MODES) do try(w, m) end
		if not table.find(AJ.MODES, mode) then try(w, mode) end
	end
	return n
end
function AJ.SaveGuided(t, final)
	local stages, any = {}, false
	for i, st in ipairs(t.Stages) do
		stages[i] = { Key = st.Key, Button = st.Button, Calls = AJ.CleanCalls(t, st.Calls), Skipped = st.Skipped }
		if st.Button or #stages[i].Calls > 0 then any = true end
	end
	if not any then return false end
	if not AJ.SaveGuidedEntry(t.Label, stages, nil, nil) then
		Con.Log("WARN", "auto join: couldn't save " .. t.Label)
		return false
	end
	if final then t.Derived = AJ.DeriveGuided(t.Label, stages) end
	t.Saved = true
	Store.Save()
	pcall(Store.Flush)
	AJ.Rev = (AJ.Rev or 0) + 1
	if final then
		Con.Log("INFO", "auto join: learned " .. t.Label .. " step by step" .. ((t.Derived or 0) > 0 and (" (+" .. t.Derived .. " worked out)") or ""))
		Con.Event("info", "Auto join learned " .. t.Label)
	end
	return true
end
-- joining: press each taught button; if a step's calls don't follow, send them
function AJ.RunGuided(entry, label, run)
	local way, mode = AJ.WayOf(label), AJ.ModeOf(label)
	local ctx, gi = {}, 0
	AJ.Seen = {}
	G.ElevenJoinWatch = true
	for _, st in ipairs(entry.Stages) do
		if AJ.Run ~= run then break end
		local calls = {}
		for _, s in ipairs(type(st.Calls) == "table" and st.Calls or {}) do
			gi += 1
			table.insert(calls, { I = gi, S = s, Remote = AJ.FindRemote(s.Remote) })
		end
		local want = (st.Key == "tab" and way) or (st.Key == "mode" and mode) or nil
		local done = false
		if type(st.Button) == "table" then
			local btn = AJ.FindButton(st.Button, want)
			if not btn then
				Con.Log("WARN", "auto join: couldn't find the button to " .. AJ.StageSay(st, label))
			else
				local t0 = os.clock()
				if AJ.Press(btn) then
					if #calls > 0 then
						local deadline = t0 + 2
						repeat task.wait(0.1) until AJ.SawAny(calls, t0, ctx) or os.clock() > deadline
						done = AJ.SawAny(calls, t0, ctx)
						if not done then Con.Log("INFO", "auto join: pressing " .. AJ.Short(st.Button.Text) .. " didn't send anything - sending it myself") end
					else
						task.wait(0.8)   -- a menu opening
						done = true
					end
				end
			end
		end
		if not done and #calls > 0 and not entry.ButtonsOnly then
			for k, c in ipairs(calls) do
				if k > 1 then task.wait(math.max(0.3, tonumber(c.S.Gap) or 0.3)) end
				if AJ.Run ~= run then break end
				if c.Remote then
					local args = AJ.ArgsOf(c.S, ctx)
					local fn = c.S.Method == "InvokeServer" and c.Remote.InvokeServer or c.Remote.FireServer
					Perf.Sent()
					AR.MarkOwn(c.Remote, args, "join")
					local out = table.pack(pcall(fn, c.Remote, table.unpack(args, 1, args.n)))
					AR.Own = nil
					if out[1] then ctx[c.I] = out[2] else Con.Log("WARN", "auto join: " .. c.Remote.Name .. ": " .. tostring(out[2])) end
				end
			end
			task.wait(0.5)
		end
	end
	G.ElevenJoinWatch = nil
end
-- did the game send one of these calls after t0? (what it got back fills in later calls)
function AJ.SawAny(calls, t0, ctx)
	local any = false
	for _, c in ipairs(calls) do
		local seen = c.Remote and AJ.Seen and AJ.Seen[c.Remote]
		if seen and seen.T >= t0 then
			any = true
			if seen.Res then ctx[c.I] = seen.Res[1] end
		end
	end
	return any
end

-- Done, the teleport, or the time running out: keep what was seen
function AJ.Finish()
	local t = AJ.StopTeach()
	if not t then return false end
	if t.Way == "Solo" then return t.Best ~= nil, t end
	if t.Guided then
		local ok = AJ.SaveGuided(t, true)
		if not ok and t.Snap then Cfg.JoinCalls = next(t.Snap) and t.Snap or false Store.Save() end
		return ok, t
	end
	return AJ.SaveRun(t, true), t
end

function AJ.Forget(label)
	local calls = AJ.Mine()
	calls[label] = nil
	for k, c in pairs(calls) do if type(c) == "table" and c.From == label then calls[k] = nil end end
	Cfg.JoinCalls = next(calls) and calls or false
	Store.Save()
	AJ.Rev = (AJ.Rev or 0) + 1
end
-- one saved value, for people: "Easy", 12, {...}, you
function AJ.Show(e)
	if type(e) ~= "table" then return "nil" end
	if e.t == "ref" then return "<from call " .. tostring(e.s) .. ">" end
	if e.t == "me" or e.t == "myname" then return "you" end
	if e.t == "myid" then return "your UserId" end
	if e.t == "tbl" then return "{...}" end
	local v = AJ.Dec(e)
	local t = typeof(v)
	if t == "string" then return '"' .. v .. '"' end
	if t == "Instance" then return v.Name end
	return tostring(v)
end
-- "Remotes.PlaySolo:InvokeServer("Survival", "Easy")"
function AJ.ShowCall(s)
	local parts = {}
	for i = 1, tonumber(s.N) or 0 do table.insert(parts, AJ.Show(type(s.Args) == "table" and (s.Args[i] or s.Args[tostring(i)]) or nil)) end
	local short = string.match(tostring(s.Remote), "[^%.]+%.[^%.]+$") or tostring(s.Remote)
	return short .. ":" .. tostring(s.Method) .. "(" .. table.concat(parts, ", ") .. ")"
end
function AJ.Describe(label)
	local c = AJ.Calls()[label]
	if type(c) ~= "table" then return "not taught yet" end
	if c.Guided and type(c.Stages) == "table" then
		local bits = {}
		for _, st in ipairs(c.Stages) do
			local b = type(st.Button) == "table" and AJ.Short(st.Button.Text) or nil
			local n = type(st.Calls) == "table" and #st.Calls or 0
			table.insert(bits, (b or (n > 0 and "a call" or "skipped")) .. (b and n > 0 and " (+call)" or ""))
		end
		return table.concat(bits, ", ")
	end
	if type(c.Steps) == "table" then
		local bits = {}
		for _, s in ipairs(c.Steps) do table.insert(bits, AJ.ShowCall(s)) end
		return #c.Steps .. (#c.Steps == 1 and " call: " or " calls: ") .. table.concat(bits, ", ")
	end
	return AJ.ShowCall(c)
end
function AJ.Join(label)
	local steps, why = AJ.Get(label)
	if not steps then return false, why end
	AJ.Sent, AJ.SentLabel = os.clock(), label
	AJ.Tries += 1
	AJ.Why = AJ.WayOf(label) == "Matchmaking" and "looking for players" or "sent - waiting for the teleport"
	local noun = type(steps[1]) == "table" and steps[1].Key and " step" or " call"
	Con.Log("INFO", "auto join: joining " .. label .. " (try " .. AJ.Tries .. ", " .. #steps .. noun .. (#steps == 1 and ")" or "s)"))
	local run = (AJ.Run or 0) + 1
	AJ.Run = run
	local _, entry = AJ.Get(label)
	if entry and entry.Guided then
		task.spawn(function()
			local ok, err = pcall(AJ.RunGuided, entry, label, run)
			G.ElevenJoinWatch = nil
			if not ok then Con.Log("WARN", "auto join: " .. tostring(err)) end
		end)
		return true
	end
	task.spawn(function()
		local res = {}
		for i, s in ipairs(steps) do
			if i > 1 then
				task.wait(s.Gap > 0 and s.Gap or 0.3)
				if AJ.Run ~= run then return end   -- cancelled, or a newer try took over
			end
			local args = AJ.ArgsOf(s, res)
			local fn = s.Method == "InvokeServer" and s.Remote.InvokeServer or s.Remote.FireServer
			Perf.Sent()
			AR.MarkOwn(s.Remote, args, "join")
			local out = table.pack(pcall(fn, s.Remote, table.unpack(args, 1, args.n)))
			AR.Own = nil
			if out[1] then res[i] = out[2] else Con.Log("WARN", "auto join: call " .. i .. " (" .. s.Remote.Name .. "): " .. tostring(out[2])) end
		end
	end)
	return true
end
function AJ.Reset()
	AJ.CountFrom, AJ.Sent, AJ.Tries, AJ.Cancelled, AJ.StopWhy = os.clock(), nil, 0, false, nil
end
function AJ.Cancel()
	AJ.Cancelled, AJ.StopWhy = true, nil
	AJ.Run = (AJ.Run or 0) + 1   -- a run that's still sending its calls stops
	AJ.Why = "cancelled"
end
function AJ.OnTeleport(state)
	local n = typeof(state) == "EnumItem" and state.Name or tostring(state)
	if n == "Started" or n == "WaitingForServer" or n == "InProgress" then
		AJ.Teleporting = true
		local t = AJ.Teaching
		if t then
			if t.Guided or t.Way ~= "Solo" then
				local ok = AJ.Finish()
				Con.Log("INFO", "auto join: teleporting while teaching " .. t.Label .. (ok and (" - saved " .. tostring(t.Steps) .. " calls") or " - nothing looked like a join"))
			else
				pcall(Store.Flush)
				Con.Log("INFO", "auto join: teleporting while teaching " .. t.Label .. (t.Best and (" - saved " .. t.Best.Remote.Name) or " - nothing looked like a join call"))
			end
		end
	elseif n == "Failed" then
		AJ.Teleporting = false
	end
end
-- "m:ss"
function AJ.Clock(s)
	s = math.max(0, math.ceil(s))
	return string.format("%d:%02d", s // 60, s % 60)
end
-- twice a second in the lobby
function AJ.Step()
	local now = os.clock()
	local t = AJ.Teaching
	if t and t.Guided then
		local left = math.ceil(120 - (now - t.LastAct))
		if t.FinishAt and now >= t.FinishAt then
			local ok = AJ.Finish()
			App.Flash(ok and ("Learned " .. t.Label .. ". Press Join now to try it.") or "Didn't get anything to save. Press Teach and try again.", ok and T.Good or T.Warn)
			AJ.Rev = (AJ.Rev or 0) + 1
			pcall(App.TeachDone)
		elseif left <= 0 then
			AJ.AbortTeach()
			App.Flash("Teaching stopped: nothing pressed for two minutes. Press Teach to start again.", T.Warn)
			pcall(App.TeachDone)
		elseif t.Cur <= #t.Stages then
			AJ.Why = "step " .. t.Cur .. " of " .. #t.Stages .. ": " .. AJ.StageSay(t.Stages[t.Cur], t.Label) .. " (" .. left .. "s)"
		else
			AJ.Why = "got it - saving..."
		end
		return
	end
	if t then
		local left = math.ceil((AJ.TEACH[t.Way] or 60) - (now - t.Started))
		if left <= 0 then
			local ok = AJ.Finish()
			if ok then
				App.Flash("Learned " .. t.Label .. ". Press Join now to use it.", T.Good)
			else
				App.Flash("Didn't see anything that starts a match. Press Teach and try again.", T.Warn)
			end
			AJ.Rev = (AJ.Rev or 0) + 1
		elseif t.Way == "Solo" then
			AJ.Why = t.Best and ("learned " .. t.Label .. " - waiting for the teleport (" .. left .. "s)") or ("watching - do it now in the game's menus (" .. left .. "s left)")
		elseif t.Saved then
			AJ.Why = "got " .. t.Steps .. (t.Steps == 1 and " call" or " calls") .. " - press Done once you've pressed Start Game (" .. left .. "s)"
		else
			AJ.Why = "watching - Play Group, " .. t.Way .. ", Change mode, " .. AJ.ModeOf(t.Label) .. ", Start Game (" .. left .. "s left)"
		end
		return
	end
	if AJ.Teleporting then AJ.Why = "teleporting..." return end
	local label = Cfg.JoinPick
	local way = AJ.WayOf(label)
	local wait = AJ.WAIT[way] or 30
	if AJ.Sent and not AJ.Cancelled then
		local left = wait - (now - AJ.Sent)
		if left > 0 or not Cfg.AutoJoin then
			local what = way == "Matchmaking" and "looking for players" or "sent - waiting for the teleport"
			AJ.Why = what .. (Cfg.AutoJoin and left > 0 and (" (try " .. AJ.Tries .. " of 3, next in " .. AJ.Clock(left) .. ")") or "")
			if not Cfg.AutoJoin then return end
		end
	end
	if not Cfg.AutoJoin then AJ.Why = "off" return end
	local ok, why = AJ.Get(label)
	if not ok then AJ.Why = label .. ": " .. tostring(why) return end
	if AJ.Cancelled then AJ.Why = AJ.StopWhy or "cancelled - press Join now, or switch auto join off and on" return end
	AJ.CountFrom = AJ.CountFrom or now
	if AJ.Sent == nil then
		local left = (tonumber(Cfg.JoinDelay) or 10) - (now - AJ.CountFrom)
		if left > 0 then AJ.Why = "joining " .. label .. " in " .. math.ceil(left) .. "s" return end
		AJ.Join(label)
	elseif now - AJ.Sent > wait then
		if AJ.Tries >= 3 then
			AJ.Cancelled = true
			AJ.StopWhy = "stopped - the game didn't teleport after 3 tries"
			AJ.Why = AJ.StopWhy
			Con.Event("warn", "Auto join stopped: the game didn't teleport after 3 tries. Teach it again?")
			App.Flash("Auto join stopped: the game didn't teleport after 3 tries. Try teaching it again.", T.Warn)
			return
		end
		AJ.Join(label)
	end
end

--// sharing what you taught: a code, and codes built into Eleven
function AJ.CheckCall(s)
	if type(s) ~= "table" or type(s.Remote) ~= "string" or #s.Remote > 300 then return false end
	if s.Method ~= "FireServer" and s.Method ~= "InvokeServer" then return false end
	local n = tonumber(s.N)
	return n ~= nil and n >= 0 and n <= 20 and type(s.Args) == "table"
end
function AJ.CheckButton(b)
	if b == nil then return true end
	if type(b) ~= "table" or type(b.Path) ~= "table" or #b.Path == 0 or #b.Path > 40 then return false end
	for _, n in ipairs(b.Path) do if type(n) ~= "string" or #n > 100 then return false end end
	return b.Text == nil or (type(b.Text) == "string" and #b.Text <= 400)
end
function AJ.CheckEntry(e)
	if type(e) ~= "table" then return false end
	if e.Guided then
		if type(e.Stages) ~= "table" or #e.Stages == 0 or #e.Stages > 10 then return false end
		for _, st in ipairs(e.Stages) do
			if type(st) ~= "table" or type(st.Key) ~= "string" or not AJ.CheckButton(st.Button) then return false end
			if st.Calls ~= nil then
				if type(st.Calls) ~= "table" or #st.Calls > 20 then return false end
				for _, c in ipairs(st.Calls) do if not AJ.CheckCall(c) then return false end end
			end
		end
		return true
	end
	if e.Steps ~= nil then
		if type(e.Steps) ~= "table" or #e.Steps == 0 or #e.Steps > 20 then return false end
		for _, s in ipairs(e.Steps) do if not AJ.CheckCall(s) then return false end end
		return true
	end
	return AJ.CheckCall(e)
end
function AJ.Export()
	local mine = {}
	for k, v in pairs(AJ.Mine()) do if type(v) == "table" then mine[k] = v end end
	if not next(mine) then return nil, "nothing taught yet" end
	local ok, json = pcall(function() return S.HttpService:JSONEncode({ v = 1, c = mine }) end)
	if not ok then return nil, "couldn't make the code" end
	return AJ.PREFIX .. SR.B64(json)
end
-- a code -> { label = entry }, count; or nil + why
function AJ.Decode(code)
	code = tostring(code or "")
	local at = string.find(code, AJ.PREFIX, 1, true)
	if not at then return nil, "that isn't an auto join code (they start with " .. AJ.PREFIX .. ")" end
	local raw = SR.UnB64(string.sub(code, at + #AJ.PREFIX))
	if not raw then return nil, "the code is damaged (was all of it copied?)" end
	local ok, data = pcall(function() return S.HttpService:JSONDecode(raw) end)
	if not ok or type(data) ~= "table" then return nil, "the code is damaged (was all of it copied?)" end
	if data.v ~= 1 then return nil, "this code is from a newer Eleven - update Eleven first" end
	if type(data.c) ~= "table" then return nil, "the code has nothing in it" end
	local out, n = {}, 0
	for label, e in pairs(data.c) do
		if type(label) ~= "string" or #label > 80 or not AJ.CheckEntry(e) then
			return nil, '"' .. tostring(label) .. '" in the code is damaged'
		end
		out[label], n = e, n + 1
	end
	if n == 0 then return nil, "the code has nothing in it" end
	return out, n
end
function AJ.Import(code)
	local got, n = AJ.Decode(code)
	if not got then return false, n end
	local mine = AJ.Mine()
	for label, e in pairs(got) do e.Built = nil mine[label] = e end
	Cfg.JoinCalls = mine
	Store.Save()
	AJ.Rev = (AJ.Rev or 0) + 1
	return true, n
end
function AJ.LoadBuiltIn()
	AJ.Built = {}
	for _, code in ipairs(AJ.BUILTIN) do
		local got = AJ.Decode(code)
		if got then for label, e in pairs(got) do e.Built = true AJ.Built[label] = e end end
	end
end
pcall(AJ.LoadBuiltIn)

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
				-- adopt the exact placement (name / spot / rotation) of your recent PlaceTower call for this
				-- tower: the nearest one of the same type (a call for a neighbouring tower never counts)
				local bi, bd
				if pos then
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
			-- a replacement keeps the old tower's target and stays claimed even after an upgrade swapped its model
			local tg = k.Hash ~= nil and AR.Targets[tostring(k.Hash)]
			if tg then
				k.Target, k.THist = k.Target or tg.Target, k.THist or tg.THist
				AR.Ours[e.M] = true
			end
			k.Pos = pos or k.Pos
			k.PlacePos = k.PlacePos or AR.Ground(e.M)
			k.PlaceName = k.PlaceName or e.Name
			if e.Level then k.Level = e.Level end
			local okH, hp, max = pcall(Hash.Health, e.Obj, e.M)
			if okH and hp then k.Hp, k.Max = hp, max end
			if type(e.Obj) == "table" then
				k.Obj = e.Obj
				-- TDX keeps a dead tower around (IsAlive = false) while it plays its death, or while it waits to rebuild
				local okA, alive = pcall(rawget, e.Obj, "IsAlive")
				if okA and alive == false then
					k.DeadAt = k.DeadAt or now
					local okR, rb = pcall(rawget, e.Obj, "CanRebuild")
					k.Rebuilds = okR and rb == true
				elseif okA and alive == true then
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
	if next(current) == nil and #gone + AR.Count(AR.Limbo) >= 3 then
		-- every tower you have vanished at once. Ones the game showed dying are still replaced;
		-- if none of them died, the match ended (or you left) and nothing is replaced
		local died = {}
		for _, k in ipairs(gone) do if k.DeadAt then table.insert(died, k) end end
		if #died == 0 then
			table.clear(AR.Limbo)
			AR.Queue = {}
			Con.Log("INFO", "all " .. #gone .. " of your towers vanished at once without dying (match end?) - not replacing")
			return
		end
		gone = died
	end
	for _, k in ipairs(gone) do
		k.Gone = k.Left or now   -- when it left the list, so a sell just before still matches
		k.Before = k.Before or current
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
	if not Live.Alive or not k.Pos then return end
	-- 1) sold by you? (replaced anyway only when "Replace towers I sell" is on)
	local sold = k.Hash ~= nil and AR.Sold[tostring(k.Hash)]
	-- a tower the game showed as dead wasn't sold, even if you sold something else around then
	local wasSold = (sold and math.abs(sold - k.Gone) < 5) or (k.DeadAt == nil and math.abs(AR.LastSell - k.Gone) < 3)
	if wasSold then
		AR.Stats.Sold += 1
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
	-- a replacement that dies again keeps the old tower's full target, not the level it had climbed back to
	local hist = k.THist or (k.Hash ~= nil and AR.Hist[tostring(k.Hash)]) or nil
	table.insert(AR.Queue, {
		Name = k.Name, PlaceName = k.PlaceName, Pos = spot, Raw = k.Raw, Rot = k.Rot,
		Since = os.clock(), Next = 0, Tries = 0, Before = k.Before or AR.Snapshot(), Old = k.M, OldHash = k.Hash,
		Levels = AR.MaxLevels(AR.ParseLevel(k.Level), k.Target), Hist = hist and table.clone(hist) or nil,
	})
	Con.Log("PLACE", k.Name .. " " .. how .. " - queued for replacement")
	Con.Event(wasSold and "sold" or "died", k.Name .. " " .. how .. "  ·  replacing it")
	App.Flash(k.Name .. " " .. how .. " - replacing it", T.Yellow)
end
function AR.NewNear(pos, before, radius, name)
	local best, bd
	for _, e in ipairs(Reg.List) do
		if e.Mine and not (before and before[e.M]) and not AR.Ours[e.M] and not AR.Gone[e.M]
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
	k.Target, k.THist = q.Levels, q.Hist
	if e.Hash ~= nil then AR.Targets[tostring(e.Hash)] = { Target = q.Levels, THist = q.Hist } end
	if q.OldHash ~= nil and e.Hash ~= nil then pcall(SR.Remap, q.OldHash, e.Hash) end
	AR.Stats.Replaced += 1
	Con.Log("HASH", "replaced " .. q.Name .. (how and (" (" .. how .. ")") or ""))
	Con.Event("replaced", "Replaced " .. q.Name)
	App.Flash("Replaced " .. q.Name, T.Green)
	-- an entry you cleared from the waiting list while it was being placed keeps its tower, without spending more
	if not q.Cancelled then AR.Reupgrade(q, e) end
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
	for _, e in ipairs(Reg.List) do if e.Mine then set[e.M] = true end end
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
-- TDX's own placement call, PlaceTower:InvokeServer(os.clock(), towerName, position, rotation). Only replay falls
-- back on it, when no placement has been seen yet (auto-replace waits to learn the real one from you)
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
	local tpl = AR.Tpl or (q.For == "replay" and AR.DefaultTpl()) or nil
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
			for _, ab in ipairs(g.Items) do
				if not fired and not AB.Busy[ab] and AB.Ready(ab) then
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
		local enc = AJ.EncArgs(best.Args)
		if enc then
			local tpl = {
				V = 1, Kind = t.Kind, Remote = best.Remote:GetFullName(), Method = best.Method, N = best.Args.n, Args = enc,
				Hash = bestInfo.Hash, HashType = bestInfo.HashType, Pos = bestInfo.Pos, PosType = bestInfo.PosType,
				Enemy = bestInfo.Enemy, EnemyType = bestInfo.EnemyType, Target = bestInfo.Target, Time = bestInfo.Time, Clock = bestInfo.Clock, At = os.time(),
			}
			local spot = bestInfo.Pos and AA.PosOf(AA.GetAt(best.Args, bestInfo.Pos))
			if spot then tpl.Spot = { spot.X, spot.Y, spot.Z } end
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
		if cd > (t.Prev[i] or 0) + 0.5 and not t.Used then t.Used = os.clock() end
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
	local range = AA.NumIn(ab, AA.RANGE_KEYS) or (owner and AA.NumIn(owner.Obj, AA.RANGE_KEYS))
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
			return AA.OnPath(g.Aim, sum / n), best
		end
	end
	return AA.OnPath(g.Aim, best.Pos), best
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
	local remote = AJ.FindRemote(tpl.Remote)
	if not remote then return false, "the game's " .. tostring(tpl.Remote) .. " isn't there" end
	local args = AJ.ArgsOf(tpl)
	if tpl.Hash then AA.SetAt(args, tpl.Hash, tpl.HashType == "model" and owner.M or owner.Hash) end
	if tpl.Pos and typeof(pos) == "Vector3" then
		local val = pos
		if tpl.PosType == "CFrame" then
			local old = AA.GetAt(args, tpl.Pos)
			local okR, cf = pcall(function() return CFrame.new(pos) * old.Rotation end)
			val = okR and cf or CFrame.new(pos)
		end
		AA.SetAt(args, tpl.Pos, val)
	end
	if tpl.Enemy and type(enemy) == "table" then AA.SetAt(args, tpl.Enemy, tpl.EnemyType == "model" and enemy.Model or enemy.Id) end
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
	if tpl.Method == "InvokeServer" and res[2] == false then return false, "the game said no" end
	AA.LastArgs = args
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
		if owner and not AB.Busy[ab] and AB.Ready(ab) then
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
					local ok, why = AA.Fire(tpl, owner, ab, pos, extra)
					task.wait(1.5)
					if ok and (AB.Cooldown(ab) > 0 or not AB.Ready(ab)) then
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
							App.Flash("Stopped aiming " .. g.Name .. ": " .. AA.LastErr .. ". Teach it again on the Abilities page.", T.Warn)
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
-- true for anything inside Eleven's own windows (so a "Wave 37" or "$12.5k" Eleven shows is never read back as the game's)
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
App.Root = U.New("ScreenGui", { Name = "Eleven", ResetOnSpawn = false, IgnoreGuiInset = true, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 60 })
App.ToastGui = U.New("ScreenGui", { Name = "ElevenToasts", ResetOnSpawn = false, IgnoreGuiInset = true, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 62 })
App.Hud = U.New("ScreenGui", { Name = "ElevenHud", ResetOnSpawn = false, IgnoreGuiInset = true, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 59 })
App.GuideGui = U.New("ScreenGui", { Name = "ElevenGuide", ResetOnSpawn = false, IgnoreGuiInset = true, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 61 })
-- edit layout: the toolbar and the snap lines, above everything else
App.EditGui = U.New("ScreenGui", { Name = "ElevenEdit", ResetOnSpawn = false, IgnoreGuiInset = true, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 63, Enabled = false })
App.World = U.New("Folder", { Name = "ElevenWorld" })
App.Guis = { App.Root, App.ToastGui, App.Hud, App.GuideGui, App.EditGui }
App.Tags, App.Lights, App.LightSeen, App.Rows, App.Pages, App.Nav = {}, {}, {}, {}, {}, {}
App.Visible, App.Mode, App.Frame, App.Query = true, nil, 0, ""
App.SIZES = { { 920, 580 }, { 1140, 700 } }
App.SIDE, App.INSP, App.BAR = 224, 292, 32
App.Data = {}   -- what the game shows right now: Wave, Cash, Hp, Max (refreshed twice a second)

--// ----------------------------------------------------------
--// COMPONENTS (themed)
--// ----------------------------------------------------------
function U.Card(parent, order, props)
	props = props or {}
	props.Parent = parent
	props.LayoutOrder = order
	props.BackgroundColor3 = T.Card
	props.BackgroundTransparency = props.BackgroundTransparency or 0
	props.Size = props.Size or UDim2.new(1, 0, 0, 0)
	if props.AutomaticSize == nil and props.Size.Y.Offset == 0 and props.Size.Y.Scale == 0 then props.AutomaticSize = Enum.AutomaticSize.Y end
	local c = U.Frame(props)
	U.Corner(12).Parent = c
	U.Stroke(0.93).Parent = c
	return c
end
-- a card with a padded vertical stack inside
function U.Panel(parent, order, gap, pad)
	local c = U.Card(parent, order)
	U.Pad(pad or 16).Parent = c
	U.List(Enum.FillDirection.Vertical, gap or 12).Parent = c
	return c
end
function U.Label(parent, text, size, color, font, order, props)
	props = props or {}
	props.Parent = parent
	props.Text = text
	props.TextSize = size or 13
	props.TextColor3 = color or T.Text
	props.Font = font or T.Font
	props.LayoutOrder = order
	props.Size = props.Size or UDim2.new(1, 0, 0, math.ceil((size or 13) * 1.25))
	return U.Text(props)
end
function U.Section(parent, title, order, right)
	local f = U.Frame({ Parent = parent, Size = UDim2.new(1, 0, 0, 18), LayoutOrder = order })
	U.Text({ Parent = f, Text = string.upper(title), Font = T.Bold, TextSize = 11, TextColor3 = T.Muted, Size = UDim2.new(1, -120, 1, 0) })
	local slot
	if right then
		slot = U.Frame({ Parent = f, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 0, 0.5, 0), Size = UDim2.new(0, 260, 0, 26) })
		U.List(Enum.FillDirection.Horizontal, 8, Enum.HorizontalAlignment.Right, Enum.VerticalAlignment.Center).Parent = slot
	end
	return f, slot
end
function U.Divider(parent, order, inset)
	return U.Frame({ Parent = parent, BackgroundColor3 = T.White, BackgroundTransparency = 0.93, Size = UDim2.new(1, -(inset or 0) * 2, 0, 1), Position = UDim2.fromOffset(inset or 0, 0), LayoutOrder = order })
end
function U.Line(parent, vertical, props)
	props = props or {}
	props.Parent = parent
	props.BackgroundColor3 = T.White
	props.BackgroundTransparency = props.BackgroundTransparency or 0.93
	props.Size = props.Size or (vertical and UDim2.new(0, 1, 1, 0) or UDim2.new(1, 0, 0, 1))
	return U.Frame(props)
end
function U.Scroll(parent, props)
	props = props or {}
	props.Parent = parent
	props.BackgroundTransparency = 1
	props.BorderSizePixel = 0
	props.CanvasSize = UDim2.new()
	props.AutomaticCanvasSize = Enum.AutomaticSize.Y
	props.ScrollingDirection = Enum.ScrollingDirection.Y
	props.ScrollBarThickness = 3
	props.ScrollBarImageColor3 = T.Sub
	props.ScrollBarImageTransparency = 0.5
	props.Size = props.Size or UDim2.fromScale(1, 1)
	return U.New("ScrollingFrame", props)
end
-- push button: "primary" (accent), "secondary" (default), "ghost" (no fill) or "danger"
function U.Button(parent, text, kind, cb, width, order)
	kind = kind or "secondary"
	local w = width or (U.TextWidth(text, 13, T.Font) + 28)
	local b = U.Text({
		Class = "TextButton", Parent = parent, Text = text, Font = T.Font, TextSize = 13, TextXAlignment = Enum.TextXAlignment.Center,
		BackgroundTransparency = 0, Size = UDim2.fromOffset(w, 30), LayoutOrder = order, TextTruncate = Enum.TextTruncate.AtEnd,
	})
	U.Corner(8).Parent = b
	local st = U.Stroke(kind == "secondary" and 0.9 or 1)
	st.Parent = b
	local hover = false
	local function paint()
		if kind == "primary" then
			b.BackgroundColor3 = hover and T.AccentHi or T.Accent
			b.BackgroundTransparency = 0
			b.TextColor3 = T.White
		elseif kind == "danger" then
			b.BackgroundColor3 = T.Bad
			b.BackgroundTransparency = hover and 0.72 or 0.86
			b.TextColor3 = T.Bad
		elseif kind == "ghost" then
			b.BackgroundColor3 = T.White
			b.BackgroundTransparency = hover and 0.93 or 1
			b.TextColor3 = hover and T.Text or T.Sub
		else
			b.BackgroundColor3 = hover and T.Hover or T.Raised
			b.BackgroundTransparency = 0
			b.TextColor3 = T.Text
		end
	end
	Theme.Paint(b, paint)
	b.MouseEnter:Connect(function() hover = true paint() end)
	b.MouseLeave:Connect(function() hover = false paint() end)
	b.MouseButton1Down:Connect(function() b.BackgroundTransparency = math.max(0, b.BackgroundTransparency - 0.08) end)
	b.MouseButton1Click:Connect(function() U.Safe("button '" .. text .. "'", cb, b) end)
	return b
end
-- switch; returns a setter
function U.Switch(parent, on, cb, small)
	local W, H = small and 30 or 40, small and 17 or 22
	local K = H - 4
	local sw = U.Text({ Class = "TextButton", Parent = parent, Text = "", BackgroundColor3 = T.Raised, BackgroundTransparency = 0, Size = UDim2.fromOffset(W, H) })
	U.Corner(UDim.new(1, 0)).Parent = sw
	U.Stroke(0.9).Parent = sw
	local knob = U.Frame({ Parent = sw, BackgroundColor3 = T.White, BackgroundTransparency = 0, Size = UDim2.fromOffset(K, K), Position = UDim2.fromOffset(2, 2) })
	U.Corner(UDim.new(1, 0)).Parent = knob
	local state = on and true or false
	local anim = false
	local function paint()
		local t = anim and 0.2 or 0
		U.Tween(sw, t, { BackgroundColor3 = state and T.Accent or T.Raised })
		U.Tween(knob, t, { Position = UDim2.fromOffset(state and (W - K - 2) or 2, 2) })
	end
	Theme.Paint(sw, paint)
	anim = true
	sw.MouseButton1Click:Connect(function()
		state = not state
		paint()
		U.Safe("switch", cb, state)
	end)
	return function(v)
		v = v and true or false
		if v ~= state then state = v paint() end
	end, sw
end
-- segmented control; returns a setter
function U.Segmented(parent, options, value, cb, width, order)
	local seg = U.Frame({ Parent = parent, BackgroundColor3 = T.Raised, BackgroundTransparency = 0, Size = UDim2.fromOffset(width or 180, 30), LayoutOrder = order })
	U.Corner(8).Parent = seg
	U.Pad(3).Parent = seg
	U.Stroke(0.92).Parent = seg
	U.List(Enum.FillDirection.Horizontal, 2).Parent = seg
	local btns = {}
	local function paint()
		for opt, b in pairs(btns) do
			local sel = opt == value
			b.BackgroundTransparency = sel and 0 or 1
			b.TextColor3 = sel and T.Text or T.Sub
			b.Font = sel and T.Bold or T.Font
		end
	end
	for i, opt in ipairs(options) do
		local b = U.Text({
			Class = "TextButton", Parent = seg, Text = opt, Font = T.Font, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Center,
			BackgroundColor3 = T.Hover, Size = UDim2.new(1 / #options, -2 + 2 / #options, 1, 0), LayoutOrder = i,
		})
		U.Corner(6).Parent = b
		b.MouseButton1Click:Connect(function()
			if value == opt then return end
			value = opt
			paint()
			U.Safe("segment", cb, opt)
		end)
		btns[opt] = b
	end
	paint()
	return function(v) value = v paint() end, seg
end
function U.Field(parent, placeholder, width, order)
	local box = U.New("TextBox", {
		Parent = parent, Text = "", PlaceholderText = placeholder, PlaceholderColor3 = T.Muted, Font = T.Regular, TextSize = 13,
		TextColor3 = T.Text, TextXAlignment = Enum.TextXAlignment.Left, ClearTextOnFocus = false, BackgroundColor3 = T.Raised,
		BackgroundTransparency = 0, BorderSizePixel = 0, Size = UDim2.fromOffset(width or 200, 30), ClipsDescendants = true, LayoutOrder = order,
	}, { U.Corner(8), U.Pad(0, 10, 0, 10) })
	local st = U.Stroke(0.9)
	st.Parent = box
	box.Focused:Connect(function() U.Tween(st, 0.15, { Color = T.Accent, Transparency = 0.2 }) end)
	box.FocusLost:Connect(function() U.Tween(st, 0.2, { Color = T.White, Transparency = 0.9 }) end)
	return box
end
-- status chip: coloured dot + text on a tinted pill; returns an object with :Set(text, colour)
function U.Chip(parent, text, color, order)
	local c = U.Frame({ Parent = parent, BackgroundColor3 = color or T.Sub, BackgroundTransparency = 0.86, Size = UDim2.fromOffset(0, 24), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = order })
	U.Corner(UDim.new(1, 0)).Parent = c
	U.Pad(0, 10, 0, 8).Parent = c
	U.List(Enum.FillDirection.Horizontal, 6, nil, Enum.VerticalAlignment.Center).Parent = c
	local dot = U.Frame({ Parent = c, BackgroundColor3 = color or T.Sub, BackgroundTransparency = 0, Size = UDim2.fromOffset(6, 6), LayoutOrder = 1 })
	U.Corner(UDim.new(1, 0)).Parent = dot
	local l = U.Text({ Parent = c, Text = text, Font = T.Font, TextSize = 12, TextColor3 = T.Text, AutomaticSize = Enum.AutomaticSize.X, Size = UDim2.fromOffset(0, 24), LayoutOrder = 2, TextTruncate = Enum.TextTruncate.None })
	local o = { Frame = c, Label = l, Dot = dot }
	function o.Set(_, t, col)
		if l.Text ~= t then l.Text = t end
		col = col or T.Sub
		dot.BackgroundColor3 = col
		c.BackgroundColor3 = col
	end
	return o
end
-- small tinted pill with text only (statuses like "Ready" / "12s")
function U.Pill(parent, text, color, order)
	local l = U.Text({
		Parent = parent, Text = text, Font = T.Bold, TextSize = 11, TextColor3 = color or T.Sub, TextXAlignment = Enum.TextXAlignment.Center,
		BackgroundColor3 = color or T.Sub, BackgroundTransparency = 0.85, AutomaticSize = Enum.AutomaticSize.X, Size = UDim2.fromOffset(0, 20),
		LayoutOrder = order, TextTruncate = Enum.TextTruncate.None,
	})
	U.Corner(UDim.new(1, 0)).Parent = l
	U.Pad(0, 8, 0, 8).Parent = l
	return l
end
function U.SetPill(l, text, color)
	if l.Text ~= text then l.Text = text end
	l.TextColor3 = color
	l.BackgroundColor3 = color
end
function U.Progress(parent, props)
	props = props or {}
	props.Parent = parent
	props.BackgroundColor3 = T.White
	props.BackgroundTransparency = 0.9
	props.Size = props.Size or UDim2.new(1, 0, 0, 4)
	local track = U.Frame(props)
	U.Corner(UDim.new(1, 0)).Parent = track
	local fill = U.Frame({ Parent = track, BackgroundColor3 = T.Accent, BackgroundTransparency = 0, Size = UDim2.fromScale(0, 1) })
	U.Corner(UDim.new(1, 0)).Parent = fill
	return function(frac, color)
		frac = math.clamp(tonumber(frac) or 0, 0, 1)
		fill.Size = UDim2.fromScale(frac, 1)
		fill.Visible = frac > 0
		if color then fill.BackgroundColor3 = color end
	end, track
end
function U.HealthColor(f)
	if f > 0.5 then return T.Good end
	if f > 0.25 then return T.Warn end
	return T.Bad
end
-- a big number tile
function U.Stat(parent, label, order, size)
	local c = U.Card(parent, order, { Size = size or UDim2.new(1, 0, 0, 92), AutomaticSize = Enum.AutomaticSize.None })
	U.Pad(14, 16, 12, 16).Parent = c
	U.Text({ Parent = c, Text = string.upper(label), Font = T.Bold, TextSize = 11, TextColor3 = T.Muted, Size = UDim2.new(1, 0, 0, 14) })
	local v = U.Text({ Parent = c, Text = "–", Font = T.Black, TextSize = 26, TextColor3 = T.Text, Position = UDim2.fromOffset(0, 20), Size = UDim2.new(1, 0, 0, 30) })
	local sub = U.Text({ Parent = c, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Position = UDim2.fromOffset(0, 52), Size = UDim2.new(1, 0, 0, 14) })
	local setBar, bar = U.Progress(c, { Position = UDim2.new(0, 0, 1, -4), Size = UDim2.new(1, 0, 0, 4), Visible = false })
	return { Card = c, Value = v, Sub = sub, SetBar = setBar, Bar = bar }
end
-- key / value row
function U.KV(parent, key, value, order, valueColor)
	local row = U.Frame({ Parent = parent, Size = UDim2.new(1, 0, 0, 26), LayoutOrder = order })
	U.Text({ Parent = row, Text = key, Font = T.Regular, TextSize = 13, TextColor3 = T.Sub, Size = UDim2.new(0.5, -6, 1, 0) })
	return U.Text({
		Parent = row, Text = value or "", Font = T.Font, TextSize = 13, TextColor3 = valueColor or T.Text, RichText = true,
		TextXAlignment = Enum.TextXAlignment.Right, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, 0), Size = UDim2.new(0.5, -6, 1, 0),
	}), row
end
-- a settings row: title + description on the left, a control slot on the right
function U.OptionRow(parent, title, desc, order, slotWidth)
	local row = U.Frame({ Parent = parent, Size = UDim2.new(1, 0, 0, desc and 44 or 32), LayoutOrder = order })
	local sw = slotWidth or 60
	U.Text({ Parent = row, Text = title, Font = T.Font, TextSize = 13, TextColor3 = T.Text, Position = UDim2.fromOffset(0, desc and 4 or 0), Size = UDim2.new(1, -sw - 12, 0, desc and 18 or 32) })
	if desc then
		U.Text({ Parent = row, Text = desc, Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Position = UDim2.fromOffset(0, 23), Size = UDim2.new(1, -sw - 12, 0, 16) })
	end
	local slot = U.Frame({ Parent = row, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 0, 0.5, 0), Size = UDim2.new(0, sw, 0, 30) })
	U.List(Enum.FillDirection.Horizontal, 8, Enum.HorizontalAlignment.Right, Enum.VerticalAlignment.Center).Parent = slot
	return row, slot
end
function U.Empty(parent, title, body, order, height)
	local f = U.Frame({ Parent = parent, Size = UDim2.new(1, 0, 0, height or 96), LayoutOrder = order })
	local ring = U.Frame({ Parent = f, AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 8), Size = UDim2.fromOffset(30, 30), BackgroundColor3 = T.White, BackgroundTransparency = 0.95 })
	U.Corner(UDim.new(1, 0)).Parent = ring
	U.Stroke(0.85, T.Muted, 1.5).Parent = ring
	local dot = U.Frame({ Parent = ring, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(8, 8), BackgroundColor3 = T.Muted, BackgroundTransparency = 0 })
	U.Corner(UDim.new(1, 0)).Parent = dot
	local t = U.Text({ Parent = f, Text = title, Font = T.Bold, TextSize = 13, TextColor3 = T.Text, TextXAlignment = Enum.TextXAlignment.Center, Position = UDim2.fromOffset(0, 46), Size = UDim2.new(1, 0, 0, 18) })
	local b = U.Text({ Parent = f, Text = body or "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Center, Position = UDim2.fromOffset(0, 66), Size = UDim2.new(1, 0, 0, 16) })
	return f, t, b
end
function U.Logo(parent, size, props)
	props = props or {}
	props.Parent = parent
	props.BackgroundColor3 = T.White
	props.BackgroundTransparency = 0
	props.Size = UDim2.fromOffset(size, size)
	local f = U.Frame(props)
	U.Corner(math.floor(size * 0.3)).Parent = f
	local g = U.New("UIGradient", { Rotation = 135, Parent = f })
	Theme.Bind(g, "Color", T.Logo)
	U.Text({ Parent = f, Text = "11", Font = T.Black, TextSize = math.floor(size * 0.46), TextColor3 = T.White, TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.fromScale(1, 1), TextTruncate = Enum.TextTruncate.None })
	return f
end
-- a rounded tile with a hash colour and a short label (towers in tables, loadout cards)
function U.Avatar(parent, text, color, size, props)
	props = props or {}
	props.Parent = parent
	props.BackgroundColor3 = color
	props.BackgroundTransparency = 0.8
	props.Size = UDim2.fromOffset(size, size)
	local f = U.Frame(props)
	U.Corner(math.floor(size * 0.28)).Parent = f
	U.Stroke(0.6, color, 1).Parent = f
	local l = U.Text({ Parent = f, Text = text, Font = T.Black, TextSize = math.floor(size * 0.4), TextColor3 = color:Lerp(T.White, 0.35), TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.fromScale(1, 1), TextTruncate = Enum.TextTruncate.None })
	return f, l
end
function U.Initials(name)
	name = tostring(name or "?")
	local a, b = string.match(name, "^(%w)%w*%s+(%w)")
	if a then return string.upper(a .. b) end
	return string.upper(string.sub(name, 1, 1)) .. string.lower(string.sub(name, 2, 2))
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
			local data = game:HttpGet(App.IMG_BASE .. key .. ".png")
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
-- a tower's picture on its colour tile; the letters until the picture is there (or if there isn't one)
function App.TowerIcon(parent, name, size, props, dim)
	local f, letters = U.Avatar(parent, U.Initials(name), T.NameColor(name), size, props)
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

--// ----------------------------------------------------------
--// ICONS  (drawn from frames, so they look the same on every client)
--// ----------------------------------------------------------
App.ICONS = {}
local function iconPart(box, x, y, w, h, r, ring)
	local f = U.Frame({ Parent = box, BackgroundColor3 = T.Sub, BackgroundTransparency = ring and 1 or 0, Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h) })
	if r then U.Corner(r).Parent = f end
	local st
	if ring then
		st = U.Stroke(0, T.Sub, ring)
		st.Parent = f
	end
	return { F = f, S = st }
end
function App.ICONS.overview(b) return { iconPart(b, 0, 0, 7, 7, 2), iconPart(b, 9, 0, 7, 7, 2), iconPart(b, 0, 9, 7, 7, 2), iconPart(b, 9, 9, 7, 7, 2) } end
function App.ICONS.towers(b) return { iconPart(b, 1, 8, 4, 8, 1), iconPart(b, 6, 2, 4, 14, 1), iconPart(b, 11, 5, 4, 11, 1) } end
function App.ICONS.loadout(b) return { iconPart(b, 0, 1, 3, 3, 1), iconPart(b, 5, 1, 11, 3, 1), iconPart(b, 0, 6.5, 3, 3, 1), iconPart(b, 5, 6.5, 11, 3, 1), iconPart(b, 0, 12, 3, 3, 1), iconPart(b, 5, 12, 11, 3, 1) } end
function App.ICONS.replace(b) return { iconPart(b, 1.5, 1.5, 13, 13, UDim.new(1, 0), 2), iconPart(b, 10, 0, 6, 6, UDim.new(1, 0)) } end
function App.ICONS.abilities(b) return { iconPart(b, 0.5, 0.5, 15, 15, UDim.new(1, 0), 1.5), iconPart(b, 4.5, 4.5, 7, 7, UDim.new(1, 0)) } end
function App.ICONS.upgrades(b) return { iconPart(b, 0.75, 0.75, 14.5, 14.5, 4, 1.5), iconPart(b, 7, 3.5, 2, 9, 1), iconPart(b, 3.5, 7, 9, 2, 1) } end
function App.ICONS.strategy(b) return { iconPart(b, 0, 0.5, 6, 6, UDim.new(1, 0)), iconPart(b, 8.5, 2.5, 7.5, 2, 1), iconPart(b, 0, 9, 16, 2, 1), iconPart(b, 0, 13.5, 11, 2, 1) } end
function App.ICONS.guides(b) return { iconPart(b, 1.5, 0.75, 13, 14.5, 3, 1.5), iconPart(b, 4.5, 4.5, 7, 1.5, 1), iconPart(b, 4.5, 7.5, 7, 1.5, 1), iconPart(b, 4.5, 10.5, 4, 1.5, 1) } end
function App.ICONS.join(b)
	return { iconPart(b, 0.5, 0.5, 15, 15, UDim.new(1, 0), 1.5), iconPart(b, 6, 4.5, 1.5, 7, 0), iconPart(b, 7.5, 5.5, 1.5, 5, 0), iconPart(b, 9, 6.5, 1.5, 3, 0) }
end
function App.ICONS.match(b) return { iconPart(b, 2, 1, 2, 14, 1), iconPart(b, 4, 1, 10, 7, 2) } end
function App.ICONS.players(b) return { iconPart(b, 4.5, 0, 7, 7, UDim.new(1, 0)), iconPart(b, 1.5, 9, 13, 7, 3) } end
function App.ICONS.profiles(b)
	return { iconPart(b, 0.75, 1.75, 14.5, 12.5, 3, 1.5), iconPart(b, 3.5, 4.5, 4, 4, UDim.new(1, 0)), iconPart(b, 2.75, 9.5, 5.5, 2, 1),
		iconPart(b, 9.5, 5, 3.5, 1.5, 1), iconPart(b, 9.5, 8.5, 3.5, 1.5, 1) }
end
function App.ICONS.settings(b)
	return { iconPart(b, 0, 2.5, 16, 2, 1), iconPart(b, 0, 7, 16, 2, 1), iconPart(b, 0, 11.5, 16, 2, 1),
		iconPart(b, 2, 1, 5, 5, UDim.new(1, 0)), iconPart(b, 9, 5.5, 5, 5, UDim.new(1, 0)), iconPart(b, 5, 10, 5, 5, UDim.new(1, 0)) }
end
function App.ICONS.about(b)
	local parts = { iconPart(b, 0.5, 0.5, 15, 15, UDim.new(1, 0), 1.5), iconPart(b, 7, 3.5, 2, 2, 1), iconPart(b, 7, 7, 2, 6, 1) }
	return parts
end
function App.Icon(kind, parent, props)
	props = props or {}
	props.Parent = parent
	props.Size = UDim2.fromOffset(16, 16)
	local box = U.Frame(props)
	local parts = App.ICONS[kind] and App.ICONS[kind](box) or {}
	local function set(c)
		for _, p in ipairs(parts) do
			if p.S then p.S.Color = c else p.F.BackgroundColor3 = c end
		end
	end
	return box, set
end

--// ==========================================================
--// OVERLAY  (widgets on the game screen: the top bar, notifications, the guide, your towers, the next upgrade, the cash goal)
--// Each widget is pinned to the nearest corner or edge, so it stays put on any screen size.
--// Edit layout is the only time they move: drag to move, drag the corner dot to resize, Hide / Show.
--// ==========================================================
local OV = { W = {}, List = {}, Editing = false, MARGIN = 12, SNAP = 10, GAP = 8 }
App.OV = OV
-- where each widget starts. A = the screen point it's pinned to (0, 0.5 or 1 across and down), X / Y = pixels from there
OV.HOME = {
	topbar = { A = { 0.5, 0 }, X = 0, Y = 84 },   -- under TDX's own health and wave at the top of the screen
	toasts = { A = { 1, 0 }, X = -16, Y = 16 },
	guide = { A = { 1, 0.5 }, X = -16, Y = 24 },
	towers = { A = { 0, 0.5 }, X = 16, Y = 0 },
	nextup = { A = { 0, 1 }, X = 16, Y = -16 },
	goal = { A = { 0.5, 0 }, X = 0, Y = 190 },
}
-- which widgets each preset shows
OV.PRESETS = {
	Minimal = { topbar = true, guide = true, toasts = false, towers = false, nextup = false, goal = false },
	Standard = { topbar = true, guide = true, toasts = true, towers = true, nextup = true, goal = true },
	Everything = { topbar = true, guide = true, toasts = true, towers = true, nextup = true, goal = true },
}
OV.PRESET_NAMES = { "Minimal", "Standard", "Everything" }
OV.DEFAULT = "Standard"
OV.SIZES = { Auto = 0, ["90%"] = 0.9, ["100%"] = 1, ["110%"] = 1.1, ["125%"] = 1.25 }
OV.SIZE_NAMES = { "Auto", "90%", "100%", "110%", "125%" }

-- the lobby and matches look different, so each widget has a place in both
function OV.Side() return Live.Lobby and "L" or "M" end
function OV.Data()
	if type(Cfg.Overlay) ~= "table" then Cfg.Overlay = { Preset = OV.DEFAULT } end
	local o = Cfg.Overlay
	if type(o.Preset) ~= "string" or not OV.PRESETS[o.Preset] then o.Preset = OV.DEFAULT end
	for _, side in ipairs({ "M", "L" }) do if type(o[side]) ~= "table" then o[side] = {} end end
	-- 1.12 kept the guide window's spot on its own: carry it over once
	if not o.Moved then
		o.Moved = true
		local gp = Cfg.GuidePos
		if type(gp) == "table" and type(gp[1]) == "number" and type(gp[2]) == "number" and o.M.guide == nil then
			o.M.guide = { A = { 0, 0 }, X = gp[1], Y = gp[2] }
		end
	end
	return o, o[OV.Side()]
end
local function ovNum(v, lo, hi, def)
	v = tonumber(v)
	if not v or v ~= v then return def end
	return math.clamp(v, lo, hi)
end
local function ovPin(v)
	v = tonumber(v)
	if v == 0 or v == 0.5 or v == 1 then return v end
	return nil
end
-- a widget's place, size and state. Anything missing or broken falls back to where its preset puts it
function OV.Rec(id)
	local o, side = OV.Data()
	local home = OV.HOME[id] or { A = { 0, 0 }, X = 16, Y = 16 }
	local r = type(side[id]) == "table" and side[id] or {}
	local a = type(r.A) == "table" and r.A or {}
	local ax, ay = ovPin(a[1]), ovPin(a[2])
	local ok = ax ~= nil and ay ~= nil
	local preset = OV.PRESETS[o.Preset]
	local hidden = preset[id] == false
	if type(r.H) == "boolean" then hidden = r.H end
	return {
		A = ok and { ax, ay } or { home.A[1], home.A[2] },
		X = ok and ovNum(r.X, -4000, 4000, home.X) or home.X,
		Y = ok and ovNum(r.Y, -4000, 4000, home.Y) or home.Y,
		S = ovNum(r.S, 0.75, 1.5, 1),
		H = hidden,
		C = r.C == true,
	}
end
function OV.SetRec(id, r)
	local _, side = OV.Data()
	side[id] = {
		A = { r.A[1], r.A[2] }, X = math.floor(r.X + 0.5), Y = math.floor(r.Y + 0.5), S = math.floor(r.S * 100 + 0.5) / 100,
		H = r.H and true or false, C = r.C and true or nil,
	}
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
-- the screen point nearest to where the widget sits, and how far from it
function OV.PinFor(left, top, size)
	local vp = OV.ViewSize()
	local cx, cy = left + size.X / 2, top + size.Y / 2
	local ax = cx < vp.X / 3 and 0 or (cx > vp.X * 2 / 3 and 1 or 0.5)
	local ay = cy < vp.Y / 3 and 0 or (cy > vp.Y * 2 / 3 and 1 or 0.5)
	return { ax, ay }, left + ax * size.X - ax * vp.X, top + ay * size.Y - ay * vp.Y
end
-- where something really is on the screen, in pixels from the top-left corner. AbsolutePosition doesn't count Roblox's
-- own top bar, so in Eleven's layers (which cover it) it reads 36 to 58 px too high. A dot at each layer's own top-left
-- says by how much, whatever the top bar's height is on this device.
OV.Origins = {}
function OV.Origin(gui)
	if not gui then return Vector2.zero end
	local o = OV.Origins[gui]
	if not o or not o.Parent then
		o = U.Frame({ Name = "Origin", Parent = gui, BackgroundTransparency = 1, Size = UDim2.fromOffset(0, 0), Position = UDim2.fromOffset(0, 0) })
		OV.Origins[gui] = o
	end
	return o.AbsolutePosition
end
function OV.Abs(f, gui)
	gui = gui or f:FindFirstAncestorWhichIsA("LayerCollector")
	return f.AbsolutePosition - OV.Origin(gui)
end
-- where a dragged widget lands: the screen edges (with a margin), the middle, and other widgets' edges pull it in
function OV.Snap(w, pos, size)
	local vp = OV.ViewSize()
	local m, g, gap = OV.MARGIN, OV.SNAP, OV.GAP
	local bx, by
	local function tx(left, line)
		local d = math.abs(left - pos.X)
		if d <= g and (not bx or d < bx.D) then bx = { V = left, D = d, Line = line } end
	end
	local function ty(top, line)
		local d = math.abs(top - pos.Y)
		if d <= g and (not by or d < by.D) then by = { V = top, D = d, Line = line } end
	end
	tx(m) tx(vp.X - m - size.X) tx(vp.X / 2 - size.X / 2, vp.X / 2)
	ty(m) ty(vp.Y - m - size.Y) ty(vp.Y / 2 - size.Y / 2, vp.Y / 2)
	for _, o in ipairs(OV.List) do
		if o ~= w and o.F.Visible then
			local op, os = OV.Abs(o.F, o.Gui), o.F.AbsoluteSize
			tx(op.X) tx(op.X + os.X - size.X) tx(op.X + os.X + gap) tx(op.X - gap - size.X)
			ty(op.Y) ty(op.Y + os.Y - size.Y) ty(op.Y + os.Y + gap) ty(op.Y - gap - size.Y)
		end
	end
	local x = math.clamp(bx and bx.V or pos.X, 0, math.max(0, vp.X - size.X))
	local y = math.clamp(by and by.V or pos.Y, 0, math.max(0, vp.Y - size.Y))
	return x, y, { X = bx and bx.Line, Y = by and by.Line }
end
-- a widget: a holder pinned to the screen with its own size, plus (in edit mode) an outline, a name tag, Hide and a corner dot
function OV.Add(id, name, gui, opts)
	opts = opts or {}
	local f = U.Frame({ Name = "Widget_" .. id, Parent = gui, Size = UDim2.new(), AutomaticSize = Enum.AutomaticSize.XY })
	local sc = U.New("UIScale", { Parent = f })
	local w = { Id = id, Name = name, F = f, Gui = gui, Scale = sc, Shown = opts.Shown or function() return true end, Always = opts.Always, OnRefresh = opts.OnRefresh }
	OV.Origin(gui)
	if opts.Ghost then
		-- what edit mode shows while the widget has nothing to show yet
		local gh = U.Frame({ Name = "Ghost", Parent = f, BackgroundColor3 = T.Card, BackgroundTransparency = 0.12, Size = UDim2.fromOffset(opts.Ghost.X, opts.Ghost.Y), Visible = false })
		U.Corner(14).Parent = gh
		U.Stroke(0.84).Parent = gh
		U.Pad(14, 16, 14, 16).Parent = gh
		U.Text({ Parent = gh, Text = string.upper(name), Font = T.Bold, TextSize = 10, TextColor3 = T.AccentHi, Size = UDim2.new(1, 0, 0, 13) })
		U.Text({ Parent = gh, Text = opts.Hint or "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, TextWrapped = true, TextYAlignment = Enum.TextYAlignment.Top,
			Position = UDim2.fromOffset(0, 19), Size = UDim2.new(1, 0, 1, -19) })
		w.GhostF = gh
	end
	OV.W[id] = w
	table.insert(OV.List, w)
	return w
end
function OV.Apply(w, r)
	r = r or OV.Rec(w.Id)
	w.F.AnchorPoint = Vector2.new(r.A[1], r.A[2])
	w.Scale.Scale = OV.Global() * r.S
	-- keep it on the screen, even if the window got smaller since you placed it
	local vp, sz = OV.ViewSize(), w.F.AbsoluteSize
	local left = r.A[1] * vp.X + r.X - r.A[1] * sz.X
	local top = r.A[2] * vp.Y + r.Y - r.A[2] * sz.Y
	local cl = math.clamp(left, 0, math.max(0, vp.X - sz.X))
	local ct = math.clamp(top, 0, math.max(0, vp.Y - sz.Y))
	w.F.Position = UDim2.new(r.A[1], r.X + (cl - left), r.A[2], r.Y + (ct - top))
end
function OV.Refresh(w)
	if not w then return end
	local r = OV.Rec(w.Id)
	local shown = w.Shown() and true or false
	local on = OV.Editing or (shown and (not r.H or (w.Always and w.Always()) or false))
	if w.F.Visible ~= on then w.F.Visible = on end
	if w.GhostF then w.GhostF.Visible = OV.Editing and not shown end
	-- while the sample shows, the (empty) real thing steps aside
	if w.Body then w.Body.Visible = shown end
	local c = w.Chrome
	if c then
		c.Box.Visible = OV.Editing
		c.Dim.Visible = r.H
		c.Eye.Text = r.H and "Show" or "Hide"
		c.Eye.TextColor3 = r.H and T.White or T.Text
		c.Eye.BackgroundColor3 = r.H and T.Accent or T.Raised
		if not (OV.Drag and OV.Drag.W == w) then c.Tag.Text = r.H and (w.Name .. "  ·  hidden") or w.Name end
		OV.SyncChrome(w)
	end
	if w.OnRefresh then pcall(w.OnRefresh, r) end
end
-- the outline lives in its own layer (never inside the widget, or it would make the widget grow), so it follows the widget around
function OV.SyncChrome(w)
	local c = w and w.Chrome
	if not c or not OV.Editing then return end
	-- both layers start at the screen's top-left, so the widget's spot there is the outline's spot here
	local p, sz = OV.Abs(w.F, w.Gui), w.F.AbsoluteSize
	local pos, size = UDim2.fromOffset(math.floor(p.X + 0.5), math.floor(p.Y + 0.5)), UDim2.fromOffset(math.floor(sz.X + 0.5), math.floor(sz.Y + 0.5))
	if c.Box.Position ~= pos then c.Box.Position = pos end
	if c.Box.Size ~= size then c.Box.Size = size end
	-- the tag and Hide sit above the widget, or under it when it's at the top of the screen
	local below = p.Y < 34
	c.Tag.Position = below and UDim2.new(0, 0, 1, 6) or UDim2.fromOffset(0, -26)
	c.Eye.Position = below and UDim2.new(1, 0, 1, 6) or UDim2.new(1, 0, 0, -26)
	-- the corner dot sits on the corner away from where the widget is pinned, so it follows your mouse as you resize
	local a = w.F.AnchorPoint
	c.Grip.Position = UDim2.fromScale(a.X > 0.75 and 0 or 1, a.Y > 0.75 and 0 or 1)
end
function OV.SyncAll()
	if not OV.Editing then return end
	for _, w in ipairs(OV.List) do OV.SyncChrome(w) end
end
function OV.RefreshAll()
	for _, w in ipairs(OV.List) do
		OV.Apply(w)
		OV.Refresh(w)
	end
end
-- the edit outline for one widget (made the first time you edit the layout)
function OV.Chrome(w)
	if w.Chrome then return w.Chrome end
	local c = {}
	c.Box = U.Text({ Class = "TextButton", Name = "Edit_" .. w.Id, Parent = App.EditGui, Text = "", BackgroundColor3 = T.Accent, BackgroundTransparency = 0.9, Size = UDim2.fromOffset(0, 0), ZIndex = 2, Visible = false })
	Theme.Bind(c.Box, "BackgroundColor3", function() return T.Accent end)
	U.Corner(14).Parent = c.Box
	local st = U.Stroke(0, T.Accent, 2)
	Theme.Bind(st, "Color", function() return T.Accent end)
	st.Parent = c.Box
	c.Dim = U.Frame({ Parent = c.Box, BackgroundColor3 = T.Ink, BackgroundTransparency = 0.3, Size = UDim2.fromScale(1, 1), Visible = false, ZIndex = 1 })
	U.Corner(14).Parent = c.Dim
	c.Tag = U.Text({ Parent = c.Box, Text = w.Name, Font = T.Bold, TextSize = 11, TextColor3 = T.White, BackgroundColor3 = T.Accent, BackgroundTransparency = 0,
		AutomaticSize = Enum.AutomaticSize.X, Size = UDim2.fromOffset(0, 20), Position = UDim2.fromOffset(0, -26), ZIndex = 5 })
	Theme.Bind(c.Tag, "BackgroundColor3", function() return T.Accent end)
	U.Corner(UDim.new(1, 0)).Parent = c.Tag
	U.Pad(0, 9, 0, 9).Parent = c.Tag
	c.Eye = U.Text({ Class = "TextButton", Parent = c.Box, Text = "Hide", Font = T.Bold, TextSize = 11, TextColor3 = T.Text, TextXAlignment = Enum.TextXAlignment.Center,
		BackgroundColor3 = T.Raised, BackgroundTransparency = 0, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, -26), Size = UDim2.fromOffset(54, 20), ZIndex = 5 })
	U.Corner(UDim.new(1, 0)).Parent = c.Eye
	U.Stroke(0.82).Parent = c.Eye
	c.Grip = U.Text({ Class = "TextButton", Parent = c.Box, Text = "", BackgroundColor3 = T.White, BackgroundTransparency = 0, AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(1, 1), Size = UDim2.fromOffset(14, 14), ZIndex = 6 })
	U.Corner(UDim.new(1, 0)).Parent = c.Grip
	local gs = U.Stroke(0, T.Accent, 3)
	Theme.Bind(gs, "Color", function() return T.Accent end)
	gs.Parent = c.Grip
	c.Eye.MouseButton1Click:Connect(function()
		local r = OV.Rec(w.Id)
		r.H = not r.H
		OV.SetRec(w.Id, r)
		OV.Refresh(w)
	end)
	local function begin(mode)
		return function(input)
			if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then return end
			if mode == "move" and OV.Drag and OV.Drag.Mode == "size" then return end
			OV.BeginDrag(w, mode, input)
		end
	end
	c.Box.InputBegan:Connect(begin("move"))
	c.Grip.InputBegan:Connect(begin("size"))
	w.Chrome = c
	On(w.F:GetPropertyChangedSignal("AbsolutePosition"), function() OV.SyncChrome(w) end)
	On(w.F:GetPropertyChangedSignal("AbsoluteSize"), function() OV.SyncChrome(w) end)
	return c
end
function OV.BeginDrag(w, mode, input)
	OV.Drag = { W = w, Mode = mode, From = Vector2.new(input.Position.X, input.Position.Y), Pos = OV.Abs(w.F, w.Gui), Size = w.F.AbsoluteSize, S = OV.Rec(w.Id).S }
	local con
	con = input.Changed:Connect(function()
		if input.UserInputState == Enum.UserInputState.End then
			con:Disconnect()
			if OV.Drag and OV.Drag.W == w then OV.EndDrag() end
		end
	end)
end
function OV.DragTo(p)
	local d = OV.Drag
	if not d then return end
	local delta = p - d.From
	if not d.Moved and delta.Magnitude < 3 then return end   -- a click (Hide, or just a tap) isn't a move
	d.Moved = true
	local w, r = d.W, OV.Rec(d.W.Id)
	if d.Mode == "size" then
		-- the widget stays pinned where it is and grows away from that side, so the dot stays under your mouse
		local w0, ax = math.max(40, d.Size.X), r.A[1]
		local grow = ax > 0.75 and -delta.X or (ax > 0.25 and 2 * delta.X or delta.X)
		r.S = math.clamp(math.floor(d.S * (w0 + grow) / w0 * 20 + 0.5) / 20, 0.75, 1.5)
		if w.Chrome then w.Chrome.Tag.Text = w.Name .. "  ·  " .. math.floor(r.S * 100 + 0.5) .. "%" end
		OV.ShowLines(nil)
	else
		local left, top, lines = OV.Snap(w, d.Pos + delta, d.Size)
		r.A, r.X, r.Y = OV.PinFor(left, top, d.Size)
		OV.ShowLines(lines)
	end
	d.Rec = r
	OV.Apply(w, r)
end
function OV.EndDrag()
	local d = OV.Drag
	OV.Drag = nil
	OV.ShowLines(nil)
	if d and d.Moved and d.Rec then OV.SetRec(d.W.Id, d.Rec) end
	OV.RefreshAll()
end
On(S.UserInputService.InputChanged, function(input)
	if OV.Drag and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
		OV.DragTo(Vector2.new(input.Position.X, input.Position.Y))
	end
end)
On(S.UserInputService.InputEnded, function(input)
	if OV.Drag and (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) then OV.EndDrag() end
end)
-- pick a preset: every widget goes back to its place, size and Hide / Show from that preset
function OV.UsePreset(name)
	if not OV.PRESETS[name] then return false end
	local o = OV.Data()
	o.Preset = name
	o[OV.Side()] = {}
	Store.Save()
	OV.RefreshAll()
	pcall(App.UpdateHud)
	pcall(App.UpdateGuide)
	return true
end
-- the screen spots Eleven owns right now (so a click there isn't taken for a click on the game)
function OV.Frames()
	local out = {}
	for _, w in ipairs(OV.List) do
		if w.F.Visible and w.HitFrames then
			for _, f in ipairs(w.HitFrames()) do table.insert(out, f) end
		end
	end
	return out
end
if workspace.CurrentCamera then On(workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"), function() pcall(OV.RefreshAll) end) end
OV.Sets = { Preset = {}, Size = {} }   -- the preset and size pickers here and on Settings, kept in step
function OV.SizeName()
	local cur = tonumber(Cfg.OverlayScale) or 0
	for k, v in pairs(OV.SIZES) do if math.abs(v - cur) < 0.01 then return k end end
	return "Auto"
end
function OV.SyncPickers()
	local p, sz = OV.Data().Preset, OV.SizeName()
	for _, set in ipairs(OV.Sets.Preset) do pcall(set, p) end
	for _, set in ipairs(OV.Sets.Size) do pcall(set, sz) end
end
function OV.PickPreset(name)
	if OV.UsePreset(name) then
		OV.SyncPickers()
		App.Flash("Layout: " .. name .. ". Every widget is back in its place.", T.Accent)
	end
end
function OV.PickSize(name)
	Cfg.OverlayScale = OV.SIZES[name] or 0
	Store.Save()
	OV.SyncPickers()
	OV.RefreshAll()
	if OV.ToolScale then OV.ToolScale.Scale = OV.Global() end
end

--// ----------------------------------------------------------
--// WINDOW SHELL
--// ----------------------------------------------------------
function App.WinSize() local s = App.SIZES[Cfg.Zoomed and 2 or 1] return s[1], s[2] end
App.Holder = U.Frame({ Parent = App.Root, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(App.WinSize()) })
if type(Cfg.WinPos) == "table" and #Cfg.WinPos == 4 and type(Cfg.WinPos[1]) == "number" then
	App.Holder.Position = UDim2.new(Cfg.WinPos[1], Cfg.WinPos[2], Cfg.WinPos[3], Cfg.WinPos[4])
end
App.Scale = U.New("UIScale", { Parent = App.Holder })
App.Shadow = U.New("ImageLabel", {
	Parent = App.Holder, BackgroundTransparency = 1, Image = "rbxassetid://6014261993", ImageColor3 = Color3.new(0, 0, 0),
	ImageTransparency = 0.3, ScaleType = Enum.ScaleType.Slice, SliceCenter = Rect.new(49, 49, 450, 450),
	AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.5, 0, 0.5, 10), Size = UDim2.new(1, 80, 1, 80),
})
App.Win = U.Frame({ Parent = App.Holder, BackgroundColor3 = T.Bg, BackgroundTransparency = 0.02, Size = UDim2.fromScale(1, 1) })
U.Corner(14).Parent = App.Win
U.Stroke(0.88).Parent = App.Win

-- sidebar
App.Side = U.Frame({ Parent = App.Win, BackgroundColor3 = T.Side, BackgroundTransparency = 0, Size = UDim2.new(0, App.SIDE, 1, 0) })
U.Corner(14).Parent = App.Side
U.Frame({ Parent = App.Side, BackgroundColor3 = T.Side, BackgroundTransparency = 0, AnchorPoint = Vector2.new(1, 0), Position = UDim2.fromScale(1, 0), Size = UDim2.new(0, 14, 1, 0) })
U.Line(App.Win, true, { Position = UDim2.fromOffset(App.SIDE, 0), BackgroundTransparency = 0.92 })
App.SideHead = U.Text({ Class = "TextButton", Parent = App.Side, Text = "", Size = UDim2.new(1, 0, 0, 100) })

-- content column
App.Content = U.Frame({ Parent = App.Win, Position = UDim2.fromOffset(App.SIDE + 1, 0), Size = UDim2.new(1, -App.SIDE - 1, 1, 0), ClipsDescendants = true })
App.Status = U.Frame({ Parent = App.Content, AnchorPoint = Vector2.new(0, 1), Position = UDim2.fromScale(0, 1), Size = UDim2.new(1, 0, 0, App.BAR) })
U.Line(App.Status, false, { BackgroundTransparency = 0.93 })
App.StatusL = U.Text({ Parent = App.Status, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, RichText = true, Position = UDim2.fromOffset(20, 0), Size = UDim2.new(0.4, -20, 1, 0) })
App.StatusR = U.Text({
	Parent = App.Status, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, RichText = true, TextXAlignment = Enum.TextXAlignment.Right,
	AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -18, 0, 0), Size = UDim2.new(0.6, -18, 1, 0),
})

-- dragging (sidebar top + every page header). The window can't be left off screen.
function App.ClampWindow()
	local cam = workspace.CurrentCamera
	if not cam then return end
	local vp = cam.ViewportSize
	local s = App.Scale.Scale
	local w, h = App.Holder.Size.X.Offset * s, App.Holder.Size.Y.Offset * s
	local p = App.Holder.Position
	local cx = p.X.Scale * vp.X + p.X.Offset
	local cy = p.Y.Scale * vp.Y + p.Y.Offset
	cx = math.clamp(cx, 90 - w / 2, vp.X - 90 + w / 2)
	cy = math.clamp(cy, h / 2, math.max(h / 2, vp.Y - 60 + h / 2))
	App.Holder.Position = UDim2.new(0.5, cx - vp.X * 0.5, 0.5, cy - vp.Y * 0.5)
end
function App.SavePos()
	local p = App.Holder.Position
	Cfg.WinPos = { p.X.Scale, p.X.Offset, p.Y.Scale, p.Y.Offset }
	Store.Save()
end
function U.Drag(handle)
	handle.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			App.DragFrom = { Mouse = Vector2.new(input.Position.X, input.Position.Y), Pos = App.Holder.Position }
			local c
			c = input.Changed:Connect(function()
				if input.UserInputState == Enum.UserInputState.End then
					App.DragFrom = nil
					c:Disconnect()
					App.ClampWindow()
					App.SavePos()
				end
			end)
		end
	end)
end
On(S.UserInputService.InputChanged, function(input)
	local d = App.DragFrom
	if d and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
		local delta = Vector2.new(input.Position.X, input.Position.Y) - d.Mouse
		App.Holder.Position = UDim2.new(d.Pos.X.Scale, d.Pos.X.Offset + delta.X, d.Pos.Y.Scale, d.Pos.Y.Offset + delta.Y)
	end
end)
U.Drag(App.SideHead)

-- fit to the screen, times the interface size you picked in Settings
function App.Fit()
	local cam = workspace.CurrentCamera
	if not cam then return end
	local vp = cam.ViewportSize
	local w, h = App.WinSize()
	local want = tonumber(Cfg.UIScale) or 1
	App.BaseScale = math.clamp(math.min(want, (vp.X - 40) / w, (vp.Y - 40) / h), 0.45, 1.5)
	App.Scale.Scale = App.BaseScale
	App.ClampWindow()
end
App.Fit()
if workspace.CurrentCamera then On(workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"), App.Fit) end

--// ----------------------------------------------------------
--// TRAFFIC LIGHTS + BRAND
--// ----------------------------------------------------------
App.TL = {}
App.QuitArmed = 0
for i, spec in ipairs({ { rgb(255, 95, 87), "×", rgb(90, 10, 5) }, { rgb(254, 188, 46), "–", rgb(100, 60, 0) }, { rgb(40, 200, 64), "+", rgb(0, 80, 10) } }) do
	local b = U.Text({
		Class = "TextButton", Parent = App.SideHead, Text = "", Font = T.Black, TextSize = 11, TextColor3 = spec[3],
		TextXAlignment = Enum.TextXAlignment.Center, BackgroundColor3 = spec[1], BackgroundTransparency = 0,
		Position = UDim2.fromOffset(18 + (i - 1) * 20, 18), Size = UDim2.fromOffset(12, 12), TextTruncate = Enum.TextTruncate.None,
	})
	U.Corner(UDim.new(1, 0)).Parent = b
	U.Stroke(0.8, Color3.new(0, 0, 0), 1).Parent = b
	b:SetAttribute("Glyph", spec[2])
	b.MouseEnter:Connect(function() for _, x in ipairs(App.TL) do x.Text = x:GetAttribute("Glyph") end end)
	b.MouseLeave:Connect(function() for _, x in ipairs(App.TL) do x.Text = "" end end)
	App.TL[i] = b
end
App.TL[1].MouseButton1Click:Connect(function()
	if os.clock() - App.QuitArmed < 2.5 then G.Eleven.Unload() return end
	App.QuitArmed = os.clock()
	App.Flash("Click the red button again to quit Eleven (or press " .. Cfg.UnloadKey .. ")", T.Bad)
end)
App.TL[2].MouseButton1Click:Connect(function() App.Minimize() end)
App.TL[3].MouseButton1Click:Connect(function() App.SetZoom(not Cfg.Zoomed) end)
function App.SetZoom(z)
	Cfg.Zoomed = z and true or false
	Store.Save()
	U.Tween(App.Holder, 0.35, { Size = UDim2.fromOffset(App.WinSize()) })
	task.delay(0.36, App.Fit)
	task.delay(0.4, function() Reg.Dirty = true end)
end

do
	local logo = U.Logo(App.SideHead, 36, { Position = UDim2.fromOffset(16, 50) })
	logo.Name = "Logo"
	U.Text({ Parent = App.SideHead, Text = "Eleven", Font = T.Black, TextSize = 17, TextColor3 = T.Text, Position = UDim2.fromOffset(62, 50), Size = UDim2.fromOffset(80, 20), AutomaticSize = Enum.AutomaticSize.X })
	local ver = U.Text({
		Parent = App.SideHead, Text = VERSION, Font = T.Bold, TextSize = 10, TextColor3 = T.Accent, TextXAlignment = Enum.TextXAlignment.Center,
		BackgroundColor3 = T.Accent, BackgroundTransparency = 0.82, Position = UDim2.fromOffset(126, 52), Size = UDim2.fromOffset(0, 17),
		AutomaticSize = Enum.AutomaticSize.X, TextTruncate = Enum.TextTruncate.None,
	})
	U.Corner(UDim.new(1, 0)).Parent = ver
	U.Pad(0, 6, 0, 6).Parent = ver
	Theme.Bind(ver, "TextColor3", function() return T.AccentHi end)
	Theme.Bind(ver, "BackgroundColor3", function() return T.Accent end)
	-- the profile in use; click it to open Profiles
	local pb = U.Text({ Class = "TextButton", Parent = App.SideHead, Text = "", Position = UDim2.fromOffset(62, 70), Size = UDim2.fromOffset(150, 16) })
	pb.Name = "Profile"
	local dot = U.Frame({ Parent = pb, BackgroundColor3 = T.Accent, BackgroundTransparency = 0, Position = UDim2.new(0, 0, 0.5, -3), Size = UDim2.fromOffset(6, 6) })
	U.Corner(UDim.new(1, 0)).Parent = dot
	Theme.Bind(dot, "BackgroundColor3", function() return T.Accent end)
	local lbl = U.Text({ Parent = pb, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, Position = UDim2.fromOffset(11, 0), Size = UDim2.new(1, -11, 1, 0) })
	App.ProfLabel = lbl
	pb.MouseEnter:Connect(function() lbl.TextColor3 = T.Text end)
	pb.MouseLeave:Connect(function() lbl.TextColor3 = T.Muted end)
	pb.MouseButton1Click:Connect(function() App.Go("Profiles") end)
	function App.PaintProfLabel()
		local e = Prof.Get()
		lbl.Text = (e and e.Name or "Main") .. "  ›"
	end
	App.PaintProfLabel()
end

--// ----------------------------------------------------------
--// SIDEBAR NAV  (items placed by hand so the selection highlight can glide between them)
--// ----------------------------------------------------------
-- a small amber tag like "BETA" (x, y: where its left edge and vertical centre go)
function App.TagPill(parent, text, x, y, z)
	local l = U.Text({
		Parent = parent, Text = text, Font = T.Bold, TextSize = 9, TextColor3 = T.Warn, TextXAlignment = Enum.TextXAlignment.Center,
		BackgroundColor3 = T.Warn, BackgroundTransparency = 0.84, AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.fromOffset(x, y),
		Size = UDim2.fromOffset(0, 15), AutomaticSize = Enum.AutomaticSize.X, ZIndex = z, TextTruncate = Enum.TextTruncate.None,
	})
	U.Corner(UDim.new(1, 0)).Parent = l
	U.Pad(0, 5, 0, 5).Parent = l
	Theme.Paint(l, function() l.TextColor3 = T.Warn l.BackgroundColor3 = T.Warn end)
	return l
end
App.NAV = {
	{ "Overview", "overview", "General" }, { "Towers", "towers" }, { "Loadout", "loadout" },
	{ "Auto-replace", "replace", "Automation" }, { "Abilities", "abilities" }, { "Upgrades", "upgrades" }, { "Macro", "strategy", nil, "BETA" },
	{ "Match", "match", "Match" }, { "Guides", "guides", nil, "NEW" }, { "Players", "players" },
	{ "Settings", "settings", "Eleven" }, { "About", "about" },
}
if Live.Lobby then
	-- the lobby has no towers or waves: just what's useful before a match
	App.NAV = {
		{ "Auto join", "join", "Lobby", "BETA" }, { "Macro", "strategy", nil, "BETA" }, { "Guides", "guides", nil, "NEW" },
		{ "Profiles", "profiles", "Eleven" }, { "Settings", "settings" }, { "About", "about" },
	}
end
-- pages without their own sidebar item (the match sidebar is full): the item that lights up for them
App.SubPage = {}
if not Live.Lobby then App.SubPage.Profiles = "Settings" end
App.NavList = U.Frame({ Parent = App.Side, Position = UDim2.fromOffset(10, 104), Size = UDim2.new(1, -20, 1, -180), ClipsDescendants = true })
App.NavSel = U.Frame({ Parent = App.NavList, BackgroundColor3 = T.Accent, BackgroundTransparency = 0.84, Size = UDim2.new(1, 0, 0, 24), ZIndex = 1 })
U.Corner(8).Parent = App.NavSel
Theme.Bind(App.NavSel, "BackgroundColor3", function() return T.Accent end)
do
	local bar = U.Frame({ Parent = App.NavSel, BackgroundColor3 = T.Accent, BackgroundTransparency = 0, Position = UDim2.new(0, 0, 0.5, -7), Size = UDim2.fromOffset(3, 14) })
	U.Corner(UDim.new(1, 0)).Parent = bar
	Theme.Bind(bar, "BackgroundColor3", function() return T.Accent end)
	local y = 0
	for i, spec in ipairs(App.NAV) do
		local name, icon, group = spec[1], spec[2], spec[3]
		if group then
			if i > 1 then y += 5 end
			U.Text({ Parent = App.NavList, Text = string.upper(group), Font = T.Bold, TextSize = 10, TextColor3 = T.Muted, Position = UDim2.fromOffset(10, y), Size = UDim2.new(1, -20, 0, 14), ZIndex = 2 })
			y += 16
		end
		local b = U.Text({ Class = "TextButton", Parent = App.NavList, Text = "", BackgroundColor3 = T.White, BackgroundTransparency = 1, Position = UDim2.fromOffset(0, y), Size = UDim2.new(1, 0, 0, 24), ZIndex = 2 })
		U.Corner(8).Parent = b
		local _, setIcon = App.Icon(icon, b, { Position = UDim2.new(0, 11, 0.5, -8), ZIndex = 3 })
		local label = U.Text({ Parent = b, Text = name, Font = T.Font, TextSize = 13, TextColor3 = T.Sub, Position = UDim2.fromOffset(36, 0), Size = UDim2.new(1, -84, 1, 0), ZIndex = 3 })
		if spec[4] then App.TagPill(b, spec[4], 36 + U.TextWidth(name, 13, T.Bold) + 6, 12, 3) end
		local badge = U.Text({
			Parent = b, Text = "", Font = T.Bold, TextSize = 11, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Center,
			BackgroundColor3 = T.White, BackgroundTransparency = 0.92, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -8, 0.5, 0),
			Size = UDim2.fromOffset(0, 18), AutomaticSize = Enum.AutomaticSize.X, Visible = false, ZIndex = 3, TextTruncate = Enum.TextTruncate.None,
		})
		U.Corner(UDim.new(1, 0)).Parent = badge
		U.Pad(0, 6, 0, 6).Parent = badge
		local dot = U.Frame({ Parent = b, BackgroundColor3 = T.Muted, BackgroundTransparency = 0, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(7, 7), Visible = false, ZIndex = 3 })
		U.Corner(UDim.new(1, 0)).Parent = dot
		local item = { Btn = b, Label = label, Badge = badge, Dot = dot, SetIcon = setIcon, Y = y }
		App.Nav[name] = item
		b.MouseEnter:Connect(function() item.Hover = true App.PaintNav() end)
		b.MouseLeave:Connect(function() item.Hover = false App.PaintNav() end)
		b.MouseButton1Click:Connect(function() App.Go(name) end)
		y += 26
	end
	App.NavHeight = y
end
function App.PaintNav()
	local cur = App.Nav[Cfg.Page] and Cfg.Page or App.SubPage[Cfg.Page]
	for n, item in pairs(App.Nav) do
		local sel = n == cur
		item.Btn.BackgroundTransparency = (not sel and item.Hover) and 0.95 or 1
		item.Label.TextColor3 = sel and T.Text or (item.Hover and T.Text or T.Sub)
		item.Label.Font = sel and T.Bold or T.Font
		item.SetIcon(sel and T.AccentHi or (item.Hover and T.Text or T.Muted))
	end
end
Theme.Paint(App.NavList, App.PaintNav)
-- badge text / colour, or a status dot
function App.NavBadge(name, text, color)
	local item = App.Nav[name]
	if not item then return end
	item.Badge.Visible = text ~= nil and text ~= ""
	if text and item.Badge.Text ~= text then item.Badge.Text = text end
	item.Badge.TextColor3 = color or T.Sub
	item.Badge.BackgroundColor3 = color or T.White
	item.Badge.BackgroundTransparency = color and 0.84 or 0.92
end
function App.NavDot(name, color)
	local item = App.Nav[name]
	if not item then return end
	item.Dot.Visible = color ~= nil and not item.Badge.Visible
	if color then item.Dot.BackgroundColor3 = color end
end

-- live status card at the bottom of the sidebar
App.SideCard = U.Card(App.Side, nil, { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 12, 1, -12), Size = UDim2.new(1, -24, 0, 62), AutomaticSize = Enum.AutomaticSize.None })
U.Pad(10, 12, 10, 12).Parent = App.SideCard
U.List(Enum.FillDirection.Vertical, 6).Parent = App.SideCard
function App.SideRow(order, title)
	local r = U.Frame({ Parent = App.SideCard, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = order })
	local dot = U.Frame({ Parent = r, BackgroundColor3 = T.Muted, BackgroundTransparency = 0, Position = UDim2.new(0, 0, 0.5, -3), Size = UDim2.fromOffset(6, 6) })
	U.Corner(UDim.new(1, 0)).Parent = dot
	U.Text({ Parent = r, Text = title, Font = T.Font, TextSize = 12, TextColor3 = T.Text, Position = UDim2.fromOffset(13, 0), Size = UDim2.new(0.55, -13, 1, 0) })
	local v = U.Text({ Parent = r, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Right, AnchorPoint = Vector2.new(1, 0), Position = UDim2.fromScale(1, 0), Size = UDim2.new(0.45, 0, 1, 0) })
	return { Dot = dot, Value = v }
end
App.SideList = App.SideRow(1, "Tower list")
App.SideHook = App.SideRow(2, "Remote hook")

--// ----------------------------------------------------------
--// PAGES
--// ----------------------------------------------------------
function App.NewPage(name, title, sub)
	local p = { Name = name }
	p.Frame = U.Frame({ Parent = App.Content, Size = UDim2.new(1, 0, 1, -App.BAR), Visible = false })
	p.Bar = U.Text({ Class = "TextButton", Parent = p.Frame, Text = "", Size = UDim2.new(1, 0, 0, 64) })
	U.Drag(p.Bar)
	p.Title = U.Text({ Parent = p.Bar, Text = title, Font = T.Black, TextSize = 19, TextColor3 = T.Text, Position = UDim2.fromOffset(22, 12), Size = UDim2.new(0.5, -22, 0, 24) })
	p.Sub = U.Text({ Parent = p.Bar, Text = sub or "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Position = UDim2.fromOffset(22, 37), Size = UDim2.new(0.55, -22, 0, 15) })
	p.Tools = U.Frame({ Parent = p.Bar, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -20, 0.5, 0), Size = UDim2.new(0.5, 0, 0, 30) })
	U.List(Enum.FillDirection.Horizontal, 8, Enum.HorizontalAlignment.Right, Enum.VerticalAlignment.Center).Parent = p.Tools
	U.Line(p.Frame, false, { Position = UDim2.fromOffset(0, 64) })
	p.Body = U.Frame({ Parent = p.Frame, Position = UDim2.fromOffset(0, 65), Size = UDim2.new(1, 0, 1, -65) })
	App.Pages[name] = p
	return p
end
function App.ScrollPage(name, title, sub)
	local p = App.NewPage(name, title, sub)
	p.Scroll = U.Scroll(p.Body)
	U.Pad(18, 22, 22, 22).Parent = p.Scroll
	U.List(Enum.FillDirection.Vertical, 14).Parent = p.Scroll
	return p
end
function App.Go(name)
	if name == "Strategy" then name = "Macro" end   -- the page's old name
	if not (App.Pages[name] and (App.Nav[name] or App.SubPage[name])) then name = App.NAV[1][1] end
	local changed = Cfg.Page ~= name
	Cfg.Page = name
	if Live.Lobby then Cfg.LobbyPage = name end
	if changed then Store.Save() end
	for n, p in pairs(App.Pages) do
		local show = n == name
		if show and (changed or not p.Frame.Visible) then
			p.Frame.Position = UDim2.fromOffset(0, 10)
			U.Tween(p.Frame, 0.28, { Position = UDim2.fromOffset(0, 0) })
		end
		p.Frame.Visible = show
	end
	local item = App.Nav[name] or App.Nav[App.SubPage[name] or ""]
	if item then
		if changed then U.Tween(App.NavSel, 0.3, { Position = UDim2.fromOffset(0, item.Y) }) else App.NavSel.Position = UDim2.fromOffset(0, item.Y) end
	end
	App.PaintNav()
	if App.PageUpdate[name] then U.Safe("page " .. name, App.PageUpdate[name]) end
	if name == "Towers" and App.RowsStale and App.Sync then pcall(App.Sync) end
end
App.PageUpdate = {}
App.Switches, App.SwitchAfter = {}, {}
-- an on/off option row bound to a saved setting
function App.OptionSwitch(parent, title, desc, key, order, after)
	local _, slot = U.OptionRow(parent, title, desc, order, 44)
	App.SwitchAfter[key] = after
	local set = U.Switch(slot, Cfg[key], function(v) App.SetOption(key, v, true) end)
	App.Switches[key] = App.Switches[key] or {}
	table.insert(App.Switches[key], set)
end
-- change a saved on/off option from anywhere (a switch, the top bar, the overview) and keep every switch in step
function App.SetOption(key, v, fromSwitch)
	Cfg[key] = v
	Store.Save()
	Reg.Dirty = true
	for _, set in ipairs(App.Switches[key] or {}) do pcall(set, v) end
	local after = App.SwitchAfter[key]
	if after then U.Safe("option " .. key, after, v) end
end
function App.BindSwitch(key, set)
	App.Switches[key] = App.Switches[key] or {}
	table.insert(App.Switches[key], set)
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

--// ==========================================================
--// PAGE: OVERVIEW
--// ==========================================================
App.PO = App.ScrollPage("Overview", "Overview", "Your match at a glance")
do
	local sc = App.PO.Scroll
	local tiles = U.Frame({ Parent = sc, Size = UDim2.new(1, 0, 0, 92), LayoutOrder = 1 })
	U.New("UIGridLayout", { Parent = tiles, CellSize = UDim2.new(0.25, -9, 0, 92), CellPadding = UDim2.fromOffset(12, 12), SortOrder = Enum.SortOrder.LayoutOrder })
	App.OWave = U.Stat(tiles, "Wave", 1)
	App.OCash = U.Stat(tiles, "Cash", 2)
	App.OBase = U.Stat(tiles, "Base health", 3)
	App.OTowers = U.Stat(tiles, "Your towers", 4)

	-- automation cards
	local row = U.Frame({ Parent = sc, Size = UDim2.new(1, 0, 0, 178), LayoutOrder = 2 })
	U.List(Enum.FillDirection.Horizontal, 12).Parent = row
	local function autoCard(order, icon, title, key, page)
		local c = U.Card(row, order, { Size = UDim2.new(0.5, -6, 1, 0), AutomaticSize = Enum.AutomaticSize.None })
		U.Pad(16).Parent = c
		local tile = U.Frame({ Parent = c, BackgroundColor3 = T.Accent, BackgroundTransparency = 0.82, Size = UDim2.fromOffset(32, 32) })
		U.Corner(9).Parent = tile
		Theme.Bind(tile, "BackgroundColor3", function() return T.Accent end)
		local _, setIcon = App.Icon(icon, tile, { Position = UDim2.fromOffset(8, 8) })
		Theme.Paint(tile, function() setIcon(T.AccentHi) end)
		U.Text({ Parent = c, Text = title, Font = T.Bold, TextSize = 15, TextColor3 = T.Text, Position = UDim2.fromOffset(44, -1), Size = UDim2.new(1, -100, 0, 18) })
		local state = U.Text({ Parent = c, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Position = UDim2.fromOffset(44, 18), Size = UDim2.new(1, -100, 0, 15) })
		local holder = U.Frame({ Parent = c, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, 5), Size = UDim2.fromOffset(40, 22) })
		App.BindSwitch(key, (U.Switch(holder, Cfg[key], function(v) App.SetOption(key, v, true) end)))
		local lines = U.Frame({ Parent = c, Position = UDim2.fromOffset(0, 46), Size = UDim2.new(1, 0, 1, -82) })
		U.List(Enum.FillDirection.Vertical, 4).Parent = lines
		local rows = {}
		for i = 1, 3 do
			local r = U.Frame({ Parent = lines, Size = UDim2.new(1, 0, 0, 20), LayoutOrder = i, Visible = false })
			local t = U.Text({ Parent = r, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Text, Size = UDim2.new(1, -96, 1, 0) })
			local pill = U.Pill(r, "", T.Sub)
			pill.AnchorPoint = Vector2.new(1, 0.5)
			pill.Position = UDim2.new(1, 0, 0.5, 0)
			rows[i] = { Row = r, Text = t, Pill = pill }
		end
		local foot = U.Text({ Parent = c, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 0, 1, 0), Size = UDim2.new(1, -110, 0, 24) })
		local open = U.Button(c, "Open", "ghost", function() App.Go(page) end, 70)
		open.AnchorPoint = Vector2.new(1, 1)
		open.Position = UDim2.new(1, 4, 1, 3)
		return { State = state, Rows = rows, Foot = foot }
	end
	App.OAR = autoCard(1, "replace", "Auto-replace", "AutoReplace", "Auto-replace")
	App.OAB = autoCard(2, "abilities", "Auto-ability", "AutoAbility", "Abilities")

	-- recent activity
	local act = U.Panel(sc, 3, 6)
	local _, slot = U.Section(act, "Recent activity", 1, true)
	U.Button(slot, "Clear", "ghost", function() table.clear(Con.Activity) Con.Rev += 1 end, 60)
	App.OActList = U.Frame({ Parent = act, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 2 })
	U.List(Enum.FillDirection.Vertical, 2).Parent = App.OActList
	App.OActRows = {}

	-- how Eleven is connected to the game
	local sys = U.Panel(sc, 4, 10)
	U.Section(sys, "Connection", 1)
	local chips = U.Frame({ Parent = sys, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 2 })
	local lay = U.List(Enum.FillDirection.Horizontal, 8)
	pcall(function() lay.Wraps = true end)
	lay.Parent = chips
	App.OChips = {
		List = U.Chip(chips, "Tower list", T.Muted, 1), Hook = U.Chip(chips, "Remote hook", T.Muted, 2),
		Format = U.Chip(chips, "Placement", T.Muted, 3), Game = U.Chip(chips, "Game data", T.Muted, 4),
	}
end
App.ACT_COLORS = { replaced = "Good", died = "Bad", sold = "Sub", upgraded = "Accent", ability = "Info", warn = "Warn", info = "Muted" }
function App.RenderActivity()
	for _, r in ipairs(App.OActRows) do r:Destroy() end
	App.OActRows = {}
	if #Con.Activity == 0 then
		local f = U.Empty(App.OActList, "Nothing yet", "Replacements, deaths, upgrades and abilities show up here.", 1, 92)
		table.insert(App.OActRows, f)
		return
	end
	for i = 1, math.min(8, #Con.Activity) do
		local a = Con.Activity[i]
		local r = U.Frame({ Parent = App.OActList, Size = UDim2.new(1, 0, 0, 24), LayoutOrder = i })
		U.Text({ Parent = r, Text = a.Clock, Font = T.Mono, TextSize = 11, TextColor3 = T.Muted, Size = UDim2.new(0, 44, 1, 0) })
		local col = T[App.ACT_COLORS[a.Kind] or "Muted"] or T.Muted
		local dot = U.Frame({ Parent = r, BackgroundColor3 = col, BackgroundTransparency = 0, Position = UDim2.new(0, 50, 0.5, -3), Size = UDim2.fromOffset(6, 6) })
		U.Corner(UDim.new(1, 0)).Parent = dot
		U.Text({ Parent = r, Text = a.Text, Font = T.Regular, TextSize = 13, TextColor3 = T.Text, Position = UDim2.fromOffset(66, 0), Size = UDim2.new(1, -66, 1, 0) })
		table.insert(App.OActRows, r)
	end
end
App.RenderActivity()
-- one line about what auto-replace is busy with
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
App.PageUpdate.Overview = function()
	local d = App.Data
	App.OWave.Value.Text = d.Wave ~= nil and tostring(d.Wave) or "–"
	local u = Tele.WaveUsed
	App.OWave.Sub.Text = u and (u.Kind == "screen" and "from the screen" or "from game data") or "not found yet"
	App.OCash.Value.Text = d.Cash ~= nil and ("$" .. U.Short(d.Cash)) or "–"
	App.OCash.Sub.Text = AR.GameCash() and "exact, from the game" or (d.Cash ~= nil and "read from the screen" or "not found yet")
	if d.Hp then
		local f = (d.Max and d.Max > 0) and d.Hp / d.Max or nil
		App.OBase.Value.Text = f and (math.floor(f * 100 + 0.5) .. "%") or U.Short(d.Hp)
		App.OBase.Sub.Text = d.Max and (U.Short(d.Hp) .. " / " .. U.Short(d.Max)) or "health"
		App.OBase.Bar.Visible = f ~= nil
		if f then App.OBase.SetBar(f, U.HealthColor(f)) end
	else
		App.OBase.Value.Text = "–"
		App.OBase.Sub.Text = "not found yet"
		App.OBase.Bar.Visible = false
	end
	local mine, hashed = App.MineCount()
	App.OTowers.Value.Text = tostring(mine)
	App.OTowers.Sub.Text = mine > 0 and (hashed .. " with a hash") or "place a tower"
	-- auto-replace card
	local work = App.ARWork()
	if not Cfg.AutoReplace then
		App.OAR.State.Text = "Off  ·  dead towers stay gone"
	elseif #work > 0 then
		App.OAR.State.Text = U.Plural(#work, "tower") .. " in progress"
	else
		App.OAR.State.Text = "Watching " .. U.Plural(mine, "tower")
	end
	for i, r in ipairs(App.OAR.Rows) do
		local w = work[i]
		r.Row.Visible = w ~= nil
		if w then
			r.Text.Text = w.Name
			U.SetPill(r.Pill, w.Busy and (w.Up and "upgrading" or "placing") or (string.find(w.Why, "cash", 1, true) and "needs cash" or "waiting"), w.Busy and T.Accent or T.Warn)
		end
	end
	if #work == 0 and Cfg.AutoReplace then
		local r = App.OAR.Rows[1]
		r.Row.Visible = true
		r.Text.Text = AR.Tpl and "Ready to replace any tower that dies" or "Place one tower by hand so it learns how"
		U.SetPill(r.Pill, AR.Tpl and "ready" or "setup", AR.Tpl and T.Good or T.Warn)
	end
	App.OAR.Foot.Text = string.format("%d replaced  ·  %d upgrades  ·  %d died", AR.Stats.Replaced, AR.Stats.Upgrades, AR.Stats.Died)
	-- auto-ability card
	local any, ready, soon, groups = App.NextAbility()
	if not Cfg.AutoAbility then
		App.OAB.State.Text = "Off  ·  you use abilities yourself"
	elseif not any then
		App.OAB.State.Text = "No abilities it can use on your towers"
	else
		App.OAB.State.Text = ready > 0 and (ready .. " ready now") or ((soon < math.huge and soon > 0) and ("Next ready in " .. math.ceil(soon) .. "s") or "Waiting")
	end
	local shown = 0
	for _, g in ipairs(groups) do
		if shown >= 3 then break end
		shown += 1
		local r = App.OAB.Rows[shown]
		r.Row.Visible = true
		r.Text.Text = g.Name .. "  ·  " .. g.Tower
		local st, col = App.AbilityState(g)
		U.SetPill(r.Pill, st, col)
	end
	for i = shown + 1, 3 do App.OAB.Rows[i].Row.Visible = false end
	App.OAB.Foot.Text = AB.Used .. " used this session"
	-- activity + connection
	if App.ActRev ~= Con.Rev then
		App.ActRev = Con.Rev
		App.RenderActivity()
	end
	local nC = AR.Count(D.Containers)
	local hasList = Hash.HasList()
	App.OChips.List:Set(hasList and ("Tower list  ·  live (" .. Hash.Stats.Live .. ")") or (nC > 0 and "Tower list  ·  folders only" or "Tower list  ·  not found"), (hasList and Hash.Stats.Live > 0) and T.Good or (nC > 0 and T.Warn or T.Bad))
	App.OChips.Hook:Set(AR.Hooked() and "Remote hook  ·  armed" or "Remote hook  ·  unavailable", AR.Hooked() and T.Good or T.Warn)
	App.OChips.Format:Set(AR.Tpl and ("Placement  ·  " .. (AR.TplSaved and "remembered" or "learned")) or "Placement  ·  place one tower by hand", AR.Tpl and T.Good or T.Warn)
	App.OChips.Game:Set(AR.GameMods and "Game data  ·  connected" or "Game data  ·  not found", AR.GameMods and T.Good or T.Muted)
end
-- "Ready" / "8s" / "Needs aiming" for an ability group
function App.AbilityState(g)
	if g.Aim == "manual" then return "use it yourself", T.Muted end
	if g.Aim then
		if AA.Teaching and AA.Teaching.Key == g.Key then return "teaching", T.Warn end
		if not AA.Tpl(g.Key) then return "teach it", T.Warn end
		if AA.Broken[g.Key] then return "stopped", T.Bad end
	end
	if not g.Auto and not g.Aim then return "needs aiming", T.Muted end
	if not AB.Allowed(g.Key) then return "off", T.Muted end
	local ready, soonest = 0, math.huge
	for _, ab in ipairs(g.Items) do
		if AB.Ready(ab) then ready += 1 else soonest = math.min(soonest, AB.Cooldown(ab)) end
	end
	if ready > 0 then return "ready", T.Good end
	if soonest < math.huge and soonest > 0 then return math.ceil(soonest) .. "s", T.Warn end
	return "not usable", T.Muted
end

--// ==========================================================
--// PAGE: TOWERS  (table + inspector)
--// ==========================================================
App.PT = App.NewPage("Towers", "Towers", "")
App.SetSort = U.Segmented(App.PT.Tools, { "Hash", "Name", "Level", "Stats" }, Cfg.Sort, function(v) Cfg.Sort = v Store.Save() Reg.Dirty = true end, 236, 1)
App.Search = U.Field(App.PT.Tools, "Search name or #hash", 180, 2)
App.Search:GetPropertyChangedSignal("Text"):Connect(function()
	App.Query = string.lower(App.Search.Text)
	Reg.Dirty = true
end)
App.ListArea = U.Frame({ Parent = App.PT.Body, Size = UDim2.fromScale(1, 1) })
App.Header = U.Frame({ Parent = App.ListArea, Position = UDim2.fromOffset(0, 8), Size = UDim2.new(1, 0, 0, 24) })
function App.Cell(parent, text, props)
	props = props or {}
	props.Parent = parent
	props.Text = text
	props.Font = props.Font or T.Regular
	props.TextSize = props.TextSize or 13
	props.TextColor3 = props.TextColor3 or T.Text
	props.Size = props.Size or UDim2.new(0, 60, 1, 0)
	return U.Text(props)
end
App.HeadCells = {}
for k, label in pairs({ Hash = "TOWER", Name = "", Level = "LEVEL", Health = "HEALTH", Src = "STATS", Act = "" }) do
	App.HeadCells[k] = App.Cell(App.Header, label, { Font = T.Bold, TextSize = 11, TextColor3 = T.Muted })
end
U.Line(App.ListArea, false, { Position = UDim2.fromOffset(16, 34), Size = UDim2.new(1, -32, 0, 1) })
App.Rows.List = U.Scroll(App.ListArea, { Position = UDim2.fromOffset(0, 36), Size = UDim2.new(1, 0, 1, -36) })
U.List(Enum.FillDirection.Vertical, 2, Enum.HorizontalAlignment.Center).Parent = App.Rows.List
U.Pad(6, 0, 10, 0).Parent = App.Rows.List
App.EmptyBox, App.EmptyTitle, App.EmptyBody = U.Empty(App.ListArea, "No towers yet", "Place a tower - Eleven reads the game's own tower list.", nil, 110)
App.EmptyBox.AnchorPoint = Vector2.new(0.5, 0.5)
App.EmptyBox.Position = UDim2.fromScale(0.5, 0.45)
App.EmptyBox.Size = UDim2.new(1, -60, 0, 110)

-- column layout; compact while the inspector is open
function App.PlaceCols(c, compact)
	c.Hash.Position = UDim2.fromOffset(18, 0)
	c.Hash.Size = UDim2.new(0, 70, 1, 0)
	c.Name.Position = UDim2.fromOffset(92, 0)
	c.Health.Visible = not compact
	c.Src.Visible = not compact
	if compact then
		c.Level.Position = UDim2.new(1, -86, 0, 0)
		c.Level.Size = UDim2.new(0, 70, 1, 0)
		c.Name.Size = UDim2.new(1, -92 - 94, 1, 0)
		c.Act.Visible = false
	else
		c.Act.Position = UDim2.new(1, -72, 0, 0)
		c.Act.Size = UDim2.new(0, 58, 1, 0)
		c.Src.Position = UDim2.new(1, -196, 0, 0)
		c.Src.Size = UDim2.new(0, 116, 1, 0)
		c.Health.Position = UDim2.new(1, -312, 0, 0)
		c.Health.Size = UDim2.new(0, 104, 1, 0)
		c.Level.Position = UDim2.new(1, -392, 0, 0)
		c.Level.Size = UDim2.new(0, 72, 1, 0)
		c.Name.Size = UDim2.new(1, -92 - 400, 1, 0)
		c.Act.Visible = true
	end
end
function App.NewRow()
	local r = {}
	r.Btn = U.Text({ Class = "TextButton", Text = "", BackgroundColor3 = T.White, BackgroundTransparency = 1, Size = UDim2.new(1, -16, 0, 40) })
	U.Corner(9).Parent = r.Btn
	r.Hash = U.Frame({ Parent = r.Btn })
	r.Dot = U.Frame({ Parent = r.Hash, BackgroundTransparency = 0, AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 0, 0.5, 0), Size = UDim2.fromOffset(8, 8) })
	U.Corner(UDim.new(1, 0)).Parent = r.Dot
	r.HashT = U.Text({ Parent = r.Hash, Font = T.Bold, TextSize = 13, Position = UDim2.fromOffset(15, 0), Size = UDim2.new(1, -15, 1, 0) })
	r.Name = App.Cell(r.Btn, "", { Font = T.Font, TextSize = 14 })
	r.Level = U.Frame({ Parent = r.Btn })
	r.LevelT = U.Text({
		Parent = r.Level, Text = "", Font = T.Bold, TextSize = 12, TextColor3 = T.Text, TextXAlignment = Enum.TextXAlignment.Center,
		BackgroundColor3 = T.White, BackgroundTransparency = 0.92, AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 0, 0.5, 0),
		Size = UDim2.fromOffset(0, 22), AutomaticSize = Enum.AutomaticSize.X, TextTruncate = Enum.TextTruncate.None,
	})
	U.Corner(6).Parent = r.LevelT
	U.Pad(0, 8, 0, 8).Parent = r.LevelT
	r.Health = U.Frame({ Parent = r.Btn })
	r.SetHp, r.HpBar = U.Progress(r.Health, { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 0, 0.5, 0), Size = UDim2.new(1, -42, 0, 5) })
	r.HpT = U.Text({ Parent = r.Health, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Right, AnchorPoint = Vector2.new(1, 0), Position = UDim2.fromScale(1, 0), Size = UDim2.new(0, 38, 1, 0) })
	r.Src = App.Cell(r.Btn, "", { TextSize = 12, TextColor3 = T.Sub })
	r.Act = U.Text({
		Class = "TextButton", Parent = r.Btn, Text = "View", Font = T.Font, TextSize = 12, TextColor3 = T.Text,
		TextXAlignment = Enum.TextXAlignment.Center, BackgroundColor3 = T.Raised, BackgroundTransparency = 1,
	})
	U.Corner(7).Parent = r.Act
	r.Cells = { Hash = r.Hash, Name = r.Name, Level = r.Level, Health = r.Health, Src = r.Src, Act = r.Act }
	r.Btn.MouseEnter:Connect(function()
		App.HoverRow = r
		App.Hover = r.Model
		App.PaintRow(r)
		Reg.Dirty = true
	end)
	r.Btn.MouseLeave:Connect(function()
		if App.HoverRow == r then App.HoverRow = nil end
		if App.Hover == r.Model then App.Hover = nil end
		App.PaintRow(r)
		Reg.Dirty = true
	end)
	r.Btn.MouseButton1Click:Connect(function() if r.Model then App.Inspect(r.Model) end end)
	r.Act.MouseButton1Click:Connect(function()
		if r.Model then
			App.Inspect(r.Model)
			App.Focus(r.Model)
		end
	end)
	return r
end
function App.PaintRow(r)
	local sel = r.Model ~= nil and r.Model == App.Sel
	local hover = App.HoverRow == r
	if sel then
		r.Btn.BackgroundColor3 = T.Accent
		r.Btn.BackgroundTransparency = 0.8
	else
		r.Btn.BackgroundColor3 = T.White
		r.Btn.BackgroundTransparency = hover and 0.95 or 1
	end
	r.Act.BackgroundTransparency = hover and 0 or 1
	r.Act.TextTransparency = hover and 0 or 1
end
function App.LevelText(lv)
	if lv == nil then return "–" end
	return (string.gsub(tostring(lv), "%s*|%s*", " · "))
end
function App.FillRow(r, e, i, compact)
	r.Model, r.Entry = e.M, e
	r.Btn.LayoutOrder = i
	r.Dot.BackgroundColor3 = e.Color
	local hs = e.Hash ~= nil and ("#" .. tostring(e.Hash)) or "—"
	if #hs > 9 then hs = string.sub(hs, 1, 8) .. "…" end
	r.HashT.Text = hs
	r.HashT.TextColor3 = e.Hash ~= nil and e.Color or T.Muted
	r.Name.Text = e.Name
	r.LevelT.Text = App.LevelText(e.Level)
	local okH, hp, max = pcall(Hash.Health, e.Obj, e.M)
	if okH and hp and max and max > 0 then
		local f = math.clamp(hp / max, 0, 1)
		r.HpBar.Visible = true
		r.SetHp(f, U.HealthColor(f))
		r.HpT.Text = math.floor(f * 100 + 0.5) .. "%"
	else
		r.HpBar.Visible = false
		r.HpT.Text = "–"
	end
	r.Src.Text = AB.StatText(e.Obj)
	App.PlaceCols(r.Cells, compact)
	App.PaintRow(r)
end
App.PlaceCols(App.HeadCells, false)

-- inspector pane
App.InspPane = U.Frame({ Parent = App.PT.Body, BackgroundColor3 = T.Side, BackgroundTransparency = 0, AnchorPoint = Vector2.new(1, 0), Position = UDim2.fromScale(1, 0), Size = UDim2.new(0, App.INSP, 1, 0), Visible = false })
U.Line(App.InspPane, true, { BackgroundTransparency = 0.92 })
App.InspScroll = U.Scroll(App.InspPane, { Position = UDim2.fromOffset(1, 0), Size = UDim2.new(1, -1, 1, 0) })
U.Pad(16, 16, 18, 16).Parent = App.InspScroll
U.List(Enum.FillDirection.Vertical, 12).Parent = App.InspScroll
App.InspX = U.Text({
	Class = "TextButton", Parent = App.InspPane, Text = "×", Font = T.Bold, TextSize = 16, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Center,
	BackgroundColor3 = T.Raised, BackgroundTransparency = 0, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 12), Size = UDim2.fromOffset(24, 24), ZIndex = 3, TextTruncate = Enum.TextTruncate.None,
})
U.Corner(UDim.new(1, 0)).Parent = App.InspX
App.InspX.MouseButton1Click:Connect(function() App.CloseInspector() end)

function App.SetSplit(open)
	local was = App.InspPane.Visible
	App.InspPane.Visible = open
	App.ListArea.Size = open and UDim2.new(1, -App.INSP, 1, 0) or UDim2.fromScale(1, 1)
	App.PlaceCols(App.HeadCells, open)
	if open and not was then
		App.InspPane.Position = UDim2.new(1, 40, 0, 0)
		U.Tween(App.InspPane, 0.3, { Position = UDim2.fromScale(1, 0) })
	end
end
function App.FindEntry(m)
	for _, x in ipairs(Reg.List) do if x.M == m then return x end end
	return nil
end
function App.Inspect(m)
	if not m or not m.Parent then return end
	App.Sel = m
	local e = App.FindEntry(m) or Reg.Entry(m, "picked", Hash.Snap[m])
	App.SelEntry = e
	App.SelHash = e.Hash
	App.SelPos = D.Pivot(m)
	App.SelSig = nil
	if Cfg.Page ~= "Towers" then App.Go("Towers") end
	App.SetSplit(true)
	App.RenderInspector(e)
	Reg.Dirty = true
end
function App.RenderInspector(e)
	local sig = table.concat({ tostring(e.Hash), e.Name, tostring(e.Level), tostring(e.Mine), e.Src, tostring(e.Blocked), tostring(App.InspDetails) }, "|")
	if sig == App.SelSig then return end
	App.SelSig = sig
	local m = e.M
	for _, c in ipairs(App.InspScroll:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
	-- header
	local head = U.Frame({ Parent = App.InspScroll, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 1 })
	U.List(Enum.FillDirection.Vertical, 10).Parent = head
	local top = U.Frame({ Parent = head, Size = UDim2.new(1, 0, 0, 48), LayoutOrder = 1 })
	U.Avatar(top, e.Hash ~= nil and "#" or "?", e.Color, 48)
	U.Text({ Parent = top, Text = e.Hash ~= nil and ("#" .. tostring(e.Hash)) or "No hash", Font = T.Black, TextSize = 22, TextColor3 = e.Hash ~= nil and e.Color or T.Sub, Position = UDim2.fromOffset(60, 0), Size = UDim2.new(1, -96, 0, 26) })
	U.Text({ Parent = top, Text = e.Name, Font = T.Bold, TextSize = 14, TextColor3 = T.Text, Position = UDim2.fromOffset(60, 27), Size = UDim2.new(1, -96, 0, 18) })
	local chips = U.Frame({ Parent = head, Size = UDim2.new(1, 0, 0, 24), LayoutOrder = 2 })
	U.List(Enum.FillDirection.Horizontal, 6).Parent = chips
	U.Chip(chips, "Level " .. App.LevelText(e.Level), T.Accent, 1)
	U.Chip(chips, e.Mine and "Yours" or (e.Owner and e.Owner.Name or "Owner unknown"), e.Mine and T.Good or T.Sub, 2)
	-- actions
	local acts = U.Frame({ Parent = App.InspScroll, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 2 })
	U.New("UIGridLayout", { CellSize = UDim2.new(0.5, -4, 0, 30), CellPadding = UDim2.fromOffset(8, 8), SortOrder = Enum.SortOrder.LayoutOrder, Parent = acts })
	U.Button(acts, App.Focused == m and "Camera back" or "Focus camera", "primary", function()
		if App.Focused and App.Focused == App.Sel then App.Unfocus() else App.Focus(App.Sel) end
		App.SelSig = nil
	end, nil, 1)
	U.Button(acts, "Copy hash", nil, function()
		if App.SelEntry and App.SelEntry.Hash ~= nil then U.Copy(tostring(App.SelEntry.Hash)) else App.Flash("This tower has no hash yet", T.Warn) end
	end, nil, 2)
	U.Button(acts, "Copy path", nil, function() if App.Sel then U.Copy(App.Sel:GetFullName()) end end, nil, 3)
	U.Button(acts, "Track folder", nil, function() App.TrackFolder(App.Sel) end, nil, 4)
	-- upgrade queue: pick the levels you want, Eleven buys them as soon as you can afford them
	App.InspQStatus = nil
	local lv = AR.ParseLevel(e.Level)
	if e.Mine and e.Hash ~= nil and lv then
		local qp = U.Panel(App.InspScroll, 3, 4, 14)
		U.Section(qp, "Upgrade queue", 0)
		local q = UQ.Find(e.Hash)
		if not (App.QFor ~= nil and Hash.Same(App.QFor, e.Hash)) then
			App.QFor = e.Hash
			App.QTarget = q and table.clone(q.Target) or nil
		end
		local target = App.QTarget or {}
		for p = 1, #lv do target[p] = math.max(target[p] or (q and q.Target[p]) or lv[p], lv[p]) end
		App.QTarget = target
		for p = 1, #lv do
			local row = U.Frame({ Parent = qp, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = p })
			U.Text({ Parent = row, Text = "Path " .. p, Font = T.Regular, TextSize = 13, TextColor3 = T.Sub, Size = UDim2.new(0, 60, 1, 0) })
			local right = U.Frame({ Parent = row, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, 0), Size = UDim2.new(1, -60, 1, 0) })
			U.List(Enum.FillDirection.Horizontal, 6, Enum.HorizontalAlignment.Right, Enum.VerticalAlignment.Center).Parent = right
			U.Text({ Parent = right, Text = tostring(lv[p]) .. "  →", Font = T.Regular, TextSize = 13, TextColor3 = T.Muted, Size = UDim2.fromOffset(0, 30), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = 1 })
			local val
			local function show() val.Text = tostring(target[p]) val.TextColor3 = target[p] > lv[p] and T.AccentHi or T.Text end
			U.Button(right, "-", nil, function() target[p] = math.max(lv[p], target[p] - 1) show() end, 30, 2)
			val = U.Text({ Parent = right, Text = "", Font = T.Bold, TextSize = 15, TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.fromOffset(26, 30), LayoutOrder = 3 })
			U.Button(right, "+", nil, function() target[p] = math.min(lv[p] + 10, target[p] + 1) show() end, 30, 4)
			show()
		end
		local qa = U.Frame({ Parent = qp, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 10 })
		U.List(Enum.FillDirection.Horizontal, 8).Parent = qa
		U.Button(qa, q and "Update" or "Add to queue", "primary", function()
			local ok, res = UQ.Add(App.SelEntry, App.QTarget or {})
			if ok then
				App.Flash((res == "updated" and "Changed: " or "Queued: ") .. e.Name .. " #" .. tostring(e.Hash) .. " to " .. UQ.Text(UQ.Find(e.Hash).Target), T.Good)
			else
				App.Flash(res, T.Warn)
			end
			App.SelSig = nil
			if App.SelEntry then App.RenderInspector(App.SelEntry) end
		end, nil, 1)
		if q then
			U.Button(qa, "Remove", "danger", function()
				UQ.Remove(e.Hash)
				App.QTarget = nil
				App.Flash("Took " .. e.Name .. " #" .. tostring(e.Hash) .. " off the upgrade queue", T.Sub)
				App.SelSig = nil
				if App.SelEntry then App.RenderInspector(App.SelEntry) end
			end, nil, 2)
		end
		App.InspQStatus = U.Text({ Parent = qp, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 11 })
	end
	-- live stats (updated twice a second by App.UpdateInspStats)
	local st = U.Panel(App.InspScroll, 4, 2, 14)
	U.Section(st, "Live", 0)
	App.InspDmg = U.KV(st, "Damage dealt", "", 1)
	App.InspCash = U.KV(st, "Cash earned", "", 2)
	App.InspHeal = U.KV(st, "Healing done", "", 3)
	App.InspHp = U.KV(st, "Health", "", 4)
	App.InspAbil = {}
	for i, a in ipairs(AB.List(e.Obj)) do
		local v = U.KV(st, a.Name, "", 10 + i)
		table.insert(App.InspAbil, { Label = v, Ab = a.Ab, Auto = a.Auto })
	end
	App.UpdateInspStats(e)
	local info = U.Panel(App.InspScroll, 5, 2, 14)
	U.Section(info, "Info", 0)
	U.KV(info, "Hash", e.Hash ~= nil and tostring(e.Hash) or "–", 1)
	U.KV(info, "Found by", e.Src, 2)
	U.KV(info, "Level", App.LevelText(e.Level), 3)
	U.KV(info, "Owner", e.Mine and "You" or (e.Owner and e.Owner.Name or "–"), 4, e.Mine and T.Good or nil)
	U.KV(info, "Folder", m.Parent and m.Parent.Name or "–", 5)
	-- details (collapsed by default)
	local tog = U.Button(App.InspScroll, App.InspDetails and "Hide details" or "Show details", "ghost", function()
		App.InspDetails = not App.InspDetails
		App.SelSig = nil
		if App.SelEntry then App.RenderInspector(App.SelEntry) end
	end, nil, 6)
	tog.Size = UDim2.new(1, 0, 0, 30)
	if App.InspDetails then
		local attrs = U.Panel(App.InspScroll, 7, 2, 14)
		U.Section(attrs, "Attributes", 0)
		local any = false
		for k, v in pairs(m:GetAttributes()) do
			any = true
			U.KV(attrs, k, U.Esc(U.Fmt(v)), nil, Hash.KeyLike(k) and T.AccentHi or nil)
		end
		for _, c in ipairs(m:GetChildren()) do
			if c:IsA("ValueBase") then
				any = true
				local ok, v = pcall(function() return c.Value end)
				U.KV(attrs, c.Name, U.Esc(ok and U.Fmt(v) or "?"), nil, Hash.KeyLike(c.Name) and T.AccentHi or nil)
			end
		end
		if not any then U.KV(attrs, "None", "") end
		local obj = e.Obj
		if obj then
			local og = U.Panel(App.InspScroll, 8, 2, 14)
			U.Section(og, "Client object", 0)
			local n = 0
			for k, v in next, obj do
				n += 1
				if n > 24 then U.KV(og, "…", "") break end
				U.KV(og, U.Esc(tostring(k)), U.Esc(U.Fmt(v)))
			end
		end
		local path = U.Panel(App.InspScroll, 9, 6, 14)
		U.Section(path, "Path", 0)
		U.Text({ Parent = path, Text = m:GetFullName(), Font = T.Mono, TextSize = 11, TextColor3 = T.Sub, TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 14), LayoutOrder = 1 })
	end
end
function App.UpdateInspStats(e)
	if not (e and App.InspDmg and App.InspDmg.Parent) then return end
	if App.InspQStatus and App.InspQStatus.Parent then
		local q, i = UQ.Find(e.Hash)
		App.InspQStatus.Text = q and string.format("Number %d in the queue, to %s  ·  %s%s", i, UQ.Text(q.Target), q.Why or "waiting", Cfg.UpgradeQueue and "" or " (queue is paused)")
			or "Not queued. Pick the levels you want and Eleven buys them as soon as you can afford them."
	end
	local d, c, h = AB.Num(e.Obj, "DamageDealt"), AB.Num(e.Obj, "CashEarned"), AB.Num(e.Obj, "HealingDealt")
	App.InspDmg.Text = d and U.Short(d) or "–"
	App.InspCash.Text = c and ("$" .. U.Short(c)) or "–"
	App.InspHeal.Text = h and U.Short(h) or "–"
	local okH, hp, max = pcall(Hash.Health, e.Obj, e.M)
	if okH and hp then
		App.InspHp.Text = (max and max > 0) and (U.Short(hp) .. " / " .. U.Short(max)) or U.Short(hp)
		App.InspHp.TextColor3 = (max and max > 0) and U.HealthColor(hp / max) or T.Text
	else
		App.InspHp.Text = "–"
	end
	for _, x in ipairs(App.InspAbil or {}) do
		if not x.Auto then
			x.Label.Text = "needs aiming"
			x.Label.TextColor3 = T.Muted
		elseif AB.Ready(x.Ab) then
			x.Label.Text = "ready"
			x.Label.TextColor3 = T.Good
		else
			local cd = AB.Cooldown(x.Ab)
			x.Label.Text = cd > 0 and ("ready in " .. math.ceil(cd) .. "s") or "not usable right now"
			x.Label.TextColor3 = T.Warn
		end
	end
end
function App.CloseInspector()
	App.Sel = nil
	App.SelEntry = nil
	App.SelSig = nil
	App.SetSplit(false)
	App.Unfocus()
	Reg.Dirty = true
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
--// PAGE: LOADOUT
--// ==========================================================
App.PL = App.ScrollPage("Loadout", "Loadout", "Your towers. Switch off the ones auto-replace should leave alone.")
U.Button(App.PL.Tools, "All off", nil, function()
	for _, n in ipairs(AR.Loadout) do AR.SetAllowed(n, false) end
	App.RenderLoadout()
end, nil, 3)
U.Button(App.PL.Tools, "All on", nil, function()
	for _, n in ipairs(AR.Loadout) do AR.SetAllowed(n, true) end
	App.RenderLoadout()
end, nil, 2)
U.Button(App.PL.Tools, "Refresh", "primary", function()
	AR.LoadoutSig, AR.MemAt = nil, nil
	task.spawn(function()
		AR.ScanLoadout()
		App.Flash(#AR.Loadout > 0 and ("Loadout: " .. U.Plural(#AR.Loadout, "tower")) or "Couldn't find your loadout - add towers by name", #AR.Loadout > 0 and T.Good or T.Warn)
	end)
end, nil, 1)
do
	local sc = App.PL.Scroll
	local top = U.Panel(sc, 1, 10)
	local srcRow = U.Frame({ Parent = top, Size = UDim2.new(1, 0, 0, 24), LayoutOrder = 1 })
	U.Text({ Parent = srcRow, Text = "Found from", Font = T.Regular, TextSize = 13, TextColor3 = T.Sub, Size = UDim2.new(0, 90, 1, 0) })
	App.LoadoutFrom = U.Text({ Parent = srcRow, Text = "", Font = T.Font, TextSize = 13, TextColor3 = T.Text, Position = UDim2.fromOffset(92, 0), Size = UDim2.new(1, -92, 1, 0) })
	local addRow = U.Frame({ Parent = top, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 2 })
	local field = U.Field(addRow, "Missing one? Type its name and press Enter", 200)
	field.Size = UDim2.new(1, -80, 0, 30)
	local function addName()
		local name = string.gsub(field.Text, "^%s*(.-)%s*$", "%1")
		if name == "" then return end
		field.Text = ""
		for _, n in ipairs(Cfg.LoadoutExtra) do if AR.Key(n) == AR.Key(name) then return end end
		table.insert(Cfg.LoadoutExtra, name)
		Store.Save()
		AR.LoadoutSig = nil
		task.spawn(AR.ScanLoadout)
		App.Flash("Added " .. name .. " to your loadout", T.Good)
	end
	local addB = U.Button(addRow, "Add", nil, addName, 72)
	addB.AnchorPoint = Vector2.new(1, 0)
	addB.Position = UDim2.new(1, 0, 0, 0)
	field.FocusLost:Connect(function(enter) if enter then U.Safe("loadout add", addName) end end)
	U.Section(sc, "Auto-replace these towers", 2)
	App.LoadoutGrid = U.Frame({ Parent = sc, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 3 })
	U.New("UIGridLayout", { Parent = App.LoadoutGrid, CellSize = UDim2.new(0.333, -8, 0, 64), CellPadding = UDim2.fromOffset(12, 12), SortOrder = Enum.SortOrder.LayoutOrder })
	App.LoadoutRows = {}
end
function App.RenderLoadout()
	for _, r in ipairs(App.LoadoutRows) do r:Destroy() end
	App.LoadoutRows = {}
	local grid = App.LoadoutGrid
	if #AR.Loadout == 0 then
		local c = U.Card(grid, 1, { AutomaticSize = Enum.AutomaticSize.None })
		U.Text({ Parent = c, Text = "No towers yet - press Refresh in a match, or add them by name", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, TextWrapped = true, Position = UDim2.fromOffset(14, 0), Size = UDim2.new(1, -28, 1, 0) })
		table.insert(App.LoadoutRows, c)
		return
	end
	local counts = {}
	for _, e in ipairs(Reg.List) do if e.Mine and e.Name then counts[AR.Key(e.Name)] = (counts[AR.Key(e.Name)] or 0) + 1 end end
	for i, name in ipairs(AR.Loadout) do
		local placed = counts[AR.Key(name)] or 0
		local custom = false
		for _, n in ipairs(Cfg.LoadoutExtra) do if AR.Key(n) == AR.Key(name) then custom = true end end
		local c = U.Card(grid, i, { AutomaticSize = Enum.AutomaticSize.None })
		local av = App.TowerIcon(c, name, 40, { Position = UDim2.new(0, 12, 0.5, -20) })
		av.Name = "Avatar"
		U.Text({ Parent = c, Text = name, Font = T.Bold, TextSize = 14, TextColor3 = T.Text, Position = UDim2.fromOffset(60, 13), Size = UDim2.new(1, -116, 0, 18) })
		U.Text({
			Parent = c, Text = (placed > 0 and (placed .. " placed") or "none placed") .. (custom and "  ·  added by you" or ""),
			Font = T.Regular, TextSize = 12, TextColor3 = placed > 0 and T.Sub or T.Muted, Position = UDim2.fromOffset(60, 32), Size = UDim2.new(1, -116, 0, 16),
		})
		local holder = U.Frame({ Parent = c, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -14, 0.5, 0), Size = UDim2.fromOffset(40, 22) })
		U.Switch(holder, AR.Allowed(name), function(v)
			AR.SetAllowed(name, v)
			App.Flash(name .. (v and " will be auto-replaced" or " won't be auto-replaced"), v and T.Good or T.Sub)
		end)
		if custom then
			local x = U.Text({
				Class = "TextButton", Parent = c, Text = "×", Font = T.Bold, TextSize = 13, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Center,
				BackgroundColor3 = T.Raised, BackgroundTransparency = 0, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -6, 0, 6),
				Size = UDim2.fromOffset(18, 18), TextTruncate = Enum.TextTruncate.None,
			})
			U.Corner(UDim.new(1, 0)).Parent = x
			x.MouseButton1Click:Connect(function()
				for j = #Cfg.LoadoutExtra, 1, -1 do if AR.Key(Cfg.LoadoutExtra[j]) == AR.Key(name) then table.remove(Cfg.LoadoutExtra, j) end end
				Store.Save()
				AR.LoadoutSig = nil
				task.spawn(AR.ScanLoadout)
			end)
		end
		table.insert(App.LoadoutRows, c)
	end
end
App.PageUpdate.Loadout = function()
	App.LoadoutFrom.Text = AR.LoadoutBusy and "Scanning..." or tostring(AR.LoadoutFrom)
	local counts = {}
	for _, e in ipairs(Reg.List) do if e.Mine and e.Name then counts[AR.Key(e.Name)] = (counts[AR.Key(e.Name)] or 0) + 1 end end
	local parts = {}
	for _, n in ipairs(AR.Loadout) do table.insert(parts, n .. "=" .. tostring(counts[AR.Key(n)] or 0)) end
	local sig = table.concat(parts, ",")
	if sig ~= App.LoadoutCountSig then
		App.LoadoutCountSig = sig
		App.RenderLoadout()
	end
end

--// ==========================================================
--// PAGE: AUTO-REPLACE
--// ==========================================================
App.PA = App.ScrollPage("Auto-replace", "Auto-replace", "Puts your towers back when they die, then upgrades them back.")
do
	local sc = App.PA.Scroll
	local hero = U.Panel(sc, 1, 14)
	local _, slot = U.OptionRow(hero, "Replace towers that die", "Places the same tower on the same spot again, the moment the game allows it.", 1, 44)
	App.BindSwitch("AutoReplace", (U.Switch(slot, Cfg.AutoReplace, function(v) App.SetOption("AutoReplace", v, true) end)))
	local stats = U.Frame({ Parent = hero, Size = UDim2.new(1, 0, 0, 58), LayoutOrder = 2 })
	U.New("UIGridLayout", { Parent = stats, CellSize = UDim2.new(0.25, -6, 0, 58), CellPadding = UDim2.fromOffset(8, 8), SortOrder = Enum.SortOrder.LayoutOrder })
	App.ARStat = {}
	for i, k in ipairs({ "Replaced", "Upgrades", "Died", "Sold" }) do
		local c = U.Frame({ Parent = stats, BackgroundColor3 = T.Raised, BackgroundTransparency = 0.4, LayoutOrder = i })
		U.Corner(10).Parent = c
		App.ARStat[k] = U.Text({ Parent = c, Text = "0", Font = T.Black, TextSize = 20, TextColor3 = T.Text, Position = UDim2.fromOffset(12, 8), Size = UDim2.new(1, -24, 0, 24) })
		U.Text({ Parent = c, Text = k == "Upgrades" and "Re-upgrades" or k, Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Position = UDim2.fromOffset(12, 32), Size = UDim2.new(1, -24, 0, 16) })
	end

	local opts = U.Panel(sc, 2, 10)
	U.Section(opts, "Options", 0)
	App.OptionSwitch(opts, "Re-upgrade to its old level", "Follows the upgrade path you took on the old tower. Waits for cash as long as it takes.", "ReUpgrade", 1)
	U.Divider(opts, 2)
	App.OptionSwitch(opts, "Replace towers I sell", "Off: a tower you sell stays gone. On: it's placed again too.", "ReplaceSold", 3)

	local wait = U.Panel(sc, 3, 8)
	local _, wslot = U.Section(wait, "Waiting", 0, true)
	U.Button(wslot, "Clear", "danger", function()
		local n = #AR.Queue
		for _, q in ipairs(AR.Queue) do q.Cancelled = true end
		AR.Queue = {}
		App.Flash(n > 0 and ("Cleared " .. U.Plural(n, "waiting tower")) or "Nothing is waiting", T.Sub)
	end, 64)
	U.Button(wslot, "Retry now", nil, function()
		for _, q in ipairs(AR.Queue) do q.Next = 0 end
		App.Flash(#AR.Queue > 0 and ("Retrying " .. U.Plural(#AR.Queue, "waiting tower")) or "Nothing is waiting", T.Sub)
	end)
	App.ARList = U.Frame({ Parent = wait, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 1 })
	U.List(Enum.FillDirection.Vertical, 4).Parent = App.ARList
	App.ARRows = {}

	local setup = U.Panel(sc, 4, 4)
	U.Section(setup, "Setup", 0)
	App.ARFormat = U.KV(setup, "Placement format", "", 1)
	App.ARSell = U.KV(setup, "Sell detection", "", 2)
	App.ARGame = U.KV(setup, "Game checks", "", 3)
end
function App.RenderARList(work)
	for _, r in ipairs(App.ARRows) do r:Destroy() end
	App.ARRows = {}
	if #work == 0 then
		local f = U.Empty(App.ARList, "Nothing waiting", Cfg.AutoReplace and "All your towers are standing." or "Auto-replace is off.", 1, 92)
		table.insert(App.ARRows, f)
		return
	end
	for i, w in ipairs(work) do
		local r = U.Frame({ Parent = App.ARList, BackgroundColor3 = T.Raised, BackgroundTransparency = 0.5, Size = UDim2.new(1, 0, 0, 40), LayoutOrder = i })
		U.Corner(9).Parent = r
		local col = w.Busy and T.Accent or T.Warn
		local dot = U.Frame({ Parent = r, BackgroundColor3 = col, BackgroundTransparency = 0, Position = UDim2.new(0, 14, 0.5, -4), Size = UDim2.fromOffset(8, 8) })
		U.Corner(UDim.new(1, 0)).Parent = dot
		U.Text({ Parent = r, Text = w.Name, Font = T.Bold, TextSize = 13, TextColor3 = T.Text, Position = UDim2.fromOffset(32, 0), Size = UDim2.new(0.4, -32, 1, 0) })
		U.Text({ Parent = r, Text = w.Why, Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Right, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -14, 0, 0), Size = UDim2.new(0.6, -14, 1, 0) })
		table.insert(App.ARRows, r)
	end
end
App.PageUpdate["Auto-replace"] = function()
	App.ARStat.Replaced.Text = tostring(AR.Stats.Replaced)
	App.ARStat.Upgrades.Text = tostring(AR.Stats.Upgrades)
	App.ARStat.Died.Text = tostring(AR.Stats.Died)
	App.ARStat.Sold.Text = tostring(AR.Stats.Sold)
	local work = App.ARWork()
	local parts = {}
	for _, w in ipairs(work) do table.insert(parts, w.Name .. ":" .. w.Why) end
	local sig = table.concat(parts, "|") .. tostring(Cfg.AutoReplace)
	if sig ~= App.ARSig then
		App.ARSig = sig
		App.RenderARList(work)
	end
	App.ARFormat.Text = AR.Tpl and (AR.TplSaved and "Remembered from last time" or "Learned") or "Place one tower by hand"
	App.ARFormat.TextColor3 = AR.Tpl and T.Good or T.Warn
	App.ARSell.Text = AR.Hooked() and "Watching sell calls" or "Unavailable - low health only"
	App.ARSell.TextColor3 = AR.Hooked() and T.Good or T.Warn
	App.ARGame.Text = AR.GameMods and "Using the game's own checks" or "Not found - guessing"
	App.ARGame.TextColor3 = AR.GameMods and T.Good or T.Muted
end

--// ==========================================================
--// PAGE: ABILITIES
--// ==========================================================
App.PB = App.ScrollPage("Abilities", "Abilities", "Fires your towers' abilities the moment they're ready, aimed ones too.")
do
	local sc = App.PB.Scroll
	local hero = U.Panel(sc, 1, 10)
	local _, slot = U.OptionRow(hero, "Use abilities automatically", "Uses each ability as soon as it's off cooldown and you can afford it.", 1, 44)
	App.BindSwitch("AutoAbility", (U.Switch(slot, Cfg.AutoAbility, function(v) App.SetOption("AutoAbility", v, true) end)))
	App.OptionSwitch(hero, "Chain the same ability", "Towers with the same ability take turns over its cooldown, so the effect never drops.", "ChainAbilities", 2)
	App.ABCount = U.Text({ Parent = hero, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 3 })
	local list = U.Panel(sc, 2, 4)
	U.Section(list, "Your towers' abilities", 0)
	App.ABList = U.Frame({ Parent = list, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 1 })
	U.List(Enum.FillDirection.Vertical, 4).Parent = App.ABList
	App.ABRows, App.ABSig = {}, nil
end
function App.RenderAbilities(groups)
	for _, x in ipairs(App.ABRows) do x.Row:Destroy() end
	App.ABRows = {}
	if #groups == 0 then
		local f = U.Empty(App.ABList, "No abilities yet", "None of your towers have an ability right now.", 1, 92)
		table.insert(App.ABRows, { Row = f })
		return
	end
	for i, g in ipairs(groups) do
		local aimable = g.Aim and g.Aim ~= "manual"
		local taught = aimable and AA.Tpl(g.Key) ~= nil
		local teaching = aimable and AA.Teaching and AA.Teaching.Key == g.Key
		local tall = taught and not teaching
		local r = U.Frame({ Parent = App.ABList, BackgroundColor3 = T.Raised, BackgroundTransparency = 0.5, Size = UDim2.new(1, 0, 0, tall and 86 or 48), LayoutOrder = i })
		r.Name = "Ability_" .. g.Key
		U.Corner(10).Parent = r
		App.TowerIcon(r, g.Tower, 30, { Position = UDim2.fromOffset(10, 9) })
		U.Text({ Parent = r, Text = g.Name, Font = T.Bold, TextSize = 13, TextColor3 = (g.Auto or taught) and T.Text or T.Sub, Position = UDim2.fromOffset(50, 7), Size = UDim2.new(1, -290, 0, 17) })
		local sub = U.Text({ Parent = r, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Position = UDim2.fromOffset(50, 25), Size = UDim2.new(1, -290, 0, 15) })
		local right = U.Frame({ Parent = r, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 9), Size = UDim2.fromOffset(260, 30) })
		U.List(Enum.FillDirection.Horizontal, 10, Enum.HorizontalAlignment.Right, Enum.VerticalAlignment.Center).Parent = right
		local pill = U.Pill(right, "", T.Sub, 1)
		local key = g.Key
		if aimable and teaching then
			U.Button(right, "Cancel", "ghost", function()
				AA.StopTeach("cancelled")
				App.AimTaught(false, "Stopped teaching " .. g.Name .. ".")
			end, nil, 2)
		elseif aimable and not taught then
			U.Button(right, "Teach", "primary", function() App.AimTeach(g) end, nil, 2)
		end
		if g.Auto or taught then
			U.Switch(right, AB.Allowed(key), function(v)
				AB.SetAllowed(key, v)
				App.Flash(g.Name .. (v and " will be used automatically" or " won't be used automatically"), v and T.Good or T.Sub)
			end)
		end
		if tall then
			-- where it aims, and teaching it again
			local line = U.Frame({ Parent = r, Position = UDim2.new(0, 50, 0, 48), Size = UDim2.new(1, -62, 0, 28) })
			U.List(Enum.FillDirection.Horizontal, 8, nil, Enum.VerticalAlignment.Center).Parent = line
			U.Text({ Parent = line, Text = "Aim at", Font = T.Font, TextSize = 12, TextColor3 = T.Sub, Size = UDim2.fromOffset(42, 28), LayoutOrder = 1 })
			local labels, byLabel = {}, {}
			for _, m in ipairs(AA.MODES[g.Aim] or {}) do
				table.insert(labels, m[2])
				byLabel[m[2]] = m[1]
			end
			U.Segmented(line, labels, AA.ModeLabel(g.Aim, AA.ModeOf(key, g.Aim)), function(v)
				AA.SetMode(key, byLabel[v])
				App.Flash(g.Name .. " aims at: " .. v, T.Accent)
			end, math.max(120, #labels * 108), 2)
			U.Button(line, "Teach again", "ghost", function() App.AimTeach(g) end, nil, 3)
		end
		table.insert(App.ABRows, { Row = r, Sub = sub, Pill = pill, Key = g.Key })
	end
end
-- start teaching an aimed ability: the window gets out of the way while you aim
function App.AimTeach(g)
	if AJ.Teaching then App.Flash("Finish teaching auto join first", T.Warn) return end
	local ok, why = AA.Teach(g)
	if not ok then App.Flash(tostring(why), T.Warn) return end
	if not Hash.InstallSpy() then Con.Log("INFO", "no remote hook: teaching " .. g.Name .. " will learn the spot you click") end
	App.ABSig = nil
	if not App.Minimized then App.AimMin = true App.Minimize() end
	App.Flash("Teaching " .. g.Name .. ": use it now on any " .. g.Tower .. " and aim it where you normally would.", T.Accent)
end
-- teaching ended (learned, or not): say so and bring the window back
function App.AimTaught(ok, msg)
	App.ABSig = nil
	if App.AimMin then
		App.AimMin = nil
		if App.Minimized then App.Restore() end
	end
	if msg then App.Flash(msg, ok and T.Good or T.Warn) end
	pcall(App.Go, "Abilities")
end
App.PageUpdate.Abilities = function()
	local groups = AB.Collect()
	local keys = {}
	for _, g in ipairs(groups) do
		table.insert(keys, g.Key .. (g.Auto and "+" or "-") .. (AA.Tpl(g.Key) and "t" or "") .. (AA.Teaching and AA.Teaching.Key == g.Key and "T" or ""))
	end
	local sig = table.concat(keys, "|")
	if sig ~= App.ABSig then
		App.ABSig = sig
		App.RenderAbilities(groups)
	end
	local byKey = {}
	for _, g in ipairs(groups) do byKey[g.Key] = g end
	for _, x in ipairs(App.ABRows) do
		local g = x.Key and byKey[x.Key]
		if g and x.Sub then
			local gap = (g.Auto or g.Aim) and AB.ChainGap(g)
			local txt = g.Tower .. "  ·  " .. U.Plural(#g.Items, "tower")
			if g.Aim == "manual" then
				txt ..= "  ·  moves or turns the tower, so Eleven leaves it to you"
			elseif g.Aim and AA.Teaching and AA.Teaching.Key == g.Key then
				txt ..= "  ·  use it now on any " .. g.Tower .. " and aim it"
			elseif g.Aim and not AA.Tpl(g.Key) then
				txt ..= "  ·  aimed " .. (g.Aim == "path" and "at the path" or (g.Aim == "ground" and "at the ground" or ("at " .. (g.Aim == "enemy" and "an enemy" or "a tower")))) .. ": teach it once"
			elseif g.Aim and AA.Broken[g.Key] then
				txt ..= "  ·  stopped: " .. AA.Broken[g.Key]
			elseif g.Aim and Cfg.AutoAbility and AA.Why[g.Key] then
				txt ..= "  ·  waiting: " .. AA.Why[g.Key]
			elseif gap then
				txt ..= (AB.FullCd[g.Key] or 0) > 0 and ("  ·  chained, one every " .. math.ceil(gap) .. "s") or "  ·  chained"
			end
			if g.Aim and AA.Tpl(g.Key) and AA.Tpl(g.Key).Click and not AA.Broken[g.Key] then txt ..= "  ·  clicks for you" end
			x.Sub.Text = txt
			local st, col = App.AbilityState(g)
			U.SetPill(x.Pill, st, col)
		end
	end
	local any, ready, soon = App.NextAbility()
	local nextTxt = (any and soon < math.huge and soon > 0 and ready == 0) and ("  ·  next ready in " .. math.ceil(soon) .. "s") or (ready > 0 and ("  ·  " .. ready .. " ready now") or "")
	App.ABCount.Text = AB.Used .. " used this session" .. (AA.Shots > 0 and (", " .. AA.Shots .. " of them aimed") or "") .. (Cfg.AutoAbility and nextTxt or "")
end

--// ==========================================================
--// PAGE: UPGRADES (the upgrade queue)
--// ==========================================================
App.PUQ = App.ScrollPage("Upgrades", "Upgrade queue", "Upgrades bought as soon as you can afford them.")
do
	local sc = App.PUQ.Scroll
	local hero = U.Panel(sc, 1, 10)
	local _, slot = U.OptionRow(hero, "Buy queued upgrades", "Top of the list first, one level at a time. Replacing dead towers always goes first.", 1, 44)
	App.BindSwitch("UpgradeQueue", (U.Switch(slot, Cfg.UpgradeQueue, function(v) App.SetOption("UpgradeQueue", v, true) end)))
	App.UQCount = U.Text({ Parent = hero, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 2 })
	local list = U.Panel(sc, 2, 4)
	local _, qslot = U.Section(list, "Queue", 0, true)
	U.Button(qslot, "Clear", "ghost", function()
		if #UQ.List == 0 then return end
		local n = #UQ.List
		UQ.List = {}
		App.QTarget = nil
		App.SelSig = nil
		App.Flash("Cleared the upgrade queue (" .. U.Plural(n, "tower") .. ")", T.Sub)
	end, nil, 1)
	App.UQList = U.Frame({ Parent = list, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 1 })
	U.List(Enum.FillDirection.Vertical, 4).Parent = App.UQList
	App.UQRows, App.UQSig = {}, nil
	local how = U.Panel(sc, 3, 6)
	U.Section(how, "Adding a tower", 0)
	U.Text({ Parent = how, Text = "Open one of your towers on the Towers page, pick the level you want on each path under Upgrade queue, then press Add to queue. A tower that's sold or dies leaves the queue.",
		Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 1 })
end
function App.RenderUpgradeQueue()
	for _, x in ipairs(App.UQRows) do x.Row:Destroy() end
	App.UQRows = {}
	if #UQ.List == 0 then
		local f = U.Empty(App.UQList, "Nothing queued", "Open a tower on the Towers page and add it from there.", 1, 92)
		table.insert(App.UQRows, { Row = f })
		return
	end
	for i, q in ipairs(UQ.List) do
		local r = U.Frame({ Parent = App.UQList, BackgroundColor3 = T.Raised, BackgroundTransparency = 0.5, Size = UDim2.new(1, 0, 0, 48), LayoutOrder = i })
		U.Corner(10).Parent = r
		U.Avatar(r, tostring(i), T.HashColor(q.Hash), 30, { Position = UDim2.new(0, 10, 0.5, -15) })
		U.Text({ Parent = r, Text = q.Name .. "  #" .. tostring(q.Hash), Font = T.Bold, TextSize = 13, TextColor3 = T.Text, Position = UDim2.fromOffset(50, 7), Size = UDim2.new(1, -260, 0, 17) })
		local sub = U.Text({ Parent = r, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Position = UDim2.fromOffset(50, 25), Size = UDim2.new(1, -260, 0, 15) })
		local right = U.Frame({ Parent = r, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -10, 0.5, 0), Size = UDim2.fromOffset(200, 30) })
		U.List(Enum.FillDirection.Horizontal, 6, Enum.HorizontalAlignment.Right, Enum.VerticalAlignment.Center).Parent = right
		local h = q.Hash
		local function moveBy(d)
			local _, at = UQ.Find(h)
			if at then UQ.Move(at, d) end
			App.UQSig = nil
			pcall(App.PageUpdate.Upgrades)
		end
		if i > 1 then U.Button(right, "Up", "ghost", function() moveBy(-1) end, 40, 1) end
		if i < #UQ.List then U.Button(right, "Down", "ghost", function() moveBy(1) end, 52, 2) end
		U.Button(right, "Remove", "danger", function()
			UQ.Remove(h)
			App.SelSig = nil
			App.UQSig = nil
			pcall(App.PageUpdate.Upgrades)
		end, 70, 3)
		table.insert(App.UQRows, { Row = r, Sub = sub, Q = q })
	end
end
App.PageUpdate.Upgrades = function()
	local keys = {}
	for _, q in ipairs(UQ.List) do table.insert(keys, tostring(q.Hash)) end
	local sig = table.concat(keys, "|")
	if sig ~= App.UQSig then
		App.UQSig = sig
		App.RenderUpgradeQueue()
	end
	for _, x in ipairs(App.UQRows) do
		local q = x.Q
		if q and x.Sub then
			local cur = AR.FindByHash(q.Hash)
			x.Sub.Text = string.format("%s  →  %s  ·  %s", cur and App.LevelText(cur.Level) or "?", UQ.Text(q.Target), Cfg.UpgradeQueue and (q.Why or "waiting") or "paused")
		end
	end
	App.UQCount.Text = U.Plural(UQ.Bought, "level") .. " bought from the queue this match" .. (Cfg.UpgradeQueue and "" or "  ·  paused")
end

--// ==========================================================
--// PAGE: STRATEGY (recorder)
--// ==========================================================
App.PSR = App.ScrollPage("Macro", "Macro", "Record a match, then play it back.")
App.TagPill(App.PSR.Bar, "BETA", 22 + U.TextWidth("Macro", 19, T.Black) + 8, 24, 2)
do
	local sc = App.PSR.Scroll
	local hero = U.Panel(sc, 1, 10)
	local top = U.Frame({ Parent = hero, Size = UDim2.new(1, 0, 0, 40), LayoutOrder = 1 })
	App.SRDot = U.Frame({ Parent = top, BackgroundColor3 = T.Muted, BackgroundTransparency = 0, Position = UDim2.fromOffset(0, 5), Size = UDim2.fromOffset(10, 10) })
	U.Corner(UDim.new(1, 0)).Parent = App.SRDot
	App.SRTitle = U.Text({ Parent = top, Text = "Not recording", Font = T.Bold, TextSize = 14, TextColor3 = T.Text, Position = UDim2.fromOffset(18, 0), Size = UDim2.new(1, -300, 0, 20), TextTruncate = Enum.TextTruncate.AtEnd })
	App.SRSub = U.Text({ Parent = top, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Position = UDim2.fromOffset(18, 21), Size = UDim2.new(1, -300, 0, 16), TextTruncate = Enum.TextTruncate.AtEnd })
	local right = U.Frame({ Parent = top, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, 4), Size = UDim2.fromOffset(290, 30) })
	U.List(Enum.FillDirection.Horizontal, 8, Enum.HorizontalAlignment.Right, Enum.VerticalAlignment.Center).Parent = right
	App.SRName = U.Field(right, "Name (optional)", 180, 1)
	App.SRRec = U.Button(right, "Record", "primary", function()
		if Live.Lobby then App.Flash("Join a match first: recording happens in a match", T.Warn) return end
		if SR.Playing() then App.Flash("Stop the replay first", T.Warn) return end
		if not AR.Hooked() then App.Flash("Recording needs the remote hook, and this executor doesn't have one", T.Warn) return end
		SR.Play = nil
		local have = SR.Start()
		App.Flash(have and have > 0 and ("Recording. Your " .. U.Plural(have, "tower") .. " already placed are the first steps.") or "Recording. Place, upgrade and sell as usual.", T.Bad)
		pcall(App.PageUpdate.Macro)
	end, 90, 2)
	App.SRStop = U.Button(right, "Stop", "danger", function()
		local rec = SR.Stop(App.SRName.Text)
		App.SRName.Text = ""
		App.SRSavedSig = nil
		App.Flash(rec and ("Saved " .. rec.Name .. " (" .. U.Plural(#rec.Steps, "step") .. ")") or "Nothing was recorded", rec and T.Good or T.Sub)
		pcall(App.PageUpdate.Macro)
	end, 90, 3)
	App.SRStop.Visible = false
	-- while a replay runs
	App.SRPause = U.Button(right, "Pause", nil, function()
		local P = SR.Play
		if P and P.State == "paused" then SR.Resume() else SR.Pause() end
		pcall(App.PageUpdate.Macro)
	end, 90, 4)
	App.SRHalt = U.Button(right, "Stop replay", "danger", function()
		SR.Halt()
		App.Flash("Replay stopped", T.Sub)
		pcall(App.PageUpdate.Macro)
	end, 110, 5)
	App.SRPause.Visible, App.SRHalt.Visible = false, false
	App.SRBarSet, App.SRBar = U.Progress(hero, { LayoutOrder = 2 })
	App.SRBar.Visible = false
	App.SRHint = U.Text({ Parent = hero, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 3 })
	U.Divider(hero, 4)
	App.OptionSwitch(hero, "Record every match", "Records each match by itself and saves it when you leave. Stop ends it for that match.", "RecordAll", 5, function(v)
		if v then
			App.Flash(Live.Lobby and "Your next matches will be recorded" or "Recording this match and every match after it", T.Good)
		else
			App.Flash(SR.Recording and "Record every match is off. This match keeps recording until you press Stop." or "Record every match is off", T.Sub)
		end
	end)
	local _, kslot = U.OptionRow(hero, "Keep the last", "Older ones recorded by themselves are removed. Yours always stay.", 6, 170)
	local KEEP = { "10", "25", "50" }
	local curK = tostring(Cfg.RecordKeep)
	if not table.find(KEEP, curK) then curK = "25" end
	U.Segmented(kslot, KEEP, curK, function(v)
		Cfg.RecordKeep = tonumber(v) or 25
		Store.Save()
		SR.Load()
		local before = #SR.Saved
		SR.Prune()
		if #SR.Saved ~= before then
			SR.Write()
			App.SRSavedSig = nil
			App.Flash("Removed " .. U.Plural(before - #SR.Saved, "older recorded match", "older recorded matches"), T.Sub)
		end
	end, 170)
	-- the map: found by itself, or named by you once
	local mrow, mslot = U.OptionRow(hero, "This map", "", 7, 200)
	for _, c in ipairs(mrow:GetChildren()) do
		if c:IsA("TextLabel") and c.Text == "" then App.SRMapWhy = c end
	end
	App.SRMapRow = mrow
	App.SRMapBox = U.Field(mslot, "Type the map's name", 200)
	App.SRMapBox.FocusLost:Connect(function(enter)
		if not enter then App.SRMapBox.Text = "" App.SRMapShown = nil return end
		local typed = App.SRMapBox.Text
		local name, kept = SR.NameMap(typed)
		App.SRMapShown = nil
		if name then
			App.SRSavedSig = nil
			App.Flash(kept and ("This map is " .. name .. ". Eleven will know it next time too.") or ("This map is " .. name .. " for this match"), T.Good)
		else
			App.Flash("Map name cleared. Eleven looks for it by itself again.", T.Sub)
		end
		pcall(App.PageUpdate.Macro)
	end)
	mrow.Visible = not Live.Lobby
	local cur = U.Panel(sc, 2, 4)
	local sec = U.Section(cur, "This recording", 0)
	App.SRCurTitle = sec:FindFirstChildWhichIsA("TextLabel")
	App.SRSteps = U.Frame({ Parent = cur, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 1 })
	U.List(Enum.FillDirection.Vertical, 2).Parent = App.SRSteps
	local saved = U.Panel(sc, 3, 4)
	U.Section(saved, "Saved macros", 0)
	App.OptionSwitch(saved, "Follow the waves", "On: no step before the wave it was recorded in. Off: every step as soon as you can afford it.", "ReplayWaves", 1)
	App.SRSaved = U.Frame({ Parent = saved, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 2 })
	U.List(Enum.FillDirection.Vertical, 4).Parent = App.SRSaved
	-- import a friend's code
	local imp = U.Frame({ Parent = saved, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 3 })
	App.SRCode = U.Field(imp, "Paste a macro code from a friend", 200, 1)
	App.SRCode.Size = UDim2.new(1, -100, 0, 30)
	local function doImport()
		local code = App.SRCode.Text
		if string.gsub(code, "%s", "") == "" then App.Flash("Paste a macro code first", T.Warn) return end
		local rec, why = SR.Import(code)
		if not rec then App.Flash("Couldn't import: " .. tostring(why), T.Warn) return end
		App.SRCode.Text = ""
		App.SRSavedSig = nil
		App.Flash("Imported " .. rec.Name .. " (" .. U.Plural(#rec.Steps, "step") .. ")", T.Good)
		pcall(App.PageUpdate.Macro)
	end
	local ib = U.Button(imp, "Import", "primary", doImport, 90)
	ib.AnchorPoint = Vector2.new(1, 0)
	ib.Position = UDim2.fromScale(1, 0)
	U.Text({ Parent = saved, Text = "Play starts from the first step. Start it at the beginning of a match, on the map it was recorded on. Share copies a code a friend can paste above.", Font = T.Regular, TextSize = 12, TextColor3 = T.Muted,
		TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 4 })
	App.SRStepsRev, App.SRSavedSig = nil, nil
end
App.SR_HINT_REC = "Start at the beginning of a match. Every place, upgrade and sell is saved with its wave and cash. Auto-replace putting towers back isn't recorded; upgrades from the upgrade queue are. It saves as it goes, so a match that ends mid-recording keeps it."
App.SR_HINT_PLAY = "Steps run in order. Each one waits for its wave and your cash, then is checked: a tower has to show up, a level has to go up. A step that can't be done is skipped after a while. Auto-replace still goes first."
-- one recorded step. note: what's shown on the right instead of the wave and cash (replay status)
function App.SRStepRow(parent, rec, s, order, state, note)
	local now = state == "now"
	local r = U.Frame({ Parent = parent, BackgroundColor3 = now and T.Accent or T.Raised, BackgroundTransparency = now and 0.82 or 0.6, Size = UDim2.new(1, 0, 0, 28), LayoutOrder = order })
	U.Corner(7).Parent = r
	local col = s.K == "place" and T.Good or (s.K == "sell" and T.Bad or T.AccentHi)
	if state == "done" or state == "skipped" then col = T.Muted end
	U.Text({ Parent = r, Text = "#" .. tostring(s.I), Font = T.Bold, TextSize = 12, TextColor3 = T.Muted, Position = UDim2.fromOffset(10, 0), Size = UDim2.new(0, 40, 1, 0) })
	U.Text({ Parent = r, Text = SR.Describe(rec, s) .. (s.Start and "  (already placed)" or ""), Font = T.Font, TextSize = 12, TextColor3 = col, Position = UDim2.fromOffset(50, 0), Size = UDim2.new(1, -330, 1, 0), TextTruncate = Enum.TextTruncate.AtEnd })
	local right = note or ((s.Wave ~= nil and ("wave " .. tostring(s.Wave)) or "wave ?") .. (s.Cash and ("  ·  $" .. U.Short(s.Cash)) or ""))
	local rc = state == "skipped" and T.Warn or (now and T.Text or (state == "done" and T.Muted or T.Sub))
	local lbl = U.Text({ Parent = r, Text = right, Font = T.Regular, TextSize = 12, TextColor3 = rc, TextTruncate = Enum.TextTruncate.AtEnd,
		TextXAlignment = Enum.TextXAlignment.Right, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -10, 0, 0), Size = UDim2.fromOffset(270, 28) })
	return r, lbl
end
function App.SRRenderSteps()
	for _, c in ipairs(App.SRSteps:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
	App.SRNowLbl = nil
	local P = SR.Play
	if not SR.Recording and P then
		-- the replay: the last few steps done, the one it's on, and what's next
		App.SRCurTitle.Text = "REPLAY  ·  " .. string.upper(P.Rec.Name)
		local rec, n = P.Rec, #P.Rec.Steps
		local from, to = math.max(1, P.I - 3), math.min(n, P.I + 8)
		local order = 0
		for i = from, to do
			local s = rec.Steps[i]
			local state, note
			if P.Skipped[i] then state, note = "skipped", "skipped: " .. P.Skipped[i]
			elseif i < P.I then state, note = "done", "done"
			elseif i == P.I and P.State ~= "done" then state = "now"
			else state = "next" end
			order += 1
			local _, lbl = App.SRStepRow(App.SRSteps, rec, s, order, state, note)
			if state == "now" then App.SRNowLbl = lbl end
		end
		if to < n then
			order += 1
			U.Text({ Parent = App.SRSteps, Text = "+" .. U.Plural(n - to, "more step"), Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, Size = UDim2.new(1, 0, 0, 22), Position = UDim2.fromOffset(10, 0), LayoutOrder = order })
		end
		return
	end
	App.SRCurTitle.Text = "THIS RECORDING"
	local rec = SR.Rec
	if not rec or #rec.Steps == 0 then
		U.Empty(App.SRSteps, SR.Recording and "Waiting for your first move" or "Nothing recorded yet", SR.Recording and "Place a tower and it shows up here." or "Press Record, then play as usual.", 1, 80)
	else
		-- newest steps first (up to 40)
		for i = #rec.Steps, math.max(1, #rec.Steps - 39), -1 do App.SRStepRow(App.SRSteps, rec, rec.Steps[i], #rec.Steps - i + 1) end
	end
end
App.PageUpdate.Macro = function()
	local rec, P = SR.Rec, SR.Play
	local playing = SR.Playing()
	App.SRRec.Visible = not SR.Recording and not playing
	App.SRStop.Visible = SR.Recording
	App.SRName.Visible = not playing
	App.SRPause.Visible, App.SRHalt.Visible = playing, playing
	App.SRBar.Visible = P ~= nil and not SR.Recording
	App.SRHint.Text = (P and not SR.Recording) and App.SR_HINT_PLAY or App.SR_HINT_REC
	if SR.Recording and rec then
		local secs = math.floor(os.clock() - rec.Started)
		App.SRDot.BackgroundColor3 = T.Bad
		App.SRTitle.Text = string.format("Recording  ·  %s  ·  %d:%02d", U.Plural(#rec.Steps, "step"), secs // 60, secs % 60)
		App.SRSub.Text = "Map: " .. rec.Map .. ((#SR.Pending > 0) and ("  ·  matching " .. U.Plural(#SR.Pending, "new tower")) or "")
	elseif P then
		local n = #P.Rec.Steps
		local at = math.min(P.I, n)
		App.SRBarSet((P.I - 1) / n, P.State == "done" and T.Good or (P.State == "running" and T.Accent or T.Muted))
		local skipped = P.SkipCount > 0 and ("  ·  " .. P.SkipCount .. " skipped") or ""
		if playing then
			App.SRDot.BackgroundColor3 = P.State == "paused" and T.Warn or T.Good
			App.SRPause.Text = P.State == "paused" and "Resume" or "Pause"
			App.SRTitle.Text = string.format("%s  ·  step %d of %d%s", P.State == "paused" and "Replay paused" or "Replaying", at, n, skipped)
			App.SRSub.Text = P.Rec.Name .. "  ·  " .. tostring(P.Why or "")
		else
			App.SRDot.BackgroundColor3 = P.State == "done" and T.Good or T.Muted
			App.SRTitle.Text = (P.State == "done" and "Replay finished" or "Replay stopped") .. "  ·  " .. U.Plural(P.Done, "step") .. " done" .. skipped
			App.SRSub.Text = P.Rec.Name .. "  ·  map: " .. SR.MapName()
		end
		if App.SRNowLbl then App.SRNowLbl.Text = tostring(P.Why or "") end
	else
		App.SRDot.BackgroundColor3 = T.Muted
		App.SRTitle.Text = "Not recording"
		App.SRSub.Text = Live.Lobby and "Recording happens in a match" or ("Map: " .. SR.MapName())
	end
	if App.SRMapRow and App.SRMapRow.Visible then
		local name, from = SR.MapInfo()
		local typing = false
		pcall(function() typing = App.SRMapBox:IsFocused() end)
		if not typing then
			local show = name ~= SR.UNKNOWN and name or ""
			if App.SRMapShown ~= show then App.SRMapShown = show App.SRMapBox.Text = show end
		end
		if App.SRMapWhy then
			local why
			if name == SR.UNKNOWN then why = "Not found yet. It shows once the map loads, or type it here."
			elseif from == "you named it" or from == "you named it before" then why = "You named it. Empty the box and press Enter to undo."
			else why = "Found by itself. Wrong? Type the right name, press Enter." end
			App.SRMapWhy.Text = why
		end
	end
	local rev = (SR.Rev or 0) .. "|" .. tostring(rec) .. "|" .. tostring(P) .. "|" .. (SR.PlayRev or 0) .. "|" .. tostring(SR.Recording)
	if App.SRStepsRev ~= rev then
		App.SRStepsRev = rev
		App.SRRenderSteps()
		if P and App.SRNowLbl then App.SRNowLbl.Text = tostring(P.Why or "") end
	end
	SR.Load()
	local keys = {}
	for _, r in ipairs(SR.Saved) do table.insert(keys, r.Name .. #r.Steps .. (r.Auto and "a" or "") .. tostring(r.Map)) end
	local sig = table.concat(keys, "|")
	local editing = false
	pcall(function()
		local box = S.UserInputService:GetFocusedTextBox()
		editing = box ~= nil and box:IsDescendantOf(App.SRSaved)
	end)
	if sig ~= App.SRSavedSig and not editing then
		App.SRSavedSig = sig
		for _, c in ipairs(App.SRSaved:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
		if #SR.Saved == 0 then
			U.Empty(App.SRSaved, "No saved macros", "Record a match and it's saved here.", 1, 80)
		end
		for i, r in ipairs(SR.Saved) do
			local row = U.Frame({ Parent = App.SRSaved, BackgroundColor3 = T.Raised, BackgroundTransparency = 0.5, Size = UDim2.new(1, 0, 0, 48), LayoutOrder = i })
			U.Corner(10).Parent = row
			local w = r.Auto and 390 or 326
			U.Text({ Parent = row, Text = r.Name .. (r.Imported and "  ·  imported" or "") .. (r.Auto and "  ·  recorded by itself" or "") .. (r.Unfinished and "  ·  unfinished" or ""), Font = T.Bold, TextSize = 13, TextColor3 = T.Text, Position = UDim2.fromOffset(12, 7), Size = UDim2.new(1, -w, 0, 17), TextTruncate = Enum.TextTruncate.AtEnd })
			if r.Auto then
				local keepB = U.Button(row, "Keep", "ghost", function()
					SR.Keep(r)
					App.SRSavedSig = nil
					App.Flash("Keeping " .. r.Name .. " for good", T.Good)
					pcall(App.PageUpdate.Macro)
				end, 56, nil)
				keepB.Position = UDim2.new(1, -368, 0.5, -15)
			end
			local places, ups, sells = 0, 0, 0
			for _, s in ipairs(r.Steps) do
				if s.K == "place" then places += 1 elseif s.K == "upgrade" then ups += 1 elseif s.K == "sell" then sells += 1 end
			end
			local unknown = r.Map == nil or r.Map == SR.UNKNOWN
			local sub = U.Text({ Parent = row, Text = string.format("%s  ·  %s, %s, %s  ·  up to wave %s", unknown and "unknown map (click to set)" or tostring(r.Map), U.Plural(places, "tower"), U.Plural(ups, "upgrade"), U.Plural(sells, "sell"), tostring(r.Waves or "?")),
				Font = T.Regular, TextSize = 12, TextColor3 = unknown and T.Warn or T.Sub, Position = UDim2.fromOffset(12, 25), Size = UDim2.new(1, -w, 0, 15), TextTruncate = Enum.TextTruncate.AtEnd })
			-- click the map to set or fix it
			local hit = U.New("TextButton", { Parent = row, Name = "MapEdit", Text = "", AutoButtonColor = false, BackgroundTransparency = 1, Position = UDim2.fromOffset(12, 24),
				Size = UDim2.fromOffset(math.max(60, U.TextWidth(unknown and "unknown map (click to set)" or tostring(r.Map), 12, T.Regular) + 4), 17) })
			hit.MouseButton1Click:Connect(function()
				sub.Visible = false
				hit.Visible = false
				local box = U.Field(row, "Which map was this? Press Enter", 220)
				box.Position = UDim2.fromOffset(8, 22)
				box.Size = UDim2.fromOffset(220, 22)
				box.TextSize = 12
				box.Text = unknown and "" or tostring(r.Map)
				box.FocusLost:Connect(function(enter)
					local name = enter and SR.CanonMap(box.Text) or nil
					if name and not SR.MapSame(name, r.Map) then
						SR.SetRecMap(r, name)
						SR.Write()
						App.Flash(r.Name .. " is now on " .. name, T.Good)
					end
					App.SRSavedSig = nil
					pcall(App.PageUpdate.Macro)
				end)
				pcall(function() box:CaptureFocus() end)
			end)
			local armedPlay = 0
			local play = U.Button(row, "Play", "primary", function()
				if Live.Lobby then App.Flash("Join a match first, then press Play there", T.Warn) return end
				local differs, now = SR.MapDiffers(r)
				if differs and os.clock() - armedPlay > 3 then
					armedPlay = os.clock()
					App.Flash("Recorded on " .. tostring(r.Map) .. ", this is " .. tostring(now) .. ". Click Play again to play it anyway", T.Warn)
					return
				end
				local ok, why = SR.Begin(r)
				if not ok then App.Flash("Can't replay: " .. tostring(why), T.Warn) return end
				App.Flash("Replaying " .. r.Name, T.Good)
				pcall(App.PageUpdate.Macro)
			end, 64, nil)
			play.Position = UDim2.new(1, -304, 0.5, -15)
			local guide = U.Button(row, "Guide", nil, function()
				local okG, g = pcall(GD.FromMacro, r)
				if not okG or not g then App.Flash("Couldn't make a guide: " .. tostring(g), T.Warn) return end
				App.GDSig = nil
				App.Go("Guides")
				pcall(App.EditGuide, g)
				App.Flash("Made the guide " .. g.Name .. " from this macro (" .. U.Plural(#g.Steps, "step") .. "). Add tips, then Save.", T.Good)
			end, 64, nil)
			guide.Position = UDim2.new(1, -232, 0.5, -15)
			local share = U.Button(row, "Share", nil, function()
				local ok, code = pcall(SR.Export, r)
				if not ok then App.Flash("Couldn't make a code: " .. tostring(code), T.Warn) return end
				local f = (typeof(setclipboard) == "function" and setclipboard) or (typeof(toclipboard) == "function" and toclipboard)
				if f and pcall(f, code) then
					App.Flash("Code for " .. r.Name .. " copied. Send it to a friend; they paste it under Saved macros.", T.Good)
				else
					-- no clipboard: put it in the box so it can be selected and copied by hand
					App.SRCode.Text = code
					App.Flash("Your executor can't copy, so the code is in the box below. Select it and press Ctrl+C.", T.Warn)
				end
			end, 64, nil)
			share.Position = UDim2.new(1, -160, 0.5, -15)
			local armed = 0
			local del = U.Button(row, "Delete", "danger", function()
				if SR.Play and SR.Play.Rec == r and SR.Playing() then App.Flash("Stop the replay before deleting it", T.Warn) return end
				if os.clock() - armed > 3 then
					armed = os.clock()
					App.Flash("Click Delete again to delete " .. r.Name, T.Warn)
					return
				end
				SR.Delete(r)
				App.SRSavedSig = nil
				App.Flash("Deleted " .. r.Name, T.Sub)
				pcall(App.PageUpdate.Macro)
			end, 76, nil)
			del.Position = UDim2.new(1, -88, 0.5, -15)
		end
	end
end

--// ==========================================================
--// PAGE: GUIDES  (strats you play yourself)
--// ==========================================================
App.PGD = App.ScrollPage("Guides", "Guides", "Strats you play yourself, step by step.")
App.TagPill(App.PGD.Bar, "NEW", 22 + U.TextWidth("Guides", 19, T.Black) + 8, 24, 2)
App.GD_HELP = "place 1 farm\nplace 4 2-x oil derrick\nplace 2 x-2 sniper\nupgrade 4 3-x oil derrick\nplace 1 2-x/2 commander\nremove 1 farm"
do
	local sc = App.PGD.Scroll
	-- your guides
	local list = U.Panel(sc, 1, 10)
	local _, slot = U.Section(list, "Your guides", 0, true)
	U.Button(slot, "New guide", "primary", function()
		local g = GD.New("New guide")
		App.GDSig = nil
		App.EditGuide(g)
		App.Flash("New guide. Name it, add its loadout and write the steps.", T.Good)
	end, 100, 2)
	App.GDList = U.Frame({ Parent = list, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 1 })
	U.List(Enum.FillDirection.Vertical, 6).Parent = App.GDList
	local imp = U.Frame({ Parent = list, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 2 })
	App.GDCode = U.Field(imp, "Paste a guide code from a friend", 200, 1)
	App.GDCode.Size = UDim2.new(1, -100, 0, 30)
	local ib = U.Button(imp, "Import", "primary", function()
		local code = App.GDCode.Text
		if string.gsub(code, "%s", "") == "" then App.Flash("Paste a guide code first", T.Warn) return end
		local g, why = GD.Import(code)
		if not g then App.Flash("Couldn't import: " .. tostring(why), T.Warn) return end
		App.GDCode.Text = ""
		App.GDSig = nil
		App.Flash("Imported " .. g.Name .. " (" .. U.Plural(#g.Steps, "step") .. ")", T.Good)
		pcall(App.PageUpdate.Guides)
	end, 90)
	ib.AnchorPoint = Vector2.new(1, 0)
	ib.Position = UDim2.fromScale(1, 0)
	U.Text({ Parent = list, Text = "Begin opens a small window that shows the step to do now and what's next. Begin in the lobby to check your loadout; the guide carries on in your match.",
		Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 3 })

	-- editing one
	local ed = U.Panel(sc, 2, 10)
	ed.Visible = false
	App.GDEditor = ed
	local _, eslot = U.Section(ed, "Edit guide", 0, true)
	App.GDClose = U.Button(eslot, "Close", nil, function() App.CloseGuideEditor() end, 70, 1)
	App.GDSave = U.Button(eslot, "Save", "primary", function() App.SaveGuide(true) end, 70, 2)
	local _, nslot = U.OptionRow(ed, "Name", nil, 1, 280)
	App.GDName = U.Field(nslot, "Name of the strat", 280)
	local _, mslot = U.OptionRow(ed, "Map", nil, 2, 280)
	App.GDMap = U.Field(mslot, "Which map (optional)", 280)
	local _, oslot = U.OptionRow(ed, "Mode", nil, 3, 280)
	App.GDMode = U.Field(oslot, "Easy, Elite, Expert... (optional)", 280)
	local _, lslot = U.OptionRow(ed, "Loadout", "The towers it needs. Type one and press Enter.", 4, 290)
	App.GDAddTower = U.Field(lslot, "Add a tower", 180, 1)
	U.Button(lslot, "Use mine", nil, function()
		local mine = AR.LoadoutFromSlots(LP)
		if not mine or #mine == 0 then App.Flash("Couldn't read your loadout here", T.Warn) return end
		App.GDEdit.Loadout = table.clone(mine)
		App.GDDirty = true
		App.RenderGuideLoadout()
		App.Flash("Loadout set to yours: " .. table.concat(mine, ", "), T.Good)
	end, 100, 2)
	App.GDAddTower.FocusLost:Connect(function(enter)
		local g = App.GDEdit
		if not (enter and g) then return end
		local typed = GD.Trim(App.GDAddTower.Text)
		App.GDAddTower.Text = ""
		if typed == "" then return end
		local t = GD.Tower(typed, AR.LoadoutFromSlots(LP)) or typed
		for _, n in ipairs(g.Loadout) do if GD.Same(n, t) then App.Flash(t .. " is already in it", T.Sub) return end end
		if #g.Loadout >= 10 then App.Flash("That's the most towers a loadout can have", T.Warn) return end
		table.insert(g.Loadout, t)
		App.GDDirty = true
		App.RenderGuideLoadout()
		pcall(function() App.GDAddTower:CaptureFocus() end)
	end)
	App.GDLoad = U.Frame({ Parent = ed, Size = UDim2.new(1, 0, 0, 58), LayoutOrder = 5 })
	U.List(Enum.FillDirection.Horizontal, 8, nil, Enum.VerticalAlignment.Top).Parent = App.GDLoad
	U.Divider(ed, 6)
	U.Section(ed, "Steps", 7)
	U.Text({ Parent = ed, Text = "One step per line: place, upgrade or remove, how many, the level, the tower. 2-x is path 1 at 2, x-2 is path 2, 2-x/2 is either.",
		Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 8 })
	App.GDText = U.New("TextBox", {
		Parent = ed, Text = "", PlaceholderText = App.GD_HELP, PlaceholderColor3 = T.Muted, Font = T.Mono or T.Regular, TextSize = 13, TextColor3 = T.Text,
		TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top, MultiLine = true, ClearTextOnFocus = false, TextWrapped = false,
		BackgroundColor3 = T.Raised, BackgroundTransparency = 0, BorderSizePixel = 0, Size = UDim2.new(1, 0, 0, 200), ClipsDescendants = true, LayoutOrder = 9,
	}, { U.Corner(8), U.Pad(10, 12, 10, 12) })
	App.GDText:GetPropertyChangedSignal("Text"):Connect(function()
		if App.GDFilling then return end
		App.GDDirty = true
		App.GDParseAt = os.clock() + 0.4
	end)
	U.Section(ed, "What Eleven read", 10)
	App.GDPrev = U.Frame({ Parent = ed, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 11 })
	U.List(Enum.FillDirection.Vertical, 2).Parent = App.GDPrev
end
-- the loadout chips in the editor: click one to take it out
function App.RenderGuideLoadout()
	for _, c in ipairs(App.GDLoad:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
	local g = App.GDEdit
	if not g then return end
	local mine = AR.LoadoutFromSlots(LP)
	if #g.Loadout == 0 then
		U.Text({ Parent = App.GDLoad, Text = "No towers yet. Type one above, or press Use mine.", Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, Size = UDim2.fromOffset(400, 20) })
		return
	end
	for i, name in ipairs(g.Loadout) do
		local have = true
		if mine then
			have = false
			for _, m in ipairs(mine) do if GD.Same(m, name) then have = true break end end
		end
		local b = U.Text({ Class = "TextButton", Parent = App.GDLoad, Text = "", Size = UDim2.fromOffset(62, 58), LayoutOrder = i })
		App.TowerIcon(b, name, 36, { Position = UDim2.fromOffset(13, 0) })
		U.Text({ Parent = b, Text = name, Font = T.Regular, TextSize = 10, TextColor3 = have and T.Sub or T.Warn, TextXAlignment = Enum.TextXAlignment.Center,
			Position = UDim2.fromOffset(0, 40), Size = UDim2.new(1, 0, 0, 14), TextTruncate = Enum.TextTruncate.AtEnd })
		b.MouseButton1Click:Connect(function()
			table.remove(g.Loadout, i)
			App.GDDirty = true
			App.RenderGuideLoadout()
			App.Flash("Took " .. name .. " out of the loadout", T.Sub)
		end)
	end
end
-- the steps as Eleven reads them, under the text
function App.RenderGuidePreview()
	for _, c in ipairs(App.GDPrev:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
	local g = App.GDEdit
	if not g then return end
	local steps, meta, problems = GD.Parse(App.GDText.Text, g.Loadout)
	App.GDMeta = meta
	local bad = {}
	for _, p in ipairs(problems) do bad[p.Line] = p.Why end
	if #steps == 0 then
		U.Text({ Parent = App.GDPrev, Text = "Nothing yet. Steps you write above show up here as Eleven reads them.", Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, Size = UDim2.new(1, 0, 0, 20) })
		return
	end
	for i, s in ipairs(steps) do
		if i > 80 then
			U.Text({ Parent = App.GDPrev, Text = "and " .. (#steps - 80) .. " more", Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, Size = UDim2.new(1, 0, 0, 18), LayoutOrder = i })
			break
		end
		local r = U.Frame({ Parent = App.GDPrev, BackgroundColor3 = T.Raised, BackgroundTransparency = 0.6, Size = UDim2.new(1, 0, 0, 28), LayoutOrder = i })
		U.Corner(7).Parent = r
		U.Text({ Parent = r, Text = "#" .. i, Font = T.Bold, TextSize = 12, TextColor3 = T.Muted, Position = UDim2.fromOffset(10, 0), Size = UDim2.new(0, 34, 1, 0) })
		U.Text({ Parent = r, Text = s.Wave and ("W" .. s.Wave) or "", Font = T.Bold, TextSize = 12, TextColor3 = T.AccentHi, Position = UDim2.fromOffset(44, 0), Size = UDim2.new(0, 40, 1, 0) })
		if s.Tower then App.TowerIcon(r, s.Tower, 20, { Position = UDim2.fromOffset(84, 4) }) end
		local col = s.K == "place" and T.Good or (s.K == "sell" and T.Bad or (s.K == "note" and T.Sub or T.AccentHi))
		local why = bad[s.Line]
		U.Text({ Parent = r, Text = GD.Describe(s) .. (s.Tip and ("  ·  " .. s.Tip) or "") .. (why and ("   line " .. s.Line .. ": " .. why) or ""),
			Font = T.Font, TextSize = 12, TextColor3 = why and T.Warn or col, Position = UDim2.fromOffset(112, 0), Size = UDim2.new(1, -122, 1, 0), TextTruncate = Enum.TextTruncate.AtEnd })
	end
end
function App.EditGuide(g)
	App.GDEdit, App.GDDirty, App.GDCloseArmed = g, false, 0
	App.GDFilling = true
	App.GDName.Text = g.Name or ""
	App.GDMap.Text = g.Map or ""
	App.GDMode.Text = g.Mode or ""
	App.GDText.Text = g.Text or ""
	App.GDFilling = false
	App.GDEditor.Visible = true
	App.RenderGuideLoadout()
	App.RenderGuidePreview()
	App.GDSig = nil
	pcall(App.PageUpdate.Guides)
	-- scroll down to the editor
	task.defer(function() pcall(function() App.PGD.Scroll.CanvasPosition = Vector2.new(0, App.GDEditor.AbsolutePosition.Y - App.PGD.Scroll.AbsolutePosition.Y + App.PGD.Scroll.CanvasPosition.Y - 10) end) end)
end
function App.SaveGuide(flash)
	local g = App.GDEdit
	if not g then return end
	g.Name = App.GDName.Text
	g.Map = SR.CanonMap(App.GDMap.Text) or ""
	g.Mode = GD.Trim(App.GDMode.Text)
	g.Text = App.GDText.Text
	GD.Save(g)
	App.GDDirty = false
	-- loadout / map / mode lines in the text fill in the boxes
	App.GDFilling = true
	App.GDName.Text, App.GDMap.Text, App.GDMode.Text = g.Name, g.Map or "", g.Mode or ""
	App.GDFilling = false
	App.RenderGuideLoadout()
	App.RenderGuidePreview()
	App.GDSig = nil
	if flash then
		local n = #(g.Problems or {})
		App.Flash("Saved " .. g.Name .. " (" .. U.Plural(#g.Steps, "step") .. ")" .. (n > 0 and (". " .. U.Plural(n, "line") .. " Eleven couldn't fully read are marked.") or ""), n > 0 and T.Warn or T.Good)
	end
	if GD.Run and GD.Run.G == g then GD.Run.Rev = (GD.Run.Rev or 0) + 1 end
	pcall(App.PageUpdate.Guides)
end
function App.CloseGuideEditor()
	if App.GDDirty and os.clock() - (App.GDCloseArmed or 0) > 3 then
		App.GDCloseArmed = os.clock()
		App.Flash("You have changes that aren't saved. Click Close again to drop them, or press Save.", T.Warn)
		return
	end
	App.GDEdit, App.GDDirty = nil, false
	App.GDEditor.Visible = false
	App.GDSig = nil
	pcall(App.PageUpdate.Guides)
end
App.PageUpdate.Guides = function()
	GD.Load()
	if App.GDParseAt and os.clock() >= App.GDParseAt then
		App.GDParseAt = nil
		pcall(App.RenderGuidePreview)
	end
	local run = GD.Run and GD.Run.G
	local keys = { tostring(GD.Rev or 0), tostring(run and run.Id), tostring(App.GDEdit and App.GDEdit.Id) }
	for _, g in ipairs(GD.List) do table.insert(keys, g.Id .. g.Name .. #g.Steps .. (g.Updated or "")) end
	local sig = table.concat(keys, "|")
	if sig == App.GDSig then return end
	App.GDSig = sig
	for _, c in ipairs(App.GDList:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
	if #GD.List == 0 then
		U.Empty(App.GDList, "No guides yet", "Press New guide, or make one from a macro on the Macro page.", 1, 90)
		return
	end
	local mine = AR.LoadoutFromSlots(LP)
	for i, g in ipairs(GD.List) do
		local row = U.Frame({ Parent = App.GDList, BackgroundColor3 = T.Raised, BackgroundTransparency = (App.GDEdit == g) and 0.2 or 0.5, Size = UDim2.new(1, 0, 0, 72), LayoutOrder = i })
		U.Corner(10).Parent = row
		local running = run == g
		U.Text({ Parent = row, Text = g.Name .. (running and "  ·  running" or "") .. (g.Imported and "  ·  imported" or ""), Font = T.Bold, TextSize = 13, TextColor3 = running and T.Good or T.Text,
			Position = UDim2.fromOffset(12, 7), Size = UDim2.new(1, -320, 0, 17), TextTruncate = Enum.TextTruncate.AtEnd })
		local bits = {}
		if g.Map and g.Map ~= "" then table.insert(bits, g.Map) end
		if g.Mode and g.Mode ~= "" then table.insert(bits, g.Mode) end
		table.insert(bits, U.Plural(#g.Steps, "step"))
		local missing = 0
		if mine then
			for _, n in ipairs(g.Loadout) do
				local have = false
				for _, m in ipairs(mine) do if GD.Same(m, n) then have = true break end end
				if not have then missing += 1 end
			end
		end
		if missing > 0 then table.insert(bits, U.Plural(missing, "tower") .. " not in your loadout") end
		U.Text({ Parent = row, Text = table.concat(bits, "  ·  "), Font = T.Regular, TextSize = 12, TextColor3 = missing > 0 and T.Warn or T.Sub, Position = UDim2.fromOffset(12, 25), Size = UDim2.new(1, -320, 0, 15), TextTruncate = Enum.TextTruncate.AtEnd })
		for j, n in ipairs(g.Loadout) do
			if j > 10 then break end
			local have = true
			if mine then
				have = false
				for _, m in ipairs(mine) do if GD.Same(m, n) then have = true break end end
			end
			App.TowerIcon(row, n, 22, { Position = UDim2.fromOffset(12 + (j - 1) * 26, 44) }, not have)
		end
		local begin = U.Button(row, running and "Stop" or "Begin", running and "danger" or "primary", function()
			if GD.Run and GD.Run.G == g then
				GD.End()
				App.Flash("Stopped following " .. g.Name, T.Sub)
			else
				if App.GDEdit == g and App.GDDirty then App.SaveGuide(false) end
				local ok, why = GD.Begin(g)
				if not ok then App.Flash("Can't begin: " .. tostring(why), T.Warn) return end
				local _, miss = GD.LoadoutCheck(g)
				App.Flash(Live.Lobby and ("Following " .. g.Name .. ". Check your loadout, then join a match.") or ("Following " .. g.Name .. ". The guide window shows what to do."), T.Good)
				if miss and miss > 0 then task.delay(2.5, function() App.Flash(U.Plural(miss, "tower") .. " from this guide aren't in your loadout", T.Warn) end) end
			end
			App.GDSig = nil
			pcall(App.UpdateGuide)
			pcall(App.PageUpdate.Guides)
		end, 70, nil)
		begin.Position = UDim2.new(1, -300, 0.5, -15)
		local edit = U.Button(row, "Edit", nil, function()
			if App.GDEdit == g then return end
			if App.GDEdit and App.GDDirty then App.Flash("Save or close the guide you're editing first", T.Warn) return end
			App.EditGuide(g)
		end, 60, nil)
		edit.Position = UDim2.new(1, -224, 0.5, -15)
		local share = U.Button(row, "Share", nil, function()
			local ok, code = pcall(GD.Export, g)
			if not ok then App.Flash("Couldn't make a code: " .. tostring(code), T.Warn) return end
			local f = (typeof(setclipboard) == "function" and setclipboard) or (typeof(toclipboard) == "function" and toclipboard)
			if f and pcall(f, code) then
				App.Flash("Code for " .. g.Name .. " copied. A friend pastes it under Your guides.", T.Good)
			else
				App.GDCode.Text = code
				App.Flash("Your executor can't copy, so the code is in the box below. Select it and press Ctrl+C.", T.Warn)
			end
		end, 64, nil)
		share.Position = UDim2.new(1, -158, 0.5, -15)
		local armed = 0
		local del = U.Button(row, "Delete", "danger", function()
			if os.clock() - armed > 3 then
				armed = os.clock()
				App.Flash("Click Delete again to delete " .. g.Name, T.Warn)
				return
			end
			if App.GDEdit == g then App.GDEdit, App.GDDirty = nil, false App.GDEditor.Visible = false end
			GD.Delete(g)
			App.GDSig = nil
			App.Flash("Deleted " .. g.Name, T.Sub)
			pcall(App.UpdateGuide)
			pcall(App.PageUpdate.Guides)
		end, 76, nil)
		del.Position = UDim2.new(1, -88, 0.5, -15)
	end
end

--// ==========================================================
--// PAGE: AUTO JOIN (lobby only)
--// ==========================================================
if Live.Lobby then
	App.PAJ = App.ScrollPage("Auto join", "Auto join", "Join a match from the lobby without going through the menus.")
	App.TagPill(App.PAJ.Bar, "BETA", 22 + U.TextWidth("Auto join", 19, T.Black) + 8, 24, 2)
	local sc = App.PAJ.Scroll
	local hero = U.Panel(sc, 1, 10)
	local top = U.Frame({ Parent = hero, Size = UDim2.new(1, 0, 0, 40), LayoutOrder = 1 })
	App.AJDot = U.Frame({ Parent = top, BackgroundColor3 = T.Muted, BackgroundTransparency = 0, Position = UDim2.fromOffset(0, 5), Size = UDim2.fromOffset(10, 10) })
	U.Corner(UDim.new(1, 0)).Parent = App.AJDot
	App.AJTitle = U.Text({ Parent = top, Text = "", Font = T.Bold, TextSize = 14, TextColor3 = T.Text, Position = UDim2.fromOffset(18, 0), Size = UDim2.new(1, -240, 0, 20), TextTruncate = Enum.TextTruncate.AtEnd })
	App.AJSub = U.Text({ Parent = top, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Position = UDim2.fromOffset(18, 21), Size = UDim2.new(1, -240, 0, 16), TextTruncate = Enum.TextTruncate.AtEnd })
	local right = U.Frame({ Parent = top, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, 4), Size = UDim2.fromOffset(220, 30) })
	U.List(Enum.FillDirection.Horizontal, 8, Enum.HorizontalAlignment.Right, Enum.VerticalAlignment.Center).Parent = right
	App.AJCancel = U.Button(right, "Cancel", "danger", function()
		if AJ.Teaching then
			AJ.AbortTeach()
			App.TeachDone()
			App.Flash("Stopped teaching. Nothing from this try was kept.", T.Sub)
		else
			AJ.Cancel()
			App.Flash("Auto join cancelled", T.Sub)
		end
		AJ.Rev = (AJ.Rev or 0) + 1
		pcall(App.PageUpdate["Auto join"])
	end, 90, 1)
	App.AJJoin = U.Button(right, "Join now", "primary", function()
		if AJ.Teaching and AJ.Teaching.Guided then
			AJ.SkipStage()
			pcall(App.PageUpdate["Auto join"])
			return
		end
		if AJ.Teaching then
			local ok, t = AJ.Finish()
			if ok then
				App.Flash("Learned " .. t.Label .. ". Press Join now to use it.", T.Good)
			else
				App.Flash("Didn't see anything that starts a match. Press Teach and try again.", T.Warn)
			end
			AJ.Rev = (AJ.Rev or 0) + 1
			pcall(App.PageUpdate["Auto join"])
			return
		end
		local ok, why = AJ.Join(Cfg.JoinPick)
		App.Flash(ok and ("Joining " .. Cfg.JoinPick) or ("Can't join: " .. tostring(why)), ok and T.Good or T.Warn)
		pcall(App.PageUpdate["Auto join"])
	end, 100, 2)
	local _, wslot = U.OptionRow(hero, "Play", "Play Group (Matchmaking or Party), or Play Solo.", 2, 300)
	App.AJWaySet = U.Segmented(wslot, AJ.WAYS, AJ.WayOf(Cfg.JoinPick), function(way) App.AJWay(way) end, 300)
	App.OptionSwitch(hero, "Join automatically", "In the lobby, Eleven joins what you picked below after the countdown.", "AutoJoin", 3,
		function() AJ.Reset() pcall(App.PageUpdate["Auto join"]) end)
	local _, dslot = U.OptionRow(hero, "Countdown", "Time to cancel before it joins.", 4, 180)
	local cur = tostring(tonumber(Cfg.JoinDelay) or 10) .. "s"
	U.Segmented(dslot, { "5s", "10s", "30s" }, cur, function(v)
		Cfg.JoinDelay = tonumber((string.gsub(v, "s", ""))) or 10
		Store.Save()
	end, 170)

	local pick = U.Panel(sc, 2, 4)
	App.AJPickTitle = U.Section(pick, "What to join", 0)
	App.AJList = U.Frame({ Parent = pick, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 1 })
	U.List(Enum.FillDirection.Vertical, 4).Parent = App.AJList

	local teach = U.Panel(sc, 3, 8)
	U.Section(teach, "Teach Eleven", 0)
	App.AJHow = U.Text({ Parent = teach, Text = "", RichText = true, Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 1 })
	App.AJHow2 = U.Text({ Parent = teach, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 2 })
	local other = U.Frame({ Parent = teach, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 3 })
	App.AJCustom = U.Field(other, "Another mode, like Halloween 2026", 200, 1)
	App.AJCustom.Size = UDim2.new(1, -100, 0, 30)
	local tb = U.Button(other, "Teach", "primary", function()
		local name = (string.gsub(App.AJCustom.Text, "^%s*(.-)%s*$", "%1"))
		if name == "" then App.Flash("Type the mode's name first, as the game shows it", T.Warn) return end
		local way = AJ.WayOf(Cfg.JoinPick)
		local label = (way ~= "Solo" and AJ.WayOf(name) == "Solo") and AJ.LabelFor(way, name) or name
		App.AJStartTeach(label)
		App.AJCustom.Text = ""
	end, 90)
	tb.AnchorPoint = Vector2.new(1, 0)
	tb.Position = UDim2.fromScale(1, 0)

	local share = U.Panel(sc, 4, 8)
	U.Section(share, "Share what you taught", 0)
	U.Text({ Parent = share, Text = "Copy a code with everything you've taught. Whoever pastes it below and presses Import can join without teaching.",
		Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 1 })
	local srow = U.Frame({ Parent = share, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 2 })
	App.AJCode = U.Field(srow, "Paste an auto join code (ELEVENJOIN1:...)", 200, 1)
	App.AJCode.Size = UDim2.new(1, -208, 0, 30)
	local imp = U.Button(srow, "Import", nil, function()
		local ok, res = AJ.Import(App.AJCode.Text)
		if ok then
			App.AJCode.Text = ""
			App.AJSig = nil
			App.Flash("Imported " .. res .. (res == 1 and " join" or " joins"), T.Good)
			pcall(App.PageUpdate["Auto join"])
		else
			App.Flash("Can't import: " .. tostring(res), T.Warn)
		end
	end, 96)
	imp.AnchorPoint = Vector2.new(1, 0)
	imp.Position = UDim2.new(1, -104, 0, 0)
	local copy = U.Button(srow, "Copy code", "primary", function()
		local code, why = AJ.Export()
		if not code then App.Flash("Nothing to copy: " .. tostring(why), T.Warn) return end
		local copied = typeof(setclipboard) == "function" and pcall(setclipboard, code)
		if copied then
			App.Flash("Copied the code for everything you taught", T.Good)
		else
			App.AJCode.Text = code
			App.Flash("Your executor can't copy: the code is in the box, select it and press Ctrl+C", T.Warn)
		end
	end, 96)
	copy.AnchorPoint = Vector2.new(1, 0)
	copy.Position = UDim2.fromScale(1, 0)
	App.AJSig = nil
end
function App.AJStartTeach(label)
	local ok, why = AJ.Teach(label)
	if not ok then App.Flash(tostring(why), T.Warn) return false end
	Cfg.JoinPick = label
	Store.Save()
	App.AJSig = nil
	local way = AJ.WayOf(label)
	if way == "Solo" then
		App.Flash("Watching. Now do Play Solo, then " .. string.gsub(label, " · ", ", then ") .. " in the game's menus.", T.Accent)
	else
		-- out of the way of the game's menus: the steps show in the small bar (click it to open Eleven)
		if not App.Minimized then App.TeachMin = true App.Minimize() end
		App.Flash("Teaching " .. label .. ": follow the steps in Eleven's bar. Start with PLAY GROUP.", T.Accent)
	end
	pcall(App.PageUpdate["Auto join"])
	return true
end
-- teaching ended: bring the window back if teaching hid it
function App.TeachDone()
	if App.TeachMin then
		App.TeachMin = nil
		if App.Minimized then App.Restore() end
	end
	pcall(App.Go, "Auto join")
end
-- is this point over Eleven's own window or bar? (input positions may or may not count the top bar)
function App.OverEleven(pos)
	local inset = Vector2.new(0, 0)
	pcall(function() inset = S.GuiService:GetGuiInset() end)
	local function inside(g)
		if not (g and g.Visible) then return false end
		local p, sz = g.AbsolutePosition, g.AbsoluteSize
		for _, q in ipairs({ pos, pos + inset }) do
			if q.X >= p.X and q.X <= p.X + sz.X and q.Y >= p.Y and q.Y <= p.Y + sz.Y then return true end
		end
		return false
	end
	if (App.Root.Enabled and not App.Minimized and inside(App.Holder)) or inside(App.Mini) then return true end
	for _, f in ipairs(OV.Frames()) do if inside(f) then return true end end
	return false
end
-- Matchmaking / Party / Solo: keeps the mode when it can
function App.AJWay(way)
	local mode = AJ.ModeOf(Cfg.JoinPick)
	local from = AJ.WayOf(Cfg.JoinPick)
	if (way == "Solo" or from == "Solo") and not table.find(AJ.DIFFS, mode) then mode = "Easy" end
	Cfg.JoinPick = AJ.LabelFor(way, mode)
	Store.Save()
	AJ.Reset()
	App.AJSig = nil
	pcall(App.PageUpdate["Auto join"])
end
function App.AJRender()
	for _, c in ipairs(App.AJList:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
	local calls, mine = AJ.Calls(), AJ.Mine()
	for i, label in ipairs(AJ.Labels(AJ.WayOf(Cfg.JoinPick))) do
		local c, own = calls[label], mine[label]
		local sel = Cfg.JoinPick == label
		local row = U.Text({ Class = "TextButton", Parent = App.AJList, Text = "", BackgroundColor3 = sel and T.Accent or T.Raised, BackgroundTransparency = sel and 0.82 or 0.5, Size = UDim2.new(1, 0, 0, 48), LayoutOrder = i })
		U.Corner(10).Parent = row
		local ring = U.Frame({ Parent = row, BackgroundColor3 = sel and T.Accent or T.Raised, BackgroundTransparency = sel and 0 or 1, Position = UDim2.new(0, 12, 0.5, -7), Size = UDim2.fromOffset(14, 14) })
		U.Corner(UDim.new(1, 0)).Parent = ring
		U.Stroke(sel and 0 or 0.5, sel and T.Accent or T.Sub, 1.5).Parent = ring
		local name = AJ.WayOf(label) ~= "Solo" and AJ.ModeOf(label) or label
		U.Text({ Parent = row, Text = name, Font = T.Bold, TextSize = 13, TextColor3 = T.Text, Position = UDim2.fromOffset(36, 7), Size = UDim2.new(1, -220, 0, 17), TextTruncate = Enum.TextTruncate.AtEnd })
		local status
		if type(c) ~= "table" then status = "not taught yet"
		elseif c.Built and c ~= own then status = "built into Eleven  ·  " .. AJ.Describe(label)
		elseif c.From then status = "worked out from " .. c.From .. "  ·  " .. AJ.Describe(label)
		else status = "taught " .. tostring(c.At or "") .. "  ·  " .. AJ.Describe(label) end
		U.Text({ Parent = row, Text = status, Font = T.Regular, TextSize = 12, TextColor3 = type(c) == "table" and T.Sub or T.Muted, Position = UDim2.fromOffset(36, 25), Size = UDim2.new(1, -220, 0, 15), TextTruncate = Enum.TextTruncate.AtEnd })
		row.MouseButton1Click:Connect(function()
			Cfg.JoinPick = label
			Store.Save()
			AJ.Reset()
			App.AJSig = nil
			pcall(App.PageUpdate["Auto join"])
		end)
		local teachB = U.Button(row, (type(own) == "table" and not own.From) and "Teach again" or "Teach", nil, function()
			App.AJStartTeach(label)
		end, 96, nil)
		teachB.Position = UDim2.new(1, -184, 0.5, -15)
		if type(own) == "table" then
			local forget = U.Button(row, "Forget", "danger", function()
				AJ.Forget(label)
				App.AJSig = nil
				App.Flash("Forgot " .. label, T.Sub)
				pcall(App.PageUpdate["Auto join"])
			end, 76, nil)
			forget.Position = UDim2.new(1, -84, 0.5, -15)
		end
	end
end
App.AJHOW = {
	Group = { "1. Pick Matchmaking or Party above, then press Teach next to the mode. Eleven shrinks to a small bar so you can reach the game's menus.\n2. Press what the bar asks, in order: PLAY GROUP, the Matchmaking or Party tab, Change mode, the mode, then Start Game. Eleven remembers each button and what it sends.\n3. It saves by itself after Start Game. Once is enough.",
		"One teach usually covers every mode and both tabs: Eleven finds the Party tab or the Elite row by its text. Those are marked \"worked out\" - teach one by hand if it doesn't work. For another mode, type its name as the game shows it." },
	Solo = { "1. Press Teach next to what you're about to join.\n2. Within a minute, do it in the game's menus: Play Solo, then Survival, then Easy.\n3. Eleven saves what the game sends, even if the teleport starts straight away. Once is enough.",
		"Teaching one difficulty is usually enough: if the game sends the difficulty by name, Eleven works out the other three." },
}
App.PageUpdate["Auto join"] = function()
	if not App.PAJ then return end
	local t = AJ.Teaching
	local taught = AJ.Get(Cfg.JoinPick) ~= nil
	local way = AJ.WayOf(Cfg.JoinPick)
	if t then
		App.AJDot.BackgroundColor3 = T.Warn
		App.AJTitle.Text = "Teaching  ·  " .. t.Label
	elseif Cfg.AutoJoin then
		App.AJDot.BackgroundColor3 = AJ.Cancelled and T.Warn or T.Good
		App.AJTitle.Text = "Auto join on  ·  " .. Cfg.JoinPick
	else
		App.AJDot.BackgroundColor3 = T.Muted
		App.AJTitle.Text = "Auto join off  ·  " .. Cfg.JoinPick
	end
	App.AJSub.Text = (not t and not taught) and "Not taught yet: press Teach next to it below, then join it once by hand" or tostring(AJ.Why or "")
	App.AJCancel.Visible = t ~= nil or (Cfg.AutoJoin and not AJ.Cancelled) or AJ.Sent ~= nil
	App.AJJoin.Text = t and (t.Guided and "Skip step" or "Done") or "Join now"
	if t and t.Guided then
		local lines = {}
		for i, st in ipairs(t.Stages) do
			local say = AJ.StageSay(st, t.Label)
			say = string.upper(string.sub(say, 1, 1)) .. string.sub(say, 2)
			local line
			if st.Done then
				line = '<font color="' .. T.Hex(T.Good) .. '">' .. i .. ". " .. U.Esc(say) .. "  ·  " .. (st.Skipped and "skipped" or ("got " .. U.Esc(AJ.Short(st.Button and st.Button.Text)))) .. (#st.Calls > 0 and " (+call)" or "") .. "</font>"
			elseif i == t.Cur then
				line = "<b>" .. i .. ". " .. U.Esc(say) .. "  ·  now</b>"
			else
				line = '<font color="' .. T.Hex(T.Muted) .. '">' .. i .. ". " .. U.Esc(say) .. "</font>"
			end
			table.insert(lines, line)
		end
		App.AJHow.Text = table.concat(lines, "\n")
		App.AJHow2.Text = "Press each one in the game, in this order. Already on the right tab? Press it anyway, or Skip step."
		App.AJSig = nil   -- back to the instructions when teaching ends
		return
	end
	local sig = tostring(AJ.Rev or 0) .. "|" .. tostring(Cfg.JoinPick)
	if sig ~= App.AJSig then
		App.AJSig = sig
		App.AJWaySet(way)
		local how = App.AJHOW[way == "Solo" and "Solo" or "Group"]
		App.AJHow.Text, App.AJHow2.Text = how[1], how[2]
		App.AJRender()
	end
end

--// ==========================================================
--// PAGE: MATCH
--// ==========================================================
App.PM = App.ScrollPage("Match", "Match", "What Eleven reads from the game right now.")
do
	local sc = App.PM.Scroll
	local tiles = U.Frame({ Parent = sc, Size = UDim2.new(1, 0, 0, 92), LayoutOrder = 1 })
	U.New("UIGridLayout", { Parent = tiles, CellSize = UDim2.new(0.333, -8, 0, 92), CellPadding = UDim2.fromOffset(12, 12), SortOrder = Enum.SortOrder.LayoutOrder })
	App.MWave = U.Stat(tiles, "Wave", 1)
	App.MCash = U.Stat(tiles, "Cash", 2)
	App.MBase = U.Stat(tiles, "Base health", 3)

	-- auto skip: every wave, only some, or all but some
	local vs = U.Panel(sc, 2, 8)
	U.Section(vs, "Auto skip", 0)
	App.OptionSwitch(vs, "Vote to skip waves", "Votes for you when the game's skip vote comes up.", "AutoSkip", 1, function() VS.Done = {} pcall(App.PageUpdate.Match) end)
	local modeRow = U.Frame({ Parent = vs, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 2 })
	App.VS_LABEL = { all = "Every wave", only = "Only these waves", except = "Every wave except these" }
	App.VS_MODE = { ["Every wave"] = "all", ["Only these waves"] = "only", ["Every wave except these"] = "except" }
	App.VSSetMode = U.Segmented(modeRow, { "Every wave", "Only these waves", "Every wave except these" }, App.VS_LABEL[Cfg.SkipMode] or "Every wave", function(v)
		Cfg.SkipMode = App.VS_MODE[v] or "all"
		Store.Save()
		VS.Done = {}
		pcall(App.PageUpdate.Match)
	end, 480, 1)
	App.VSList = U.Frame({ Parent = vs, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 3 })
	U.List(Enum.FillDirection.Horizontal, 8, nil, Enum.VerticalAlignment.Center).Parent = App.VSList
	App.VSField = U.Field(App.VSList, "Waves, like 1-10, 15, 30+", 260, 1)
	App.VSField.Text = Cfg.SkipWaves
	local function saveWaves()
		local ranges, bad = VS.Parse(App.VSField.Text)
		Cfg.SkipWaves = VS.Text(ranges)
		App.VSField.Text = Cfg.SkipWaves
		Store.Save()
		VS.Done = {}
		if #bad > 0 then
			App.Flash("Didn't understand: " .. table.concat(bad, ", ") .. ". Use numbers, ranges like 1-10, or 30+ for 30 and up", T.Warn)
		else
			App.Flash(#ranges > 0 and ("Waves saved: " .. Cfg.SkipWaves) or "Wave list cleared", T.Good)
		end
		pcall(App.PageUpdate.Match)
	end
	U.Button(App.VSList, "Save", "primary", saveWaves, nil, 2)
	App.VSField.FocusLost:Connect(function(enter) if enter then saveWaves() end end)
	App.VSNow = U.KV(vs, "Right now", "", 4)
	App.VSFrom = U.KV(vs, "Skip vote", "", 5)
	U.Text({ Parent = vs, Text = "A wave is the number on your screen when the skip vote comes up. If votes don't go through, press the game's skip button once yourself and Eleven learns how.",
		Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 6 })

	local wg = U.Panel(sc, 4, 8)
	local _, slot = U.Section(wg, "Wave source", 0, true)
	U.Button(slot, "Automatic", nil, function()
		Cfg.WaveSource = false
		Store.Save()
		App.ClearWaveRows()
		App.Flash("Wave detection is back to automatic", T.Sub)
	end)
	U.Button(slot, "Choose source", "primary", function() App.ShowWaveSources() end)
	App.WaveFrom = U.KV(wg, "Read from", "", 1)
	U.Text({ Parent = wg, Text = "Wrong wave number? Choose where Eleven reads it from.", Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 2 })
	App.WaveBox = U.Frame({ Parent = wg, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 3 })
	U.List(Enum.FillDirection.Vertical, 4).Parent = App.WaveBox
	App.WaveRows = {}

	-- where base health comes from, the same way
	local bh = U.Panel(sc, 5, 8)
	local _, bslot = U.Section(bh, "Base health source", 0, true)
	U.Button(bslot, "Automatic", nil, function()
		Cfg.BaseSource = false
		Store.Save()
		App.ClearBaseRows()
		App.Flash("Base health is back to automatic", T.Sub)
	end)
	U.Button(bslot, "Choose source", "primary", function() App.ShowBaseSources() end)
	App.BaseFrom = U.KV(bh, "Read from", "", 1)
	U.Text({ Parent = bh, Text = "Base health missing or wrong? Choose where Eleven reads it from.", Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 2 })
	App.BaseBox = U.Frame({ Parent = bh, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 3 })
	U.List(Enum.FillDirection.Vertical, 4).Parent = App.BaseBox
	App.BaseRows = {}

	-- cash goals: "tell me when I can afford X"
	local cg = U.Panel(sc, 3, 8)
	U.Section(cg, "Cash goals", 0)
	U.Text({ Parent = cg, Text = "Eleven tells you the moment you can afford it, even while the window is hidden.", Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 1 })
	local addRow = U.Frame({ Parent = cg, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 2 })
	U.List(Enum.FillDirection.Horizontal, 8, nil, Enum.VerticalAlignment.Center).Parent = addRow
	local amount = U.Field(addRow, "An amount, like 5000 or 12.5k", 220, 1)
	local function addAmount()
		local txt = string.lower(string.gsub(amount.Text, "[%s,%$]", ""))
		local n, suf = string.match(txt, "^(%d+%.?%d*)([km]?)$")
		n = tonumber(n)
		if not n then App.Flash("Type an amount, like 5000 or 12.5k", T.Warn) return end
		n = math.floor(n * (suf == "k" and 1000 or (suf == "m" and 1000000 or 1)))
		amount.Text = ""
		App.AddGoal({ Kind = "amount", Amount = n, Label = "$" .. U.Short(n) })
	end
	U.Button(addRow, "Add", "primary", addAmount, nil, 2)
	amount.FocusLost:Connect(function(enter) if enter then addAmount() end end)
	U.Text({ Parent = cg, Text = "Or a tower from your loadout:", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 3 })
	App.GoalTowers = U.Frame({ Parent = cg, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 4 })
	local gl = U.List(Enum.FillDirection.Horizontal, 6)
	gl.Wraps = true
	gl.Parent = App.GoalTowers
	App.GoalBox = U.Frame({ Parent = cg, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 5 })
	U.List(Enum.FillDirection.Vertical, 4).Parent = App.GoalBox
	App.GoalRows, App.GoalSig, App.GoalTowerSig = {}, nil, nil
end
-- cash goals (for this session; each one goes away once it's been announced)
App.Goals = {}
function App.GoalCost(g)
	if g.Kind == "tower" then return AR.TowerCost(g.Name) end
	return g.Amount
end
function App.AddGoal(g)
	for _, x in ipairs(App.Goals) do
		if x.Label == g.Label then App.Flash(g.Label .. " is already a goal", T.Sub) return end
	end
	if #App.Goals >= 6 then App.Flash("That's 6 goals already - remove one first", T.Warn) return end
	table.insert(App.Goals, g)
	App.GoalSig = nil
	local cost = App.GoalCost(g)
	App.Flash("Goal added: " .. g.Label .. (cost and g.Kind == "tower" and (" ($" .. U.Short(cost) .. ")") or ""), T.Good)
	pcall(App.PageUpdate.Match)
end
function App.CheckGoals(cash)
	if not cash then return end
	for i = #App.Goals, 1, -1 do
		local g = App.Goals[i]
		local cost = App.GoalCost(g)
		if cost and cash >= cost then
			table.remove(App.Goals, i)
			App.GoalSig = nil
			local text = g.Kind == "tower" and ("You can afford " .. g.Label .. " ($" .. U.Short(cost) .. ")") or ("You have " .. g.Label .. " now")
			Con.Event("info", text)
			App.Flash(text, T.Good)
		end
	end
end
function App.RenderGoals()
	for _, r in ipairs(App.GoalRows) do r.Row:Destroy() end
	App.GoalRows = {}
	for i, g in ipairs(App.Goals) do
		local r = U.Frame({ Parent = App.GoalBox, BackgroundColor3 = T.Raised, BackgroundTransparency = 0.5, Size = UDim2.new(1, 0, 0, 46), LayoutOrder = i })
		U.Corner(10).Parent = r
		U.Text({ Parent = r, Text = g.Label, Font = T.Bold, TextSize = 13, TextColor3 = T.Text, Position = UDim2.fromOffset(12, 6), Size = UDim2.new(1, -110, 0, 17) })
		local sub = U.Text({ Parent = r, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Position = UDim2.new(1, -330, 0, 6), Size = UDim2.fromOffset(230, 17), TextXAlignment = Enum.TextXAlignment.Right })
		local bar = U.Progress(r, { Position = UDim2.new(0, 12, 0, 30), Size = UDim2.new(1, -110, 0, 5) })
		U.Button(r, "Remove", "ghost", function()
			for j, x in ipairs(App.Goals) do if x == g then table.remove(App.Goals, j) break end end
			App.GoalSig = nil
			pcall(App.PageUpdate.Match)
		end, 76, nil).Position = UDim2.new(1, -86, 0, 8)
		table.insert(App.GoalRows, { Row = r, Sub = sub, Bar = bar, G = g })
	end
end
function App.ClearWaveRows()
	for _, r in ipairs(App.WaveRows) do r:Destroy() end
	App.WaveRows = {}
end
function App.ShowWaveSources()
	App.ClearWaveRows()
	Tele.RefreshWaves()
	Tele.Wave()
	if #Tele.WaveCands == 0 then
		local f = U.Empty(App.WaveBox, "No wave sources found", "Nothing on screen or in the game data looks like a wave number.", 1, 92)
		table.insert(App.WaveRows, f)
		return
	end
	for i, c in ipairs(Tele.WaveCands) do
		if i > 12 then break end
		local ok, v = pcall(c.Get)
		local r = U.Frame({ Parent = App.WaveBox, BackgroundColor3 = T.Raised, BackgroundTransparency = 0.5, Size = UDim2.new(1, 0, 0, 42), LayoutOrder = i })
		U.Corner(9).Parent = r
		local hidden = c.Kind == "screen" and not Tele.Visible(c.Inst)
		U.Text({ Parent = r, Text = tostring(ok and v or "?"), Font = T.Black, TextSize = 16, TextColor3 = hidden and T.Muted or T.Text, Position = UDim2.fromOffset(14, 0), Size = UDim2.new(0, 50, 1, 0) })
		U.Text({
			Parent = r, Text = (c.Kind == "screen" and (hidden and "hidden text  ·  " or "on screen  ·  ") or (c.Kind .. "  ·  ")) .. c.Label,
			Font = T.Mono, TextSize = 11, TextColor3 = T.Sub, Position = UDim2.fromOffset(70, 0), Size = UDim2.new(1, -160, 1, 0),
		})
		local inUse = Cfg.WaveSource == c.Label
		local use = U.Button(r, inUse and "In use" or "Use", inUse and "primary" or nil, function()
			Cfg.WaveSource = c.Label
			Store.Save()
			App.Flash("Wave is now read from " .. c.Inst.Name, T.Good)
			App.ClearWaveRows()
		end, 70)
		use.AnchorPoint = Vector2.new(1, 0.5)
		use.Position = UDim2.new(1, -8, 0.5, 0)
		table.insert(App.WaveRows, r)
	end
end
function App.ClearBaseRows()
	for _, r in ipairs(App.BaseRows) do r:Destroy() end
	App.BaseRows = {}
end
function App.HpText(hp, max)
	if hp == nil then return "?" end
	return max and (U.Short(hp) .. " / " .. U.Short(max)) or U.Short(hp)
end
function App.ShowBaseSources()
	App.ClearBaseRows()
	Tele.RefreshHp()
	Tele.Hp()
	if #Tele.HpCands == 0 then
		local f = U.Empty(App.BaseBox, "No base health found", "Nothing on screen or in the game data looks like base health. Copy report and send it over so it can be added.", 1, 92)
		table.insert(App.BaseRows, f)
		return
	end
	for i, c in ipairs(Tele.HpCands) do
		if i > 12 then break end
		local ok, hp, max = pcall(c.Get)
		local r = U.Frame({ Parent = App.BaseBox, BackgroundColor3 = T.Raised, BackgroundTransparency = 0.5, Size = UDim2.new(1, 0, 0, 42), LayoutOrder = i })
		U.Corner(9).Parent = r
		local hidden = c.Kind == "screen" and not Tele.Visible(c.Inst)
		U.Text({ Parent = r, Text = ok and App.HpText(hp, max) or "?", Font = T.Black, TextSize = 14, TextColor3 = hidden and T.Muted or T.Text, Position = UDim2.fromOffset(14, 0), Size = UDim2.new(0, 110, 1, 0), TextTruncate = Enum.TextTruncate.AtEnd })
		U.Text({
			Parent = r, Text = (c.Kind == "screen" and (hidden and "hidden text  ·  " or "on screen  ·  ") or (c.Kind .. "  ·  ")) .. c.Label,
			Font = T.Mono, TextSize = 11, TextColor3 = T.Sub, Position = UDim2.fromOffset(130, 0), Size = UDim2.new(1, -220, 1, 0), TextTruncate = Enum.TextTruncate.AtEnd,
		})
		local inUse = Cfg.BaseSource == c.Label
		local use = U.Button(r, inUse and "In use" or "Use", inUse and "primary" or nil, function()
			Cfg.BaseSource = c.Label
			Store.Save()
			App.Flash("Base health is now read from " .. c.Label, T.Good)
			App.ClearBaseRows()
		end, 70)
		use.AnchorPoint = Vector2.new(1, 0.5)
		use.Position = UDim2.new(1, -8, 0.5, 0)
		table.insert(App.BaseRows, r)
	end
end
App.PageUpdate.Match = function()
	local d = App.Data
	-- auto skip
	App.VSList.Visible = Cfg.SkipMode ~= "all"
	local listTxt = Cfg.SkipWaves ~= "" and Cfg.SkipWaves or "none listed"
	local rule = Cfg.SkipMode == "only" and ("only waves " .. listTxt) or (Cfg.SkipMode == "except" and ("every wave except " .. listTxt) or "every wave")
	App.VSNow.Text = Cfg.AutoSkip and (U.Esc(VS.Why or "") .. '<font color="' .. T.Hex(T.Muted) .. '">  ·  ' .. U.Esc(rule) .. "  ·  " .. U.Plural(VS.Votes, "vote") .. "</font>") or "Off"
	local _, from = VS.Call()
	App.VSFrom.Text = U.Esc(from)
	App.MWave.Value.Text = d.Wave ~= nil and tostring(d.Wave) or "–"
	App.MCash.Value.Text = d.Cash ~= nil and ("$" .. U.Short(d.Cash)) or "–"
	App.MCash.Sub.Text = AR.GameCash() and "exact, from the game" or (d.Cash ~= nil and "read from the screen" or "not found yet")
	if d.Hp then
		local f = (d.Max and d.Max > 0) and d.Hp / d.Max or nil
		App.MBase.Value.Text = f and (math.floor(f * 100 + 0.5) .. "%") or U.Short(d.Hp)
		App.MBase.Sub.Text = d.Max and (U.Short(d.Hp) .. " / " .. U.Short(d.Max)) or ""
		App.MBase.Bar.Visible = f ~= nil
		if f then App.MBase.SetBar(f, U.HealthColor(f)) end
	else
		App.MBase.Value.Text = "–"
		App.MBase.Sub.Text = "not found yet"
		App.MBase.Bar.Visible = false
	end
	local bu = Tele.HpUsed
	App.BaseFrom.Text = bu and ((Cfg.BaseSource and "pinned  ·  " or "") .. (bu.Kind == "screen" and "screen text " or (bu.Kind .. " ")) .. U.Esc(bu.Label)) or "nothing found"
	-- cash goals
	local keys = {}
	for _, g in ipairs(App.Goals) do table.insert(keys, g.Label) end
	local sig = table.concat(keys, "|")
	if sig ~= App.GoalSig then
		App.GoalSig = sig
		App.RenderGoals()
	end
	for _, r in ipairs(App.GoalRows) do
		local cost = App.GoalCost(r.G)
		if cost and d.Cash then
			r.Sub.Text = string.format("$%s / $%s  ·  $%s to go", U.Short(d.Cash), U.Short(cost), U.Short(math.max(0, math.ceil(cost - d.Cash))))
			r.Bar(d.Cash / math.max(cost, 1))
		else
			r.Sub.Text = cost and ("$" .. U.Short(cost)) or "cost not known yet"
			r.Bar(0)
		end
	end
	local tsig = table.concat(AR.Loadout, "|")
	if tsig ~= App.GoalTowerSig then
		App.GoalTowerSig = tsig
		for _, c in ipairs(App.GoalTowers:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
		for i, n in ipairs(AR.Loadout) do
			local cost = AR.TowerCost(n)
			U.Button(App.GoalTowers, n .. (cost and ("  $" .. U.Short(cost)) or ""), nil, function()
				App.AddGoal({ Kind = "tower", Name = n, Label = n })
			end, nil, i)
		end
		if #AR.Loadout == 0 then U.Text({ Parent = App.GoalTowers, Text = "Your loadout hasn't been found yet.", Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, Size = UDim2.new(1, 0, 0, 16) }) end
	end
	local u = Tele.WaveUsed
	App.MWave.Sub.Text = u and (Cfg.WaveSource and "pinned source" or "automatic") or "not found yet"
	App.WaveFrom.Text = u and ((Cfg.WaveSource and "pinned  ·  " or "") .. (u.Kind == "screen" and "screen text " or (u.Kind .. " ")) .. U.Esc(u.Inst.Name)) or "nothing found"
end

--// ==========================================================
--// PAGE: PLAYERS
--// ==========================================================
App.PP = App.ScrollPage("Players", "Players", "Everyone in this server and the towers they brought.")
App.PlayerRows, App.PlayersSig = {}, nil
-- towers each player has on the map right now, by type, from the tower list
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
function App.TowerChip(parent, name, n, bright, order)
	local c = U.Frame({ Parent = parent, BackgroundColor3 = T.White, BackgroundTransparency = bright and 0.92 or 0.97, Size = UDim2.fromOffset(0, 26), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = order })
	U.Corner(8).Parent = c
	U.Pad(0, 10, 0, 6).Parent = c
	U.List(Enum.FillDirection.Horizontal, 6, nil, Enum.VerticalAlignment.Center).Parent = c
	local col = T.NameColor(name)
	local sw = U.Frame({ Parent = c, BackgroundColor3 = col, BackgroundTransparency = bright and 0 or 0.6, Size = UDim2.fromOffset(14, 14), LayoutOrder = 1 })
	U.Corner(4).Parent = sw
	U.Text({ Parent = c, Text = U.Esc(name) .. (n > 0 and ('  <font color="' .. T.Hex(T.Sub) .. '">×' .. n .. "</font>") or ""), RichText = true, Font = T.Font, TextSize = 12, TextColor3 = bright and T.Text or T.Muted, AutomaticSize = Enum.AutomaticSize.X, Size = UDim2.fromOffset(0, 26), LayoutOrder = 2, TextTruncate = Enum.TextTruncate.None })
	return c
end
-- a loadout tower as its picture: dimmed when it isn't on the map, how many are placed in the corner, the name on hover
function App.TowerTile(parent, name, n, bright, order)
	local t = U.Frame({ Parent = parent, Size = UDim2.fromOffset(52, 52), LayoutOrder = order })
	App.TowerIcon(t, name, 52, {}, not bright)
	if n > 0 then
		local badge = U.Text({
			Parent = t, Text = "×" .. n, Font = T.Bold, TextSize = 11, TextColor3 = T.White, TextXAlignment = Enum.TextXAlignment.Center,
			BackgroundColor3 = T.Accent, BackgroundTransparency = 0, AnchorPoint = Vector2.new(1, 1), Position = UDim2.new(1, 3, 1, 3),
			Size = UDim2.fromOffset(0, 16), AutomaticSize = Enum.AutomaticSize.X, ZIndex = 4, TextTruncate = Enum.TextTruncate.None,
		})
		U.Corner(UDim.new(1, 0)).Parent = badge
		U.Pad(0, 5, 0, 5).Parent = badge
	end
	local tip = U.Text({
		Parent = t, Text = name, Font = T.Font, TextSize = 11, TextColor3 = T.Text, TextXAlignment = Enum.TextXAlignment.Center,
		BackgroundColor3 = T.Card, BackgroundTransparency = 0.05, AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 0, -4),
		Size = UDim2.fromOffset(0, 18), AutomaticSize = Enum.AutomaticSize.X, Visible = false, ZIndex = 6, TextTruncate = Enum.TextTruncate.None,
	})
	U.Corner(6).Parent = tip
	U.Pad(0, 6, 0, 6).Parent = tip
	t.MouseEnter:Connect(function() tip.Visible = true end)
	t.MouseLeave:Connect(function() tip.Visible = false end)
	return t
end
function App.RenderPlayers(list)
	for _, r in ipairs(App.PlayerRows) do r:Destroy() end
	App.PlayerRows = {}
	for i, x in ipairs(list) do
		local p = x.P
		local card = U.Panel(App.PP.Scroll, i, 10, 14)
		local head = U.Frame({ Parent = card, Size = UDim2.new(1, 0, 0, 40), LayoutOrder = 1 })
		local av = U.New("ImageLabel", {
			Parent = head, BackgroundColor3 = T.Raised, BackgroundTransparency = 0, BorderSizePixel = 0, Size = UDim2.fromOffset(40, 40),
			Image = "rbxthumb://type=AvatarHeadShot&id=" .. tostring(p.UserId) .. "&w=150&h=150",
		})
		U.Corner(UDim.new(1, 0)).Parent = av
		local name = "<b>" .. U.Esc(p.DisplayName) .. "</b>"
		if p.Name ~= p.DisplayName then name = name .. '  <font color="' .. T.Hex(T.Muted) .. '">@' .. U.Esc(p.Name) .. "</font>" end
		U.Text({ Parent = head, Text = name, RichText = true, Font = T.Font, TextSize = 14, TextColor3 = T.Text, Position = UDim2.fromOffset(52, 2), Size = UDim2.new(1, -150, 0, 18) })
		local pl = x.Placed
		local sub
		if x.Loadout then
			sub = pl.N > 0 and (U.Plural(pl.N, "tower") .. " on the map") or "No towers on the map"
		elseif pl.N > 0 then
			sub = "Loadout hidden - showing the towers they've placed"
		else
			sub = "Loadout not visible yet"
		end
		U.Text({ Parent = head, Text = sub, Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Position = UDim2.fromOffset(52, 21), Size = UDim2.new(1, -150, 0, 16) })
		if p == LP then
			local you = U.Pill(head, "You", T.Accent)
			you.AnchorPoint = Vector2.new(1, 0.5)
			you.Position = UDim2.new(1, 0, 0.5, 0)
		end
		local names = x.Loadout or pl.Names
		if #names > 0 then
			local chips = U.Frame({ Parent = card, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 2 })
			local lay = U.List(Enum.FillDirection.Horizontal, 6)
			pcall(function() lay.Wraps = true end)
			lay.Parent = chips
			for j, n in ipairs(names) do
				local cnt = pl.ByKey[AR.Key(n)] or 0
				if App.ImgCan() and App.ImgKey(n) then
					App.TowerTile(chips, n, cnt, cnt > 0 or x.Loadout == nil, j)
				else
					App.TowerChip(chips, n, cnt, cnt > 0 or x.Loadout == nil, j)
				end
			end
		end
		table.insert(App.PlayerRows, card)
	end
end
App.PageUpdate.Players = function()
	local placed = App.PlacedBy()
	local list = {}
	for _, p in ipairs(S.Players:GetPlayers()) do
		table.insert(list, { P = p, Loadout = AR.LoadoutFromSlots(p), Placed = placed[p] or { N = 0, ByKey = {}, Names = {} } })
	end
	table.sort(list, function(a, b)
		if (a.P == LP) ~= (b.P == LP) then return a.P == LP end
		return string.lower(a.P.DisplayName) < string.lower(b.P.DisplayName)
	end)
	local parts = {}
	for _, x in ipairs(list) do
		table.insert(parts, x.P.UserId .. ":" .. x.P.DisplayName .. ":" .. table.concat(x.Loadout or {}, ","))
		for _, name in ipairs(x.Placed.Names) do table.insert(parts, name .. "=" .. x.Placed.ByKey[AR.Key(name)]) end
	end
	local sig = table.concat(parts, "|")
	if sig ~= App.PlayersSig then
		App.PlayersSig = sig
		App.RenderPlayers(list)
	end
end

-- leave the match for the lobby (press twice: a stray click shouldn't end a match)
function App.BackToLobby(btn)
	local now = os.clock()
	if not App.LobbyArm or now - App.LobbyArm > 3 then
		App.LobbyArm = now
		if btn then btn.Text = "Press again" end
		App.Flash("Press Go to lobby again to leave this match", T.Warn)
		task.delay(3, function()
			if App.LobbyArm == now then
				App.LobbyArm = nil
				if btn then btn.Text = "Go to lobby" end
			end
		end)
		return
	end
	App.LobbyArm = nil
	if Cfg.LoadAfterTeleport then pcall(App.QueueTeleport) end
	if not App.LobbyFailHooked then
		App.LobbyFailHooked = true
		pcall(function()
			On(S.TeleportService.TeleportInitFailed, function(player, _, msg)
				if player ~= LP or not App.LobbyLeaving then return end
				App.LobbyLeaving = false
				if App.LobbyBtn then App.LobbyBtn.Text = "Go to lobby" end
				App.Flash("Couldn't go to the lobby: " .. tostring(msg), T.Bad)
				Con.Log("WARN", "back to lobby failed: " .. tostring(msg))
			end)
		end)
	end
	local ok, err = pcall(function() S.TeleportService:Teleport(PLACE.Lobby, LP) end)
	if ok then
		App.LobbyLeaving = true
		if btn then btn.Text = "Leaving..." end
		App.Flash("Going back to the lobby...", T.Accent)
		Con.Log("INFO", "back to lobby")
	else
		if btn then btn.Text = "Go to lobby" end
		App.Flash("Couldn't go to the lobby: " .. tostring(err), T.Bad)
		Con.Log("WARN", "back to lobby: " .. tostring(err))
	end
end

--// ==========================================================
--// PAGE: SETTINGS
--// ==========================================================
App.PS = App.ScrollPage("Settings", "Settings", "Saved automatically.")
App.KeyBtns = {}
function App.KeyRow(parent, title, key, order)
	local _, slot = U.OptionRow(parent, title, nil, order, 140)
	local b = U.Button(slot, Cfg[key], nil, function(btn)
		if App.Binding and App.Binding.Btn == btn then
			App.Binding = nil
			btn.Text = Cfg[key]
			return
		end
		if App.Binding then pcall(function() App.Binding.Btn.Text = Cfg[App.Binding.Key] end) end
		App.Binding = { Key = key, Btn = btn, At = os.clock() }
		btn.Text = "Press a key..."
	end, 130)
	App.KeyBtns[key] = b
end
do
	local sc = App.PS.Scroll
	-- the profile in use
	local pr = U.Panel(sc, -1, 10)
	U.Section(pr, "Profile", 0)
	local _, pslot = U.OptionRow(pr, "Profile in use", "Each profile keeps its own settings. Make one for each way you play, or each account.", 1, 200)
	local pname = U.Pill(pslot, "", T.Accent, 1)
	U.Button(pslot, "Profiles", nil, function() App.Go("Profiles") end, nil, 2)
	function App.SetProfRow()
		local e = Prof.Get()
		U.SetPill(pname, e and e.Name or "Main", T.AccentHi)
	end
	App.SetProfRow()
	-- appearance
	local look = U.Panel(sc, 1, 10)
	U.Section(look, "Appearance", 0)
	local _, aslot = U.OptionRow(look, "Accent colour", "Used for switches, selections and highlights.", 1, 170)
	App.Swatches = {}
	for i, a in ipairs(T.ACCENTS) do
		local b = U.Text({ Class = "TextButton", Parent = aslot, Text = "", BackgroundColor3 = a[2], BackgroundTransparency = 0, Size = UDim2.fromOffset(22, 22), LayoutOrder = i })
		U.Corner(UDim.new(1, 0)).Parent = b
		local ring = U.Stroke(1, T.White, 2)
		ring.Parent = b
		App.Swatches[a[1]] = ring
		b.MouseButton1Click:Connect(function()
			Cfg.Accent = a[1]
			Store.Save()
			T.SetAccent(a[1])
			Theme.Apply()
			Reg.Dirty = true
			App.Flash("Accent colour: " .. a[1], T.Accent)
		end)
	end
	Theme.Paint(aslot, function()
		for name, ring in pairs(App.Swatches) do ring.Transparency = name == T.AccentName and 0 or 1 end
	end)
	U.Divider(look, 2)
	local _, sslot = U.OptionRow(look, "Interface size", "Bigger or smaller window. It always fits your screen.", 3, 220)
	local SIZES = { ["90%"] = 0.9, ["100%"] = 1, ["110%"] = 1.1, ["125%"] = 1.25 }
	local cur = "100%"
	for k, v in pairs(SIZES) do if math.abs(v - (tonumber(Cfg.UIScale) or 1)) < 0.01 then cur = k end end
	U.Segmented(sslot, { "90%", "100%", "110%", "125%" }, cur, function(v)
		Cfg.UIScale = SIZES[v] or 1
		Store.Save()
		App.Fit()
	end, 220)
	U.Divider(look, 4)
	App.OptionSwitch(look, "Tower pictures", "Each tower's picture instead of its letters, on Players, Loadout and Abilities. Downloaded once.", "TowerPics", 5, function()
		App.PlayersSig = nil
		pcall(App.RenderLoadout)
		App.ABSig = nil
	end)

	local ov = U.Panel(sc, 2, 10)
	U.Section(ov, "Overlay", 0)
	App.OptionSwitch(ov, "Top bar", "Wave, cash and your automation at the top of the screen. Click a pill to switch it.", "StatusHud", 1, function() pcall(App.UpdateHud) end)
	U.Divider(ov, 2)
	local _, ovl = U.OptionRow(ov, "Layout", "Move, resize or hide the top bar, notifications and the guide.", 3, 140)
	U.Button(ovl, "Edit layout", "primary", function() OV.Edit(true) end, 120)
	U.Divider(ov, 4)
	local _, ovp = U.OptionRow(ov, "Preset", "Picking one puts every widget back in its place.", 5, 280)
	table.insert(OV.Sets.Preset, (U.Segmented(ovp, OV.PRESET_NAMES, OV.Data().Preset, function(v) OV.PickPreset(v) end, 280)))
	U.Divider(ov, 6)
	local _, zslot = U.OptionRow(ov, "Overlay size", "Auto picks it from your screen height.", 7, 280)
	table.insert(OV.Sets.Size, (U.Segmented(zslot, OV.SIZE_NAMES, OV.SizeName(), function(v) OV.PickSize(v) end, 280)))
	U.Divider(ov, 8)
	App.OptionSwitch(ov, "Notifications while hidden", "Pop-ups like \"Replaced EDJ\" even when the window is hidden.", "Toasts", 9)

	local world = U.Panel(sc, 3, 10)
	U.Section(world, "In the world", 0)
	App.OptionSwitch(world, "Floating tags", "Hash, name and level above each of your towers.", "Tags", 1, function() App.Layout() end)
	U.Divider(world, 2)
	App.OptionSwitch(world, "Glow", "Colour each of your towers by its hash.", "Glow", 3)

	local keys = U.Panel(sc, 4, 10)
	U.Section(keys, "Keyboard", 0)
	App.KeyRow(keys, "Show / hide Eleven", "ToggleKey", 1)
	U.Divider(keys, 2)
	App.KeyRow(keys, "Quit Eleven", "UnloadKey", 3)
	U.Divider(keys, 4)
	local _, eslot = U.OptionRow(keys, "Cancel a pick, the camera or the inspector", nil, 5, 60)
	U.Pill(eslot, "Esc", T.Sub)

	if not Live.Lobby then
		local mt = U.Panel(sc, 0, 10)
		U.Section(mt, "This match", 0)
		local _, lslot = U.OptionRow(mt, "Back to the lobby", "Leave this match and go to the TDX lobby. Eleven starts again there.", 1, 140)
		App.LobbyBtn = U.Button(lslot, "Go to lobby", "danger", function(btn) App.BackToLobby(btn) end, 130)
	end

	local det = U.Panel(sc, 5, 10)
	U.Section(det, "Troubleshooting", 0)
	U.Text({ Parent = det, Text = "If towers are missing from the list, try these in order.", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 1 })
	local acts = U.Frame({ Parent = det, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 2 })
	U.List(Enum.FillDirection.Horizontal, 8).Parent = acts
	U.Button(acts, "Pick a tower", "primary", function() App.BeginPick() end, nil, 1)
	U.Button(acts, "Find tower list", nil, function() task.spawn(Hash.DeepScan) end, nil, 2)
	U.Button(acts, "Rescan folders", nil, function() D.Scan() Reg.Dirty = true App.Flash("Folders rescanned", T.Sub) end, nil, 3)
	U.Divider(det, 3)
	App.OptionSwitch(det, "Log tower remotes", "Writes every place / upgrade / sell call to the console and the report.", "SpyLog", 4)
	U.Divider(det, 5)
	App.OptionSwitch(det, "Start again after a teleport", "Eleven starts by itself in your next match, even if your executor's auto-execute doesn't run after a teleport.", "LoadAfterTeleport", 6,
		function() if Cfg.LoadAfterTeleport then pcall(App.QueueTeleport) end end)
	U.Divider(det, 7)
	App.OptionSwitch(det, "Open in the lobby", "Eleven opens a smaller window in the lobby, with auto join. Off: it only shows a notice there.", "LobbyWindow", 8)

	local reset = U.Panel(sc, 6, 10)
	U.Section(reset, "Reset", 0)
	local racts = U.Frame({ Parent = reset, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 1 })
	U.List(Enum.FillDirection.Horizontal, 8).Parent = racts
	U.Button(racts, "Centre the window", nil, function()
		App.Holder.Position = UDim2.fromScale(0.5, 0.5)
		Cfg.WinPos = false
		Store.Save()
		App.Flash("Window moved back to the middle. Edit layout moves the widgets.", T.Sub)
	end, nil, 1)
	App.ResetArmed = 0
	U.Button(racts, "Reset all settings", "danger", function()
		if os.clock() - App.ResetArmed > 3 then
			App.ResetArmed = os.clock()
			App.Flash("Click again to reset every setting (the placement format is kept)", T.Warn)
			return
		end
		App.ResetArmed = 0
		local keep = Cfg.PlaceFormat
		for k, v in pairs(DEFAULTS) do Cfg[k] = type(v) == "table" and table.clone(v) or v end
		Cfg.PlaceFormat = keep
		Cfg.Page = "Settings"
		Store.Save()
		Store.Flush()
		App.Flash("Settings reset - reloading the look", T.Good)
		task.defer(App.Rebuild)
	end, nil, 2)
end

--// ==========================================================
--// PAGE: PROFILES
--// ==========================================================
App.PPr = App.ScrollPage("Profiles", "Profiles", "Each profile keeps its own settings and notes.")
App.MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
-- "today 14:02", "yesterday 09:15", "3 Dec", "3 Dec 2025"
function App.When(t)
	if type(t) ~= "number" or t <= 0 then return "never" end
	local now = os.time()
	local d, n, y = os.date("*t", t), os.date("*t", now), os.date("*t", now - 86400)
	local hm = string.format("%02d:%02d", d.hour, d.min)
	if d.year == n.year and d.yday == n.yday then return "today " .. hm end
	if d.year == y.year and d.yday == y.yday then return "yesterday " .. hm end
	return d.day .. " " .. App.MONTHS[d.month] .. (d.year ~= n.year and (" " .. d.year) or "")
end
function App.AccentOf(name)
	for _, a in ipairs(T.ACCENTS) do if a[1] == name then return a[2] end end
	return T.ACCENTS[1][2]
end
-- what a profile does, as chips
function App.ProfChips(parent, c)
	local function chip(text, on, order, col) U.Chip(parent, text, col or (on and T.Good or T.Muted), order) end
	chip(c.AutoReplace and "Auto-replace" or "Auto-replace off", c.AutoReplace, 1)
	chip(c.AutoAbility and "Auto-ability" or "Auto-ability off", c.AutoAbility, 2)
	local skip = c.SkipMode == "only" and "some waves" or (c.SkipMode == "except" and "all but some" or "every wave")
	chip(c.AutoSkip and ("Auto skip · " .. skip) or "Auto skip off", c.AutoSkip, 3)
	chip(c.AutoJoin and ("Auto join · " .. tostring(c.JoinPick)) or "Auto join off", c.AutoJoin, 4)
	chip(tostring(c.Accent), true, 5, App.AccentOf(c.Accent))
end
App.ProfArm = {}
function App.UseProfile(id)
	local e = Prof.Get(id)
	if not e then return end
	local ok, why = Prof.Pick(id)
	if not ok then App.Flash(why or "Couldn't switch profiles", T.Bad) return end
	App.Flash("Switching to " .. e.Name .. "...", T.Accent)
	if not App.Restart() then
		App.RenderProfiles()
		App.Flash("Picked " .. e.Name .. ". Run Eleven again to start with it (this executor can't restart it by itself).", T.Warn)
	end
end
function App.NewProfile(fromId)
	local id, why = Prof.Create(nil, fromId)
	if not id then App.Flash(why or "Couldn't add a profile", T.Bad) return end
	App.RenderProfiles()
	local e = Prof.Get(id)
	App.Flash((fromId and "Copied as " or "Added ") .. (e and e.Name or "a profile") .. ". Click its name to rename it.", T.Good)
	local box = App.ProfNames[id]
	if box then pcall(function() box:CaptureFocus() end) end
end
do
	local sc = App.PPr.Scroll
	U.Button(App.PPr.Tools, "New profile", "primary", function() App.NewProfile(nil) end, nil, 1)
	-- this Roblox account
	local acct = U.Panel(sc, 1, 10)
	local top = U.Frame({ Parent = acct, Size = UDim2.new(1, 0, 0, 44), LayoutOrder = 1 })
	local pic = U.New("ImageLabel", {
		Parent = top, BackgroundColor3 = T.Raised, BackgroundTransparency = 0, Size = UDim2.fromOffset(44, 44),
		Image = "rbxthumb://type=AvatarHeadShot&id=" .. tostring(LP.UserId) .. "&w=150&h=150",
	})
	U.Corner(UDim.new(1, 0)).Parent = pic
	U.Text({ Parent = top, Text = LP.DisplayName ~= "" and LP.DisplayName or LP.Name, Font = T.Bold, TextSize = 15, TextColor3 = T.Text, Position = UDim2.fromOffset(58, 3), Size = UDim2.new(1, -58, 0, 20) })
	App.ProfAcct = U.Text({ Parent = top, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, RichText = true, Position = UDim2.fromOffset(58, 25), Size = UDim2.new(1, -58, 0, 16) })
	U.Divider(acct, 2)
	local linkRow, lslot = U.OptionRow(acct, "Always open this profile on this account", "Other accounts keep using the profile you pick on them. Handy for alts.", 3, 44)
	App.ProfLinkRow = linkRow
	App.ProfLinkSet = U.Switch(lslot, Prof.LinkOf() ~= nil, function(v)
		Prof.Link(v)
		App.RenderProfiles()
		local e = Prof.Get()
		App.Flash(v and ("This account always opens with " .. (e and e.Name or "this profile")) or "This account uses the profile you picked last", v and T.Good or T.Sub)
	end)
	local _, cslot = U.Section(sc, "Your profiles", 2, true)
	App.ProfCount = U.Pill(cslot, "", T.Sub, 1)
	App.ProfList = U.Frame({ Parent = sc, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 3 })
	U.List(Enum.FillDirection.Vertical, 10).Parent = App.ProfList
	U.Text({
		Parent = sc, Text = "Shared by every profile: what Eleven learned about the game (placing, selling, voting, auto join), your macros and guides, the keys and where the window sits.",
		Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, TextWrapped = true, Size = UDim2.new(1, 0, 0, 32), LayoutOrder = 4,
	})
end
function App.ProfCard(e, order, idx)
	local isCur = e.Id == Prof.Cur
	local c = Prof.ReadCfg(e.Id)
	local col = App.AccentOf(c.Accent)
	local card = U.Card(App.ProfList, order)
	card.Name = "Profile_" .. e.Id
	U.Pad(14, 16, 14, 16).Parent = card
	U.List(Enum.FillDirection.Vertical, 10).Parent = card
	if isCur then
		local st = U.Stroke(0.55, T.Accent, 1.5)
		st.Parent = card
		Theme.Bind(st, "Color", function() return T.Accent end)
	end
	-- name, dates, where it's in use
	local head = U.Frame({ Parent = card, Size = UDim2.new(1, 0, 0, 40), LayoutOrder = 1 })
	local pills = U.Frame({ Parent = head, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, 0), Size = UDim2.new(0, 240, 0, 20) })
	U.List(Enum.FillDirection.Horizontal, 6, Enum.HorizontalAlignment.Right, Enum.VerticalAlignment.Center).Parent = pills
	if isCur then U.Pill(pills, "IN USE", T.Good, 9) end
	local n = 0
	for uid, pid in pairs(idx.Accounts) do
		if pid == e.Id and n < 3 then
			n += 1
			U.Pill(pills, uid == Prof.UserKey() and "This account" or ("@" .. tostring(idx.Names[uid] or uid)), T.Info, n)
		end
	end
	local _, initials = U.Avatar(head, U.Initials(e.Name), col, 40)
	local nameBox = U.New("TextBox", {
		Parent = head, Text = e.Name, PlaceholderText = "Name", PlaceholderColor3 = T.Muted, Font = T.Bold, TextSize = 15, TextColor3 = T.Text,
		TextXAlignment = Enum.TextXAlignment.Left, ClearTextOnFocus = false, BackgroundColor3 = T.Raised, BackgroundTransparency = 1, BorderSizePixel = 0,
		Position = UDim2.fromOffset(46, -2), Size = UDim2.new(1, -290, 0, 24), ClipsDescendants = true,
	}, { U.Corner(6), U.Pad(0, 6, 0, 6) })
	local nameSt = U.Stroke(1)
	nameSt.Parent = nameBox
	App.ProfNames[e.Id] = nameBox
	local gen = App.ProfGen
	nameBox.Focused:Connect(function()
		nameBox.BackgroundTransparency = 0
		nameSt.Color = T.Accent
		nameSt.Transparency = 0.2
		pcall(function()
			nameBox.CursorPosition = #nameBox.Text + 1
			nameBox.SelectionStart = 1
		end)
	end)
	nameBox.FocusLost:Connect(function(_, input)
		nameBox.BackgroundTransparency = 1
		nameSt.Transparency = 1
		if gen ~= App.ProfGen or not nameBox.Parent then return end   -- the page was redrawn: nothing to save from this box
		local okK, key = pcall(function() return input.KeyCode end)
		local esc = okK and key == Enum.KeyCode.Escape
		if esc or nameBox.Text == e.Name then
			nameBox.Text = e.Name
			return
		end
		local name, why = Prof.Rename(e.Id, nameBox.Text)
		if not name then
			nameBox.Text = e.Name
			App.Flash(why or "Couldn't rename it", T.Warn)
			return
		end
		-- update this card in place (redrawing would eat the click that took the cursor out of the box)
		e.Name = name
		nameBox.Text = name
		initials.Text = U.Initials(name)
		App.ProfDrawn = App.ProfSig(Prof.Idx)
		pcall(App.PaintProfLabel)
		if App.SetProfRow then pcall(App.SetProfRow) end
		App.Flash("Renamed to " .. name, T.Good)
	end)
	local runs = U.Plural(e.Uses, "start") .. "  ·  " .. U.Plural(e.Matches, "match", "matches")
	U.Text({
		Parent = head, Text = "Created " .. App.When(e.Created) .. "  ·  last used " .. App.When(e.LastUsed) .. "  ·  " .. runs,
		Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Position = UDim2.fromOffset(52, 22), Size = UDim2.new(1, -52, 0, 16),
	})
	-- what it does
	local chips = U.Frame({ Parent = card, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 2 })
	local lay = U.List(Enum.FillDirection.Horizontal, 6)
	pcall(function() lay.Wraps = true end)
	lay.Parent = chips
	App.ProfChips(chips, c)
	-- your own notes
	local notes = U.New("TextBox", {
		Parent = card, Text = e.Notes or "", PlaceholderText = "Notes: what it's for, which account, which maps...", PlaceholderColor3 = T.Muted,
		Font = T.Regular, TextSize = 12, TextColor3 = T.Text, TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top,
		TextWrapped = true, MultiLine = true, ClearTextOnFocus = false, BackgroundColor3 = T.Raised, BackgroundTransparency = 0, BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, 46), ClipsDescendants = true, LayoutOrder = 3,
	}, { U.Corner(8), U.Pad(7, 10, 7, 10) })
	local nst = U.Stroke(0.9)
	nst.Parent = notes
	notes.Focused:Connect(function() U.Tween(nst, 0.15, { Color = T.Accent, Transparency = 0.2 }) end)
	notes.FocusLost:Connect(function()
		U.Tween(nst, 0.2, { Color = T.White, Transparency = 0.9 })
		if gen ~= App.ProfGen or not notes.Parent then return end
		if notes.Text == (e.Notes or "") then return end
		local saved = Prof.SetNotes(e.Id, notes.Text)
		if saved then
			e.Notes = saved
			if notes.Text ~= saved then notes.Text = saved end
			App.ProfDrawn = App.ProfSig(Prof.Idx)
			App.Flash("Notes saved", T.Sub)
		end
	end)
	-- actions
	local acts = U.Frame({ Parent = card, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 4 })
	U.List(Enum.FillDirection.Horizontal, 8).Parent = acts
	if isCur then
		U.Button(acts, "In use", "ghost", function() App.Flash(e.Name .. " is the profile in use", T.Sub) end, 96, 1)
	else
		U.Button(acts, "Use", "primary", function() App.UseProfile(e.Id) end, 96, 1)
	end
	U.Button(acts, "Rename", nil, function() pcall(function() nameBox:CaptureFocus() end) end, nil, 2)
	U.Button(acts, "Copy", nil, function() App.NewProfile(e.Id) end, nil, 3)
	if e.Id ~= "main" and not isCur then
		U.Button(acts, "Delete", "danger", function(btn)
			if os.clock() - (App.ProfArm[e.Id] or 0) > 3 then
				App.ProfArm[e.Id] = os.clock()
				btn.Text = "Press again"
				task.delay(3, function() if btn.Parent and os.clock() - (App.ProfArm[e.Id] or 0) >= 2.9 then btn.Text = "Delete" end end)
				return
			end
			App.ProfArm[e.Id] = nil
			local ok, why = Prof.Delete(e.Id)
			if not ok then App.Flash(why or "Couldn't delete it", T.Bad) return end
			App.RenderProfiles()
			App.Flash("Deleted " .. e.Name, T.Sub)
		end, 96, 4)
	end
	return card
end
-- what the page shows; it's only redrawn when this changes
function App.ProfSig(idx)
	local parts = { Prof.Cur, tostring(Cfg.AutoReplace), tostring(Cfg.AutoAbility), tostring(Cfg.AutoSkip), tostring(Cfg.SkipMode),
		tostring(Cfg.AutoJoin), tostring(Cfg.JoinPick), tostring(Cfg.Accent) }
	for _, e in ipairs(idx.List) do
		table.insert(parts, table.concat({ e.Id, e.Name, e.Notes or "", e.Created, e.LastUsed, e.Uses, e.Matches }, ","))
	end
	local links = {}
	for uid, id in pairs(idx.Accounts) do table.insert(links, uid .. "=" .. id .. "=" .. tostring(idx.Names[uid])) end
	table.sort(links)
	table.insert(parts, table.concat(links, ","))
	return table.concat(parts, "|")
end
function App.ProfTyping()
	local ok, box = pcall(function() return S.UserInputService:GetFocusedTextBox() end)
	return ok and box ~= nil and box:IsDescendantOf(App.PPr.Frame)
end
-- every refresh of the page: look at the file every 2 seconds (another Roblox window may change it), redraw only if
-- something changed, and never while you're typing a name or notes
function App.RefreshProfiles()
	if App.ProfTyping() then return end
	local idx = Prof.Idx
	if os.clock() - (App.ProfReadAt or -99) >= 2 then
		idx = Prof.Read()
		App.ProfReadAt = os.clock()
	end
	if idx and App.ProfSig(idx) == App.ProfDrawn then return end
	App.RenderProfiles(idx)
end
function App.RenderProfiles(idx)
	App.ProfGen = (App.ProfGen or 0) + 1
	App.ProfNames = {}
	for _, ch in ipairs(App.ProfList:GetChildren()) do if ch:IsA("GuiObject") then ch:Destroy() end end
	idx = idx or Prof.Read()
	Prof.Idx = idx
	App.ProfReadAt = os.clock()
	App.ProfDrawn = App.ProfSig(idx)
	if not Store.Can then
		U.Empty(App.ProfList, "Profiles need file saving", "This executor has no writefile, so Eleven can't keep more than one profile.", 1)
	end
	-- the one in use first, then the most recently used
	local list = table.clone(idx.List)
	if not Prof.Find(idx, Prof.Cur) then   -- deleted from another window: keep showing it until Eleven starts again
		table.insert(list, { Id = Prof.Cur, Name = "Profile", Notes = "", Created = os.time(), LastUsed = os.time(), Uses = 1, Matches = 0 })
	end
	table.sort(list, function(a, b)
		if (a.Id == Prof.Cur) ~= (b.Id == Prof.Cur) then return a.Id == Prof.Cur end
		if a.LastUsed ~= b.LastUsed then return a.LastUsed > b.LastUsed end
		return a.Created < b.Created
	end)
	for i, e in ipairs(list) do App.ProfCard(e, i + 1, idx) end
	U.SetPill(App.ProfCount, #idx.List .. " of " .. Prof.MAX, T.Sub)
	local e = Prof.Get()
	local name = U.Esc(e and e.Name or "Main")
	App.ProfAcct.Text = "@" .. U.Esc(LP.Name) .. "  ·  opens with <b>" .. name .. "</b>" .. (Prof.LinkOf() and "  ·  always" or "")
	App.ProfLinkSet(Prof.LinkOf() ~= nil)
	pcall(App.PaintProfLabel)
	if App.SetProfRow then pcall(App.SetProfRow) end
end
App.ProfNames = {}
App.PageUpdate.Profiles = App.RefreshProfiles
pcall(App.RenderProfiles)

--// ==========================================================
--// PAGE: ABOUT
--// ==========================================================
App.PAb = App.ScrollPage("About", "About", "")
do
	local sc = App.PAb.Scroll
	local hero = U.Card(sc, 1, { Size = UDim2.new(1, 0, 0, 120), AutomaticSize = Enum.AutomaticSize.None })
	local g = U.New("UIGradient", { Rotation = 0, Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.82), NumberSequenceKeypoint.new(1, 1) }), Parent = hero })
	Theme.Bind(g, "Color", function() return ColorSequence.new(T.Accent, T.Card) end)
	U.Logo(hero, 64, { Position = UDim2.new(0, 24, 0.5, -32) })
	U.Text({ Parent = hero, Text = "Eleven", Font = T.Black, TextSize = 26, TextColor3 = T.Text, Position = UDim2.fromOffset(104, 26), Size = UDim2.fromOffset(0, 30), AutomaticSize = Enum.AutomaticSize.X })
	U.Text({ Parent = hero, Text = "Version " .. VERSION, Font = T.Font, TextSize = 13, TextColor3 = T.Sub, Position = UDim2.fromOffset(104, 58), Size = UDim2.new(1, -120, 0, 16) })
	U.Text({ Parent = hero, Text = "Tower HUD and automation for Tower Defense X", Font = T.Regular, TextSize = 13, TextColor3 = T.Muted, Position = UDim2.fromOffset(104, 78), Size = UDim2.new(1, -120, 0, 16) })

	local caps = U.Panel(sc, 2, 10)
	U.Section(caps, "This executor", 0)
	local chips = U.Frame({ Parent = caps, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 1 })
	local lay = U.List(Enum.FillDirection.Horizontal, 8)
	pcall(function() lay.Wraps = true end)
	lay.Parent = chips
	local function cap(name, ok, order) U.Chip(chips, name .. (ok and "" or "  ·  missing"), ok and T.Good or T.Bad, order) end
	cap("Remote hook", typeof(hookmetamethod) == "function", 1)
	cap("Memory scan", typeof(getgc) == "function", 2)
	cap("Clipboard", typeof(setclipboard) == "function" or typeof(toclipboard) == "function", 3)
	cap("Settings file", Store.Can, 4)
	local exec = "unknown"
	pcall(function()
		if typeof(identifyexecutor) == "function" then
			local n, v = identifyexecutor()
			exec = tostring(n) .. (v and (" " .. tostring(v)) or "")
		end
	end)
	App.AboutExec = U.KV(caps, "Executor", exec, 2)

	local help = U.Panel(sc, 3, 10)
	U.Section(help, "Something not working?", 0)
	U.Text({ Parent = help, Text = "Copy a report of everything Eleven sees and send it in. It has no account details.", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 1 })
	local row = U.Frame({ Parent = help, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 2 })
	U.List(Enum.FillDirection.Horizontal, 8).Parent = row
	U.Button(row, "Copy report", "primary", function() App.Report() end, nil, 1)

	local perf = U.Panel(sc, 4, 2)
	U.Section(perf, "Performance  ·  last minute", 0)
	App.AboutPerf = {
		Frame = U.KV(perf, "Eleven's work per frame", "measuring...", 1),
		Share = U.KV(perf, "Share of a 60 FPS frame", "", 2),
		Worst = U.KV(perf, "Slowest moment", "", 3),
		Sent = U.KV(perf, "Requests sent to the game", "", 4),
	}
	U.Text({ Parent = perf, Text = "Requests are placements, upgrades and abilities. Eleven sends nothing else. Glow on many towers costs some FPS while the window is open; hiding the window turns it off.",
		Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 5 })

	local keys = U.Panel(sc, 5, 2)
	U.Section(keys, "Shortcuts", 0)
	App.AboutKeys = {
		Toggle = U.KV(keys, "Show / hide", Cfg.ToggleKey, 1),
		Quit = U.KV(keys, "Quit", Cfg.UnloadKey, 2),
	}
	U.KV(keys, "Cancel / close", "Esc", 3)
end
App.PageUpdate.About = function()
	local p = Perf.Summary()
	if p.Secs < 2 then return end
	local share = p.PerFrame / (1000 / 60) * 100
	local col = share < 3 and T.Good or (share < 10 and T.Warn or T.Bad)
	App.AboutPerf.Frame.Text = string.format("%.2f ms", p.PerFrame)
	App.AboutPerf.Share.Text = string.format("%.1f%%", share)
	App.AboutPerf.Share.TextColor3 = col
	App.AboutPerf.Worst.Text = string.format("%.1f ms", p.Worst)
	App.AboutPerf.Sent.Text = p.Sent == 0 and "none" or (p.Sent .. (p.Sent == 1 and " request" or " requests"))
end

--// ==========================================================
--// NOTIFICATIONS (a widget, top right by default; also while the window is hidden if you want)
--// ==========================================================
App.ToastList = {}
App.TOAST_H, App.TOAST_GAP, App.TOAST_MAX = 62, 8, 4
-- shown while the window is open even when you hid the widget: they're how the window answers you
OV.Toasts = OV.Add("toasts", "Notifications", App.ToastGui, {
	Ghost = Vector2.new(330, 62), Hint = "Notifications stack here. Pinned to the bottom, they stack upwards.",
	Shown = function() return #App.ToastList > 0 end,
	Always = function() return App.Visible and not App.Minimized end,
	OnRefresh = function(r)
		local up = r.A[2] == 1
		OV.Toasts.GhostF.AnchorPoint = Vector2.new(0, up and 1 or 0)
		OV.Toasts.GhostF.Position = UDim2.fromScale(0, up and 1 or 0)
	end,
})
OV.Toasts.HitFrames = function()
	local out = {}
	for _, t in ipairs(App.ToastList) do table.insert(out, t.F) end
	return out
end
App.ToastHolder = U.Frame({ Name = "Toasts", Parent = OV.Toasts.F, Size = UDim2.fromOffset(330, App.TOAST_MAX * (App.TOAST_H + App.TOAST_GAP) - App.TOAST_GAP) })
-- newest first, from the edge the widget is pinned to; they slide in from the nearest side of the screen
function App.ToastSpot(i)
	local r = OV.Rec("toasts")
	local y = (i - 1) * (App.TOAST_H + App.TOAST_GAP)
	if r.A[2] == 1 then y = App.ToastHolder.Size.Y.Offset - App.TOAST_H - y end
	return y, r.A[1] == 0 and -360 or 360
end
function App.Restack()
	for i, t in ipairs(App.ToastList) do
		U.Tween(t.F, 0.3, { Position = UDim2.fromOffset(0, (App.ToastSpot(i))) })
	end
end
function App.DropToast(t)
	local i = table.find(App.ToastList, t)
	if not i then return end
	table.remove(App.ToastList, i)
	local _, side = App.ToastSpot(1)
	U.Tween(t.F, 0.3, { Position = UDim2.fromOffset(side, t.F.Position.Y.Offset) })
	task.delay(0.32, function() pcall(function() t.F:Destroy() end) end)
	App.Restack()
end
function App.Flash(text, col)
	if not Live.Alive or not App.ToastHolder or not App.ToastHolder.Parent then return end
	local open = App.Visible and not App.Minimized
	if not open and (not Cfg.Toasts or OV.Rec("toasts").H) then return end
	col = col or T.Accent
	text = tostring(text)
	-- the same message twice in a row: refresh it instead of stacking a copy
	local top = App.ToastList[1]
	if top and top.Text == text then
		top.Token += 1
		local tok = top.Token
		top.Bar.Size = UDim2.fromScale(1, 0)
		U.Tween(top.Bar, 3.6, { Size = UDim2.new(0, 0, 0, 2) }, Enum.EasingStyle.Linear)
		task.delay(3.6, function() if top.Token == tok then App.DropToast(top) end end)
		return
	end
	local y0, side = App.ToastSpot(1)
	local f = U.Frame({ Parent = App.ToastHolder, BackgroundColor3 = T.Card, BackgroundTransparency = 0.04, Size = UDim2.new(1, 0, 0, App.TOAST_H), Position = UDim2.fromOffset(side, y0), ClipsDescendants = true })
	U.Corner(12).Parent = f
	U.Stroke(0.88).Parent = f
	local ring = U.Frame({ Parent = f, BackgroundColor3 = col, BackgroundTransparency = 0.82, Position = UDim2.new(0, 14, 0.5, -14), Size = UDim2.fromOffset(28, 28) })
	U.Corner(UDim.new(1, 0)).Parent = ring
	local dot = U.Frame({ Parent = ring, BackgroundColor3 = col, BackgroundTransparency = 0, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(10, 10) })
	U.Corner(UDim.new(1, 0)).Parent = dot
	U.Text({ Parent = f, Text = "Eleven", Font = T.Bold, TextSize = 13, TextColor3 = T.Text, Position = UDim2.fromOffset(54, 10), Size = UDim2.new(1, -110, 0, 16) })
	U.Text({ Parent = f, Text = os.date("%H:%M"), Font = T.Regular, TextSize = 11, TextColor3 = T.Muted, TextXAlignment = Enum.TextXAlignment.Right, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -14, 0, 11), Size = UDim2.fromOffset(50, 14) })
	U.Text({ Parent = f, Text = text, Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, TextWrapped = true, TextYAlignment = Enum.TextYAlignment.Top, Position = UDim2.fromOffset(54, 28), Size = UDim2.new(1, -68, 0, 30) })
	local bar = U.Frame({ Parent = f, BackgroundColor3 = col, BackgroundTransparency = 0.3, AnchorPoint = Vector2.new(0, 1), Position = UDim2.fromScale(0, 1), Size = UDim2.new(1, 0, 0, 2) })
	local t = { F = f, Text = text, Bar = bar, Token = 1 }
	table.insert(App.ToastList, 1, t)
	while #App.ToastList > App.TOAST_MAX do App.DropToast(App.ToastList[#App.ToastList]) end
	OV.Refresh(OV.Toasts)
	App.Restack()
	U.Tween(bar, 3.6, { Size = UDim2.new(0, 0, 0, 2) }, Enum.EasingStyle.Linear)
	task.delay(3.6, function() if t.Token == 1 then App.DropToast(t) end end)
end

--// ==========================================================
--// MINIMISE (yellow) -> pill at the top of the screen
--// ==========================================================
App.Mini = U.Text({
	Class = "TextButton", Parent = App.Root, Text = "", BackgroundColor3 = T.Card, BackgroundTransparency = 0.04,
	AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 12), Size = UDim2.fromOffset(300, 40), Visible = false, ClipsDescendants = true,
})
U.Corner(UDim.new(1, 0)).Parent = App.Mini
U.Stroke(0.86).Parent = App.Mini
U.Logo(App.Mini, 28, { Position = UDim2.fromOffset(6, 6) })
App.MiniText = U.Text({ Parent = App.Mini, Text = "Eleven", RichText = true, Font = T.Font, TextSize = 13, TextColor3 = T.Text, Position = UDim2.fromOffset(44, 0), Size = UDim2.new(1, -86, 1, 0) })
App.MiniDots = {}
for i = 1, 2 do
	local d = U.Frame({ Parent = App.Mini, BackgroundColor3 = T.Muted, BackgroundTransparency = 0, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -16 - (i - 1) * 12, 0.5, 0), Size = UDim2.fromOffset(7, 7) })
	U.Corner(UDim.new(1, 0)).Parent = d
	App.MiniDots[i] = d
end
function App.Minimize()
	App.Minimized = true
	U.Tween(App.Scale, 0.22, { Scale = (App.BaseScale or 1) * 0.9 })
	task.delay(0.2, function()
		if App.Minimized then
			App.Holder.Visible = false
			pcall(App.UpdateHud)
			OV.Refresh(OV.Toasts)
		end
	end)
end
function App.Restore()
	App.Minimized = false
	App.Mini.Visible = false
	App.Holder.Visible = true
	pcall(App.UpdateHud)
	OV.Refresh(OV.Toasts)
	if App.RowsStale then pcall(App.Sync) end
	App.Scale.Scale = (App.BaseScale or 1) * 0.92
	U.Tween(App.Scale, 0.32, { Scale = App.BaseScale or 1 }, Enum.EasingStyle.Back)
end
App.Mini.MouseButton1Click:Connect(function() App.Restore() end)
-- the pill only shows while Eleven teaches you something (it says what to do), or when the top bar is off
function App.PillWanted()
	return App.Minimized and not App.Holder.Visible and (AA.Teaching ~= nil or AJ.Teaching ~= nil or not OV.TopOn())
end
function App.SyncPill()
	local want = App.PillWanted() and true or false
	if App.Mini.Visible == want then return end
	App.Mini.Visible = want
	if want then
		App.Mini.Size = UDim2.fromOffset(40, 40)
		U.Tween(App.Mini, 0.4, { Size = UDim2.fromOffset(300, 40) }, Enum.EasingStyle.Back)
	end
end
function App.OpenWindow()
	if OV.Editing then OV.Edit(false) end
	if App.Minimized then App.Restore() end
	if not App.Visible then App.SetVisible(true) end
end
-- the logo on the top bar and the show / hide key
function App.ToggleWindow()
	if OV.Editing then OV.Edit(false) return end
	if App.Minimized then
		App.Restore()
		if not App.Visible then App.SetVisible(true) end
		return
	end
	App.SetVisible(not App.Visible)
end

--// ==========================================================
--// GUIDE WINDOW  (while you follow a guide: what to do now and next)
--// ==========================================================
OV.Guide = OV.Add("guide", "Guide", App.GuideGui, {
	Ghost = Vector2.new(330, 150), Hint = "Your guide shows here when you press Begin on the Guides page: the step to do now, Back and Next, and what's after it.",
	Shown = function() return GD.Run ~= nil end,
})
App.GuideCard = U.Frame({ Parent = OV.Guide.F, BackgroundColor3 = T.Card, BackgroundTransparency = 0.04, Size = UDim2.fromOffset(330, 0),
	AutomaticSize = Enum.AutomaticSize.Y, Visible = false })
OV.Guide.HitFrames = function() return { App.GuideCard } end
U.Corner(14).Parent = App.GuideCard
U.Stroke(0.84).Parent = App.GuideCard
U.Pad(12, 14, 12, 14).Parent = App.GuideCard
U.List(Enum.FillDirection.Vertical, 10).Parent = App.GuideCard
do
	local c = App.GuideCard
	-- header: drag handle, name, step count, close
	App.GWHead = U.Text({ Class = "TextButton", Parent = c, Text = "", Size = UDim2.new(1, 0, 0, 34), LayoutOrder = 0 })
	U.Text({ Parent = App.GWHead, Text = "GUIDE", Font = T.Bold, TextSize = 10, TextColor3 = T.AccentHi, Size = UDim2.new(1, -40, 0, 13) })
	App.GWName = U.Text({ Parent = App.GWHead, Text = "", Font = T.Bold, TextSize = 14, TextColor3 = T.Text, Position = UDim2.fromOffset(0, 15), Size = UDim2.new(1, -150, 0, 18), TextTruncate = Enum.TextTruncate.AtEnd })
	App.GWCount = U.Text({ Parent = App.GWHead, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Right, AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -66, 0, 15), Size = UDim2.fromOffset(80, 18) })
	-- fold it down to the step and Back / Next
	local fold = U.Text({ Class = "TextButton", Parent = App.GWHead, Text = "–", Font = T.Bold, TextSize = 16, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Center,
		AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -32, 0, 4), Size = UDim2.fromOffset(28, 28), BackgroundColor3 = T.White, BackgroundTransparency = 0.95 })
	U.Corner(8).Parent = fold
	App.GWFold = fold
	fold.MouseButton1Click:Connect(function()
		local r = OV.Rec("guide")
		r.C = not r.C
		OV.SetRec("guide", r)
		App.GWDrawn = nil
		pcall(App.UpdateGuide)
	end)
	local x = U.Text({ Class = "TextButton", Parent = App.GWHead, Text = "×", Font = T.Bold, TextSize = 18, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Center,
		AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, 4), Size = UDim2.fromOffset(28, 28), BackgroundColor3 = T.White, BackgroundTransparency = 0.95 })
	U.Corner(8).Parent = x
	App.GWClose = x
	x.MouseButton1Click:Connect(function()
		local g = GD.Run and GD.Run.G
		GD.End()
		App.GDSig = nil
		App.Flash(g and ("Stopped following " .. g.Name) or "Guide closed", T.Sub)
		pcall(App.UpdateGuide)
	end)
	-- the loadout it needs, and what you're missing
	App.GWLoad = U.Frame({ Parent = c, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 1 })
	U.List(Enum.FillDirection.Vertical, 6).Parent = App.GWLoad
	App.GWIcons = U.Frame({ Parent = App.GWLoad, Size = UDim2.new(1, 0, 0, 28), LayoutOrder = 1 })
	U.List(Enum.FillDirection.Horizontal, 5, nil, Enum.VerticalAlignment.Center).Parent = App.GWIcons
	App.GWLoadText = U.Text({ Parent = App.GWLoad, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 15), LayoutOrder = 2 })
	-- wave and cash
	App.GWInfo = U.Text({ Parent = c, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, RichText = true, Size = UDim2.new(1, 0, 0, 15), LayoutOrder = 2 })
	-- the step to do now
	App.GWNow = U.Frame({ Parent = c, BackgroundColor3 = T.Accent, BackgroundTransparency = 0.86, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 3 })
	U.Corner(10).Parent = App.GWNow
	U.Pad(10, 12, 10, 12).Parent = App.GWNow
	App.GWNowIcon = U.Frame({ Parent = App.GWNow, Size = UDim2.fromOffset(44, 44) })
	local txt = U.Frame({ Parent = App.GWNow, Position = UDim2.fromOffset(54, 0), Size = UDim2.new(1, -54, 0, 0), AutomaticSize = Enum.AutomaticSize.Y })
	U.List(Enum.FillDirection.Vertical, 3).Parent = txt
	App.GWNowWave = U.Text({ Parent = txt, Text = "", Font = T.Bold, TextSize = 11, TextColor3 = T.AccentHi, Size = UDim2.new(1, 0, 0, 13), LayoutOrder = 1 })
	App.GWNowText = U.Text({ Parent = txt, Text = "", Font = T.Bold, TextSize = 15, TextColor3 = T.Text, TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 18), LayoutOrder = 2 })
	App.GWNowTip = U.Text({ Parent = txt, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Text, TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 15), LayoutOrder = 3 })
	App.GWNowState = U.Text({ Parent = txt, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, TextWrapped = true, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 15), LayoutOrder = 4 })
	-- back / next
	local btns = U.Frame({ Parent = c, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 4 })
	U.List(Enum.FillDirection.Horizontal, 8, Enum.HorizontalAlignment.Right, Enum.VerticalAlignment.Center).Parent = btns
	App.GWBack = U.Button(btns, "Back", nil, function() GD.Back() pcall(App.UpdateGuide) end, 70, 1)
	App.GWNext = U.Button(btns, "Next", "primary", function()
		local R = GD.Run
		if R and R.I > #R.G.Steps then
			GD.End()
			App.GDSig = nil
			App.Flash("Guide finished. Nice.", T.Good)
		else
			GD.Next()
		end
		pcall(App.UpdateGuide)
	end, 90, 2)
	-- what's after it
	App.GWNextL = U.Text({ Parent = c, Text = "UP NEXT", Font = T.Bold, TextSize = 10, TextColor3 = T.Muted, Size = UDim2.new(1, 0, 0, 12), LayoutOrder = 5 })
	App.GWList = U.Frame({ Parent = c, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 6 })
	U.List(Enum.FillDirection.Vertical, 4).Parent = App.GWList
end
-- what the step needs from you right now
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
	if s.K == "place" and s.Tower then
		-- placed them all, now the level
		if have and what and what ~= "placed" then return have .. " of " .. need .. " " .. what .. "  ·  upgrade them", T.Sub end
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
function App.UpdateGuide()
	local R = GD.Run
	App.GuideCard.Visible = R ~= nil
	OV.Refresh(OV.Guide)
	if not R then App.GWDrawn = nil return end
	-- folded: just the step to do and Back / Next
	local folded = OV.Rec("guide").C
	App.GWFold.Text = folded and "+" or "–"
	App.GWInfo.Visible = not folded
	local g = R.G
	local n = #g.Steps
	local done = R.I > n
	App.GWName.Text = g.Name
	App.GWCount.Text = done and "done" or ("step " .. R.I .. " of " .. n)
	local d = App.Data or {}
	local sep = '<font color="' .. T.Hex(T.Muted) .. '">  ·  </font>'
	local bits = {}
	if g.Map and g.Map ~= "" then
		local now = not Live.Lobby and SR.MapName() or nil
		local other = now and now ~= SR.UNKNOWN and not SR.MapSame(now, g.Map)
		table.insert(bits, other and ('<font color="' .. T.Hex(T.Warn) .. '">for ' .. U.Esc(g.Map) .. ", this is " .. U.Esc(now) .. "</font>") or U.Esc(g.Map))
	end
	if not Live.Lobby then
		if d.Wave ~= nil then table.insert(bits, "Wave <b>" .. tostring(d.Wave) .. "</b>") end
		if d.Cash ~= nil then table.insert(bits, "Cash <b>$" .. U.Short(d.Cash) .. "</b>") end
	else
		table.insert(bits, "Lobby")
	end
	App.GWInfo.Text = table.concat(bits, sep)
	-- the loadout: always in the lobby, else until the first step is done or while something's missing
	local check, missing = GD.LoadoutCheck(g)
	local showLoad = #check > 0 and (Live.Lobby or R.I <= 1 or (missing or 0) > 0) and not folded
	App.GWLoad.Visible = showLoad
	local sig = table.concat({ tostring(R.Rev or 0), R.I, tostring(g.Updated), tostring(missing), tostring(showLoad), tostring(Live.Lobby), tostring(folded) }, "|")
	if sig ~= App.GWDrawn then
		App.GWDrawn = sig
		for _, c in ipairs(App.GWIcons:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
		local miss = {}
		for i, x in ipairs(check) do
			App.TowerIcon(App.GWIcons, x.Name, 26, { LayoutOrder = i }, x.Have == false)
			if x.Have == false then table.insert(miss, x.Name) end
		end
		if missing == nil then
			App.GWLoadText.Text = "Needs: " .. table.concat((function() local t = {} for _, x in ipairs(check) do table.insert(t, x.Name) end return t end)(), ", ")
			App.GWLoadText.TextColor3 = T.Sub
		elseif #miss > 0 then
			App.GWLoadText.Text = "Not in your loadout: " .. table.concat(miss, ", ")
			App.GWLoadText.TextColor3 = T.Warn
		else
			App.GWLoadText.Text = "Your loadout has every tower it needs"
			App.GWLoadText.TextColor3 = T.Good
		end
		-- now
		for _, c in ipairs(App.GWNowIcon:GetChildren()) do c:Destroy() end
		local s = g.Steps[R.I]
		if done then
			App.GWNowWave.Text = ""
			App.GWNowText.Text = "Guide finished"
			App.GWNowTip.Text = "Every step is done. Press End to close the window."
			App.GWNowTip.Visible = true
			U.Avatar(App.GWNowIcon, "✓", T.Good, 44)
			App.GWNext.Text = "End"
		else
			App.GWNowWave.Text = s.Wave and ("WAVE " .. s.Wave) or ("STEP " .. R.I)
			App.GWNowText.Text = GD.Describe(s)
			App.GWNowTip.Text = s.Tip or ""
			App.GWNowTip.Visible = s.Tip ~= nil
			if s.Tower then App.TowerIcon(App.GWNowIcon, s.Tower, 44)
			else U.Avatar(App.GWNowIcon, s.K == "note" and "i" or "!", T.Accent, 44) end
			App.GWNext.Text = "Next"
		end
		App.GWBack.Visible = R.I > 1
		-- up next
		for _, c in ipairs(App.GWList:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
		local shown = 0
		for i = R.I + 1, math.min(n, R.I + 3) do
			local x = g.Steps[i]
			shown += 1
			local r = U.Frame({ Parent = App.GWList, Size = UDim2.new(1, 0, 0, 22), LayoutOrder = i })
			if x.Tower then App.TowerIcon(r, x.Tower, 20, { Position = UDim2.fromOffset(0, 1) }) end
			U.Text({ Parent = r, Text = (x.Wave and ("W" .. x.Wave .. "  ") or "") .. GD.Describe(x), Font = T.Font, TextSize = 12, TextColor3 = T.Sub,
				Position = UDim2.fromOffset(28, 0), Size = UDim2.new(1, -28, 1, 0), TextTruncate = Enum.TextTruncate.AtEnd })
		end
		App.GWNextL.Visible = shown > 0 and not folded
		App.GWList.Visible = shown > 0 and not folded
		-- a step that just got done by itself: a little flash
		if R.MovedAt and os.clock() - R.MovedAt < 1 then
			App.GWNow.BackgroundTransparency = 0.55
			U.Tween(App.GWNow, 0.6, { BackgroundTransparency = 0.86 })
		end
	end
	if not done then
		local s = g.Steps[R.I]
		local text, col = App.GuideState(s)
		App.GWNowState.Text = text
		App.GWNowState.TextColor3 = col
		App.GWNowState.Visible = true
	else
		App.GWNowState.Visible = false
	end
end

--// ==========================================================
--// TOP BAR  (a widget: the match at a glance, your automation as pills you can click, and the way into the window)
--// ==========================================================
function OV.TopOn() return Cfg.StatusHud and not OV.Rec("topbar").H end
OV.Top = OV.Add("topbar", "Top bar", App.Hud, {
	Shown = function() return Cfg.StatusHud and Live.Alive and not App.Mini.Visible end,
})
App.Top = {}
do
	local TB = App.Top
	local stack = U.Frame({ Name = "Stack", Parent = OV.Top.F, Size = UDim2.new(), AutomaticSize = Enum.AutomaticSize.XY })
	U.List(Enum.FillDirection.Vertical, 6, Enum.HorizontalAlignment.Center).Parent = stack
	-- the bar: dark glass with a soft light from the top
	local bar = U.Frame({ Name = "Bar", Parent = stack, BackgroundColor3 = T.White, BackgroundTransparency = 0.03, Size = UDim2.fromOffset(0, 48), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = 1 })
	U.New("UIGradient", { Parent = bar, Rotation = 90, Color = ColorSequence.new(T.Card:Lerp(T.Hover, 0.55), T.Card) })
	U.Corner(16).Parent = bar
	U.Stroke(0.85).Parent = bar
	U.Pad(0, 7, 0, 7).Parent = bar
	U.List(Enum.FillDirection.Horizontal, 2, nil, Enum.VerticalAlignment.Center).Parent = bar
	TB.Bar = bar
	local function hoverable(b, rest)
		b.MouseEnter:Connect(function() b.BackgroundTransparency = 0.9 end)
		b.MouseLeave:Connect(function() b.BackgroundTransparency = rest end)
	end
	-- the logo opens and closes the window
	local logo = U.Text({ Class = "TextButton", Name = "Logo", Parent = bar, Text = "", BackgroundColor3 = T.White, BackgroundTransparency = 1, Size = UDim2.fromOffset(36, 36), LayoutOrder = 1 })
	U.Corner(11).Parent = logo
	U.Logo(logo, 28, { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5) })
	hoverable(logo, 1)
	logo.MouseButton1Click:Connect(function() U.Safe("top bar logo", App.ToggleWindow) end)
	TB.Logo = logo
	local function sep(order)
		local holder = U.Frame({ Parent = bar, Size = UDim2.fromOffset(9, 24), LayoutOrder = order })
		U.Line(holder, true, { Position = UDim2.fromOffset(4, 0), BackgroundTransparency = 0.9 })
		return holder
	end
	sep(2)
	-- the numbers: a small label over a big value
	local stats = U.Frame({ Name = "Stats", Parent = bar, Size = UDim2.fromOffset(0, 48), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = 3 })
	U.List(Enum.FillDirection.Horizontal, 0, nil, Enum.VerticalAlignment.Center).Parent = stats
	TB.Stats = {}
	for i = 1, 4 do
		local b = U.Frame({ Parent = stats, Size = UDim2.fromOffset(0, 48), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = i })
		U.Pad(0, 10, 0, 10).Parent = b
		U.New("UISizeConstraint", { Parent = b, MinSize = Vector2.new(50, 48), MaxSize = Vector2.new(10000, 48) })
		local k = U.Text({ Parent = b, Text = "", Font = T.Bold, TextSize = 10, TextColor3 = T.Muted, Position = UDim2.fromOffset(0, 8), Size = UDim2.fromOffset(0, 12), AutomaticSize = Enum.AutomaticSize.X })
		local v = U.Text({ Parent = b, Text = "–", Font = T.Black, TextSize = 17, TextColor3 = T.Text, Position = UDim2.fromOffset(0, 21), Size = UDim2.fromOffset(0, 20), AutomaticSize = Enum.AutomaticSize.X })
		local cap = U.New("UISizeConstraint", { Parent = v, MaxSize = Vector2.new(10000, 20) })
		TB.Stats[i] = { B = b, K = k, V = v, Cap = cap }
	end
	sep(4)
	-- automation: a pill each, click to switch it
	local pills = U.Frame({ Name = "Pills", Parent = bar, Size = UDim2.fromOffset(0, 48), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = 5 })
	U.List(Enum.FillDirection.Horizontal, 6, nil, Enum.VerticalAlignment.Center).Parent = pills
	U.Pad(0, 4, 0, 4).Parent = pills
	local function pill(order, label, onClick)
		local b = U.Text({ Class = "TextButton", Parent = pills, Text = "", BackgroundColor3 = T.White, BackgroundTransparency = 0.95, Size = UDim2.fromOffset(0, 28), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = order })
		U.Corner(UDim.new(1, 0)).Parent = b
		local st = U.Stroke(0.9)
		st.Parent = b
		U.Pad(0, 12, 0, 10).Parent = b
		U.List(Enum.FillDirection.Horizontal, 7, nil, Enum.VerticalAlignment.Center).Parent = b
		local dot = U.Frame({ Parent = b, BackgroundColor3 = T.Muted, BackgroundTransparency = 0, Size = UDim2.fromOffset(7, 7), LayoutOrder = 1 })
		U.Corner(UDim.new(1, 0)).Parent = dot
		local l = U.Text({ Parent = b, Text = label, Font = T.Font, TextSize = 12, TextColor3 = T.Sub, Size = UDim2.fromOffset(0, 28), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = 2 })
		b.MouseButton1Click:Connect(function() U.Safe("top bar " .. label, onClick) end)
		return { B = b, Dot = dot, L = l, St = st }
	end
	local function toggle(key) return function() App.SetOption(key, not Cfg[key]) pcall(App.UpdateHud) end end
	TB.Replace = pill(1, "Replace", toggle("AutoReplace"))
	TB.Ability = pill(2, "Abilities", toggle("AutoAbility"))
	TB.Skip = pill(3, "Skip", toggle("AutoSkip"))
	TB.Macro = pill(4, "Macro", function()
		if not SR.Playing() then App.OpenWindow() App.Go("Macro") return end
		if SR.Play.State == "paused" then SR.Resume() else SR.Pause() end
	end)
	TB.Join = pill(5, "Auto join", toggle("AutoJoin"))
	sep(6)
	-- edit layout
	local lay = U.Text({ Class = "TextButton", Name = "Layout", Parent = bar, Text = "", BackgroundColor3 = T.White, BackgroundTransparency = 1, Size = UDim2.fromOffset(34, 34), LayoutOrder = 7 })
	U.Corner(10).Parent = lay
	local _, setIcon = App.Icon("settings", lay, { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5) })
	setIcon(T.Sub)
	lay.MouseEnter:Connect(function() lay.BackgroundTransparency = 0.9 setIcon(T.Text) end)
	lay.MouseLeave:Connect(function() lay.BackgroundTransparency = 1 setIcon(T.Sub) end)
	lay.MouseButton1Click:Connect(function() U.Safe("edit layout", OV.Edit, true) end)
	TB.Layout = lay
	-- under the bar: what the automation is busy with, only while it is
	local now = U.Frame({ Name = "Now", Parent = stack, BackgroundColor3 = T.Card, BackgroundTransparency = 0.08, Size = UDim2.fromOffset(0, 28), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = 2, Visible = false })
	U.Corner(10).Parent = now
	U.Stroke(0.9).Parent = now
	U.Pad(0, 12, 0, 12).Parent = now
	U.List(Enum.FillDirection.Horizontal, 16, nil, Enum.VerticalAlignment.Center).Parent = now
	TB.Now = now
	TB.Items = {}
	for i = 1, 3 do
		local it = U.Frame({ Parent = now, Size = UDim2.fromOffset(0, 28), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = i, Visible = false })
		U.List(Enum.FillDirection.Horizontal, 7, nil, Enum.VerticalAlignment.Center).Parent = it
		local dot = U.Frame({ Parent = it, BackgroundColor3 = T.Warn, BackgroundTransparency = 0, Size = UDim2.fromOffset(6, 6), LayoutOrder = 1 })
		U.Corner(UDim.new(1, 0)).Parent = dot
		local l = U.Text({ Parent = it, Text = "", Font = T.Font, TextSize = 12, TextColor3 = T.Sub, Size = UDim2.fromOffset(0, 28), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = 2 })
		U.New("UISizeConstraint", { Parent = l, MaxSize = Vector2.new(320, 28) })
		l.TextTruncate = Enum.TextTruncate.AtEnd
		TB.Items[i] = { F = it, Dot = dot, L = l }
	end
end
OV.Top.HitFrames = function() return { App.Top.Bar, App.Top.Now } end
-- on: green · busy: amber · recording: red · off: grey
function App.PaintPill(p, state, text)
	local col = (state == "on" and T.Good) or (state == "busy" and T.Warn) or (state == "rec" and T.Bad) or T.Muted
	local off = state == "off"
	p.Dot.BackgroundColor3 = col
	p.B.BackgroundColor3 = off and T.White or col
	p.B.BackgroundTransparency = off and 0.95 or 0.86
	p.St.Color = off and T.White or col
	p.St.Transparency = off and 0.9 or 0.55
	p.L.TextColor3 = off and T.Sub or T.Text
	if text and p.L.Text ~= text then p.L.Text = text end
end
function App.SetStat(i, key, value, col, wide)
	local s = App.Top.Stats[i]
	s.B.Visible = key ~= nil
	if not key then return end
	if s.K.Text ~= key then s.K.Text = key end
	value = tostring(value)
	if s.V.Text ~= value then s.V.Text = value end
	s.V.TextColor3 = col or T.Text
	s.V.Font = wide and T.Font or T.Black
	s.V.TextSize = wide and 14 or 17
	s.V.TextTruncate = wide and Enum.TextTruncate.AtEnd or Enum.TextTruncate.None
	s.Cap.MaxSize = Vector2.new(wide and 280 or 10000, 20)
end
-- what's happening right now, one short line each
function App.TopActivity()
	local items = {}
	if Live.Lobby then
		if AJ.Teaching then table.insert(items, { "Teaching auto join: follow the steps on the pill", T.Warn }) end
		return items
	end
	if Cfg.AutoReplace then
		local work = App.ARWork()
		if #work > 0 then
			local w = work[1]
			local t = (w.Busy and (w.Up and "Upgrading " or "Placing ") or "Waiting: ") .. w.Name .. ((not w.Busy and w.Why) and (" (" .. w.Why .. ")") or "")
			if #work > 1 then t = t .. "  ·  " .. (#work - 1) .. " more" end
			table.insert(items, { t, T.Warn })
		end
	end
	if SR.Playing() and SR.Play.Why and tostring(SR.Play.Why) ~= "" then
		table.insert(items, { "Replay: " .. tostring(SR.Play.Why), SR.Play.State == "paused" and T.Warn or T.Good })
	end
	if Cfg.AutoAbility then
		local any, ready, soon = App.NextAbility()
		if any and ready == 0 and soon < math.huge and soon > 0 and soon <= 5 then table.insert(items, { "Next ability in " .. math.ceil(soon) .. "s", T.Good }) end
	end
	return items
end
function App.UpdateTop()
	local TB = App.Top
	local d = App.Data or {}
	if Live.Lobby then
		local e = Prof.Get()
		App.SetStat(1, "PROFILE", e and e.Name or "Main")
		App.SetStat(2, "AUTO JOIN", AJ.Why or "Waiting", nil, true)
		App.SetStat(3, nil)
		App.SetStat(4, nil)
		TB.Replace.B.Visible, TB.Ability.B.Visible, TB.Skip.B.Visible, TB.Macro.B.Visible = false, false, false, false
		TB.Join.B.Visible = true
		App.PaintPill(TB.Join, AJ.Teaching and "busy" or (Cfg.AutoJoin and "on" or "off"))
	else
		App.SetStat(1, "WAVE", d.Wave ~= nil and tostring(d.Wave) or "–")
		App.SetStat(2, "CASH", d.Cash ~= nil and ("$" .. U.Short(d.Cash)) or "–")
		local base, bcol = "–", nil
		if d.Hp then
			if d.Max and d.Max > 0 then
				local f = math.clamp(d.Hp / d.Max, 0, 1)
				base, bcol = math.floor(f * 100 + 0.5) .. "%", U.HealthColor(f)
			else
				base = U.Short(d.Hp)
			end
		end
		App.SetStat(3, "BASE", base, bcol)
		App.SetStat(4, "TOWERS", tostring((App.MineCount())))
		TB.Join.B.Visible = false
		TB.Replace.B.Visible, TB.Ability.B.Visible, TB.Skip.B.Visible = true, true, true
		local waiting = Cfg.AutoReplace and #AR.Queue or 0
		App.PaintPill(TB.Replace, not Cfg.AutoReplace and "off" or (waiting > 0 and "busy" or "on"), waiting > 0 and ("Replace  " .. waiting) or "Replace")
		App.PaintPill(TB.Ability, Cfg.AutoAbility and "on" or "off")
		App.PaintPill(TB.Skip, Cfg.AutoSkip and "on" or "off")
		local P = SR.Play
		if SR.Recording and SR.Rec then
			TB.Macro.B.Visible = true
			App.PaintPill(TB.Macro, "rec", "Rec  " .. #SR.Rec.Steps)
		elseif SR.Playing() then
			TB.Macro.B.Visible = true
			local at = math.min(P.I, #P.Rec.Steps) .. "/" .. #P.Rec.Steps
			App.PaintPill(TB.Macro, P.State == "paused" and "busy" or "on", (P.State == "paused" and "Paused  " or "Replay  ") .. at)
		else
			TB.Macro.B.Visible = false
		end
	end
	local items = App.TopActivity()
	for i, it in ipairs(TB.Items) do
		local x = items[i]
		it.F.Visible = x ~= nil
		if x then
			if it.L.Text ~= x[1] then it.L.Text = x[1] end
			it.Dot.BackgroundColor3 = x[2]
		end
	end
	TB.Now.Visible = #items > 0
end
function App.UpdateHud()
	App.SyncPill()
	-- the pill (while Eleven teaches you something, or with the top bar off) has its own short line
	if App.Mini.Visible then
		local sec = '<font color="' .. T.Hex(T.Sub) .. '">'
		local w = 300
		if Live.Lobby then
			App.MiniText.Text = "<b>Eleven</b>" .. sec .. "  ·  Lobby  ·  " .. U.Esc(AJ.Why or "") .. "</font>"
			w = AJ.Teaching and 520 or 300
		elseif AA.Teaching then
			App.MiniText.Text = "<b>Eleven</b>" .. sec .. "  ·  Teaching " .. U.Esc(AA.Teaching.Name) .. ": use it now and aim it</font>"
			w = 520
		else
			local d = App.Data or {}
			App.MiniText.Text = "<b>Eleven</b>" .. sec .. "  ·  " .. (d.Wave ~= nil and ("Wave " .. d.Wave .. "  ·  ") or "") .. U.Plural((App.MineCount()), "tower") .. "</font>"
		end
		if App.Mini.Size.X.Offset >= 280 and App.Mini.Size.X.Offset ~= w then App.Mini.Size = UDim2.fromOffset(w, 40) end
		App.MiniDots[2].BackgroundColor3 = Cfg.AutoReplace and (#AR.Queue > 0 and T.Warn or T.Good) or T.Muted
		App.MiniDots[1].BackgroundColor3 = Cfg.AutoAbility and T.Good or T.Muted
	end
	OV.Refresh(OV.Top)
	if OV.Top.F.Visible then App.UpdateTop() end
	if App.UpdateTowersOverlay then App.UpdateTowersOverlay() end
end

--// ==========================================================
--// TOWERS ON SCREEN  (widgets: the tower rail and its tower card, the next upgrade, the cash goal)
--// ==========================================================
OV.Rail = OV.Add("towers", "Towers", App.Hud, {
	Ghost = Vector2.new(204, 150), Hint = "Your towers show here in a match: picture, level and abilities. Click one for its card.",
	Shown = function() return Live.Alive and not Live.Lobby and (App.RL.Count or 0) > 0 end,
})
App.RL = { Rows = {}, W = 204, H = 42, Count = 0 }
do
	local RL = App.RL
	-- the rail and the card side by side, both centred so opening the card never moves the rail
	RL.Wrap = U.Frame({ Name = "Wrap", Parent = OV.Rail.F, Size = UDim2.new(), AutomaticSize = Enum.AutomaticSize.XY })
	U.List(Enum.FillDirection.Horizontal, 8, nil, Enum.VerticalAlignment.Center).Parent = RL.Wrap
	RL.Col = U.Frame({ Name = "Rail", Parent = RL.Wrap, Size = UDim2.new(), AutomaticSize = Enum.AutomaticSize.XY, LayoutOrder = 1 })
	U.List(Enum.FillDirection.Vertical, 4).Parent = RL.Col
	local head = U.Frame({ Name = "Head", Parent = RL.Col, Size = UDim2.fromOffset(RL.W, 18), LayoutOrder = 0 })
	RL.HeadT = U.Text({ Parent = head, Text = "YOUR TOWERS", Font = T.Bold, TextSize = 10, TextColor3 = T.Sub, Position = UDim2.fromOffset(8, 0), Size = UDim2.new(1, -16, 1, 0) })
	RL.More = U.Text({ Class = "TextButton", Name = "More", Parent = RL.Col, Text = "", Font = T.Font, TextSize = 12, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Center,
		BackgroundColor3 = T.Card, BackgroundTransparency = 0.2, Size = UDim2.fromOffset(RL.W, 28), LayoutOrder = 999, Visible = false })
	U.Corner(10).Parent = RL.More
	U.Stroke(0.9).Parent = RL.More
	RL.More.MouseButton1Click:Connect(function() U.Safe("tower rail more", function() App.OpenWindow() App.Go("Towers") end) end)
	-- the tower card: what you'd open the window for, right beside the rail
	RL.Card = U.Frame({ Name = "Card", Parent = RL.Wrap, BackgroundColor3 = T.Card, BackgroundTransparency = 0.03, Size = UDim2.fromOffset(256, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 2, Visible = false })
	U.Corner(14).Parent = RL.Card
	U.Stroke(0.84).Parent = RL.Card
	U.Pad(12, 14, 12, 14).Parent = RL.Card
	U.List(Enum.FillDirection.Vertical, 8).Parent = RL.Card
end
OV.Rail.HitFrames = function() return { App.RL.Col, App.RL.Card } end
OV.Rail.Body = App.RL.Wrap
-- a row in the rail (made once, then reused: a 30-tower late game doesn't rebuild anything)
function App.RailRow(i)
	local RL = App.RL
	local r = RL.Rows[i]
	if r then return r end
	r = {}
	r.B = U.Text({ Class = "TextButton", Name = "Row" .. i, Parent = RL.Col, Text = "", BackgroundColor3 = T.Card, BackgroundTransparency = 0.08, Size = UDim2.fromOffset(RL.W, RL.H), LayoutOrder = i, AutoButtonColor = false })
	U.Corner(12).Parent = r.B
	r.St = U.Stroke(0.88)
	r.St.Parent = r.B
	r.Icon = U.Frame({ Name = "Icon", Parent = r.B, Position = UDim2.fromOffset(6, 5), Size = UDim2.fromOffset(32, 32) })
	r.Name = U.Text({ Parent = r.B, Text = "", Font = T.Bold, TextSize = 13, TextColor3 = T.Text, Position = UDim2.fromOffset(46, 5), Size = UDim2.new(1, -112, 0, 17), TextTruncate = Enum.TextTruncate.AtEnd })
	r.Lv = U.Text({ Parent = r.B, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Sub, Position = UDim2.fromOffset(46, 22), Size = UDim2.new(1, -112, 0, 14), TextTruncate = Enum.TextTruncate.AtEnd })
	r.Pill = U.Pill(r.B, "", T.Sub)
	r.Pill.AnchorPoint = Vector2.new(1, 0.5)
	r.Pill.Position = UDim2.new(1, -8, 0.5, 0)
	r.B.MouseEnter:Connect(function() r.B.BackgroundColor3 = T.Hover end)
	r.B.MouseLeave:Connect(function() r.B.BackgroundColor3 = T.Card end)
	r.B.MouseButton1Click:Connect(function() U.Safe("tower rail", App.RailClick, r) end)
	RL.Rows[i] = r
	return r
end
function App.RailIcon(r, name, dim)
	local key = tostring(name) .. (dim and "|dim" or "")
	if r.IconKey == key then return end
	r.IconKey = key
	for _, c in ipairs(r.Icon:GetChildren()) do c:Destroy() end
	App.TowerIcon(r.Icon, name, 32, nil, dim)
end
-- the first ability on a tower that you'd want to know about: "Ready", "8s", or "Aim"
function App.RailAbility(obj)
	local list = AB.List(obj)
	local pick
	for _, a in ipairs(list) do if a.Auto then pick = a break end end
	pick = pick or list[1]
	if not pick then return nil end
	if not pick.Auto then return "Aim", T.Sub, pick end
	if AB.Ready(pick.Ab) then return "Ready", T.Good, pick end
	local cd = AB.Cooldown(pick.Ab)
	return cd > 0 and (math.ceil(cd) .. "s") or "–", T.Warn, pick
end
-- what the rail shows: your towers in the order you placed them, then towers auto-replace is putting back
function App.RailItems()
	local items = {}
	for _, e in ipairs(Reg.List) do
		if e.Mine and not e.Blocked then table.insert(items, { E = e }) end
	end
	if Cfg.AutoReplace then
		for _, q in ipairs(AR.Queue) do table.insert(items, { Q = q }) end
	end
	return items
end
function App.RailMax()
	local vp = OV.ViewSize()
	local s = OV.Global() * OV.Rec("towers").S
	return math.clamp(math.floor((vp.Y / s * 0.62 - 18) / (App.RL.H + 4)), 3, 16)
end
function App.UpdateRail()
	local RL = App.RL
	local items = (Live.Alive and not Live.Lobby) and App.RailItems() or {}
	RL.Count = #items
	OV.Refresh(OV.Rail)
	if not OV.Rail.F.Visible then return end
	local max = App.RailMax()
	local show = #items > max and (max - 1) or #items
	RL.HeadT.Text = "YOUR TOWERS  ·  " .. (RL.Count - (Cfg.AutoReplace and #AR.Queue or 0))
	local selAlive = false
	for i = 1, show do
		local it, r = items[i], App.RailRow(i)
		r.B.Visible = true
		if it.E then
			local e = it.E
			r.Entry, r.Q = e, nil
			App.RailIcon(r, e.Name, false)
			r.Name.Text = e.Name
			r.Name.TextColor3 = T.Text
			local q = UQ.Find(e.Hash)
			r.Lv.Text = q and (App.LevelText(e.Level) .. "  →  " .. UQ.Text(q.Target) .. "  queued") or ("Level " .. App.LevelText(e.Level))
			local txt, col = App.RailAbility(e.Obj)
			r.Pill.Visible = txt ~= nil
			if txt then U.SetPill(r.Pill, txt, col) end
			local sel = RL.SelHash ~= nil and Hash.Same(RL.SelHash, e.Hash)
			if sel then selAlive = true end
			r.St.Color = sel and T.Accent or T.White
			r.St.Transparency = sel and 0.2 or 0.88
		else
			local q = it.Q
			r.Entry, r.Q = nil, q
			App.RailIcon(r, q.Name, true)
			r.Name.Text = q.Name
			r.Name.TextColor3 = T.Sub
			r.Lv.Text = q == AR.Placing and "placing it now" or tostring(q.Why or "waiting")
			r.Pill.Visible = true
			U.SetPill(r.Pill, "Replacing", T.Warn)
			r.St.Color = T.White
			r.St.Transparency = 0.88
		end
	end
	for i = show + 1, #RL.Rows do RL.Rows[i].B.Visible = false RL.Rows[i].Entry = nil RL.Rows[i].Q = nil end
	RL.More.Visible = #items > show
	if RL.More.Visible then RL.More.Text = "+" .. (#items - show) .. " more  ·  open the list" end
	-- the card follows its tower; it closes when the tower is gone
	if RL.SelHash ~= nil then
		local e = AR.FindByHash(RL.SelHash)
		if not e or not e.Mine then App.CloseCard() elseif not selAlive and not RL.More.Visible then App.CloseCard() else App.UpdateCard(e) end
	end
end
function App.RailClick(r)
	if r.Q then App.Flash(r.Q.Name .. " is being put back: " .. tostring(r.Q.Why or "waiting"), T.Sub) return end
	local e = r.Entry
	if not e then return end
	if App.RL.SelHash ~= nil and Hash.Same(App.RL.SelHash, e.Hash) then App.CloseCard() else App.OpenCard(e) end
	App.UpdateRail()
end
function App.OpenCard(e)
	local RL = App.RL
	RL.SelHash = e.Hash
	RL.CardSig = nil
	RL.Card.Visible = true
	-- next to the rail, on the side towards the middle of the screen
	RL.Card.LayoutOrder = OV.Rec("towers").A[1] == 1 and 0 or 2
	App.UpdateCard(e)
end
function App.CloseCard()
	local RL = App.RL
	RL.SelHash, RL.CardSig = nil, nil
	RL.Card.Visible = false
	for _, c in ipairs(RL.Card:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
end
-- a small button whose look follows its state: "go" (you can), "wait" (not yet) or "off"
local function cardBtn(parent, w, order, cb)
	local b = U.Text({ Class = "TextButton", Parent = parent, Text = "", Font = T.Bold, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Center,
		BackgroundColor3 = T.Raised, BackgroundTransparency = 0, Size = UDim2.fromOffset(w, 26), LayoutOrder = order, AutoButtonColor = false })
	U.Corner(8).Parent = b
	local st = U.Stroke(0.9)
	st.Parent = b
	local state = "off"
	b.MouseButton1Click:Connect(function() if state ~= "off" then U.Safe("tower card", cb) end end)
	return b, function(text, s)
		state = s
		if b.Text ~= text then b.Text = text end
		b.BackgroundColor3 = s == "go" and T.Accent or T.Raised
		b.TextColor3 = s == "go" and T.White or (s == "wait" and T.Text or T.Muted)
		st.Transparency = s == "go" and 1 or 0.9
	end
end
function App.CardSection(text, order)
	return U.Text({ Parent = App.RL.Card, Text = text, Font = T.Bold, TextSize = 10, TextColor3 = T.Muted, Size = UDim2.fromOffset(228, 14), LayoutOrder = order })
end
function App.BuildCard(e)
	local RL = App.RL
	local card = RL.Card
	for _, c in ipairs(card:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
	RL.Up, RL.Ab = {}, {}
	-- who it is
	local head = U.Frame({ Parent = card, Size = UDim2.fromOffset(228, 40), LayoutOrder = 1 })
	App.TowerIcon(head, e.Name, 40)
	U.Text({ Parent = head, Text = e.Name, Font = T.Bold, TextSize = 15, TextColor3 = T.Text, Position = UDim2.fromOffset(50, 2), Size = UDim2.new(1, -82, 0, 19), TextTruncate = Enum.TextTruncate.AtEnd })
	RL.CardSub = U.Text({ Parent = head, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Position = UDim2.fromOffset(50, 22), Size = UDim2.new(1, -82, 0, 15), TextTruncate = Enum.TextTruncate.AtEnd })
	local x = U.Text({ Class = "TextButton", Parent = head, Text = "×", Font = T.Bold, TextSize = 18, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Center,
		BackgroundColor3 = T.White, BackgroundTransparency = 1, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, 0), Size = UDim2.fromOffset(24, 24) })
	U.Corner(8).Parent = x
	x.MouseButton1Click:Connect(function() App.CloseCard() App.UpdateRail() end)
	-- upgrades: one level at a time, the same checks the game runs
	local lv = AR.ParseLevel(e.Level)
	if lv and e.Hash ~= nil then
		App.CardSection("UPGRADE", 2)
		for p = 1, #lv do
			local row = U.Frame({ Parent = card, Size = UDim2.fromOffset(228, 26), LayoutOrder = 2 + p })
			local l = U.Text({ Parent = row, Text = "", Font = T.Font, TextSize = 13, TextColor3 = T.Text, Size = UDim2.new(1, -110, 1, 0) })
			local b, set = cardBtn(row, 104, nil, function() App.CardUpgrade(e.Hash, p) end)
			b.AnchorPoint = Vector2.new(1, 0)
			b.Position = UDim2.new(1, 0, 0, 0)
			RL.Up[p] = { L = l, Set = set }
		end
	end
	-- abilities: use one now
	local abs = AB.List(e.Obj)
	if #abs > 0 then
		App.CardSection("ABILITIES", 10)
		for i, a in ipairs(abs) do
			if i > 4 then break end
			local row = U.Frame({ Parent = card, Size = UDim2.fromOffset(228, 26), LayoutOrder = 10 + i })
			U.Text({ Parent = row, Text = a.Name, Font = T.Font, TextSize = 13, TextColor3 = T.Text, Size = UDim2.new(1, -110, 1, 0), TextTruncate = Enum.TextTruncate.AtEnd })
			local b, set = cardBtn(row, 104, nil, function() App.CardAbility(a) end)
			b.AnchorPoint = Vector2.new(1, 0)
			b.Position = UDim2.new(1, 0, 0, 0)
			RL.Ab[i] = { A = a, Set = set }
		end
	end
	-- auto-replace for this kind of tower
	local ar = U.Frame({ Parent = card, Size = UDim2.fromOffset(228, 34), LayoutOrder = 20 })
	U.Text({ Parent = ar, Text = "Replace it if it dies", Font = T.Font, TextSize = 13, TextColor3 = T.Text, Size = UDim2.new(1, -50, 0, 18) })
	RL.ARNote = U.Text({ Parent = ar, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Muted, Position = UDim2.fromOffset(0, 18), Size = UDim2.new(1, -50, 0, 14), TextTruncate = Enum.TextTruncate.AtEnd })
	local setSw, sw = U.Switch(ar, AR.Allowed(e.Name), function(on)
		AR.SetAllowed(e.Name, on)
		App.Flash(on and ("Auto-replace puts " .. e.Name .. " back again") or ("Auto-replace leaves " .. e.Name .. " alone now"), on and T.Good or T.Sub)
		App.RL.CardSig = nil
	end, true)
	sw.AnchorPoint = Vector2.new(1, 0)
	sw.Position = UDim2.new(1, 0, 0, 1)
	RL.ARSet = setSw
	-- the rest is in the window
	local foot = U.Frame({ Parent = card, Size = UDim2.fromOffset(228, 26), LayoutOrder = 30 })
	U.List(Enum.FillDirection.Horizontal, 6).Parent = foot
	local function ghost(text, w, order, cb)
		local b = U.Text({ Class = "TextButton", Parent = foot, Text = text, Font = T.Font, TextSize = 12, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Center,
			BackgroundColor3 = T.White, BackgroundTransparency = 0.95, Size = UDim2.fromOffset(w, 26), LayoutOrder = order })
		U.Corner(8).Parent = b
		b.MouseEnter:Connect(function() b.TextColor3 = T.Text end)
		b.MouseLeave:Connect(function() b.TextColor3 = T.Sub end)
		b.MouseButton1Click:Connect(function() U.Safe("tower card " .. text, cb) end)
		return b
	end
	ghost("Focus camera", 111, 1, function()
		local cur = AR.FindByHash(App.RL.SelHash)
		if not cur then return end
		App.SelEntry = cur
		if App.Focused == cur.M then App.Unfocus() else App.Focus(cur.M) end
	end)
	ghost("Queue, details", 111, 2, function()
		local cur = AR.FindByHash(App.RL.SelHash)
		if not cur then return end
		App.OpenWindow()
		App.Inspect(cur.M)
	end)
end
function App.UpdateCard(e)
	local RL = App.RL
	if not RL.Card.Visible then return end
	local sig = table.concat({ tostring(e.Hash), e.Name, tostring(e.Level), tostring(#AB.List(e.Obj)) }, "|")
	if sig ~= RL.CardSig then
		RL.CardSig = sig
		App.BuildCard(e)
	end
	RL.CardSub.Text = "#" .. tostring(e.Hash) .. "  ·  Level " .. App.LevelText(e.Level)
	local cash = App.Data and App.Data.Cash
	local lv = AR.ParseLevel(e.Level) or {}
	for p, u in pairs(RL.Up) do
		local cost = AR.UpCost(e.Obj, e.Name, p)
		local cur = lv[p] or 0
		u.L.Text = "Path " .. p .. "   " .. cur .. "  →  " .. (cur + 1)
		if RL.Busy then
			u.Set("Buying…", "off")
		elseif not cost then
			u.L.Text = "Path " .. p .. "   " .. cur
			u.Set("Max", "off")
		else
			local can = cash == nil or cash >= cost
			u.Set("$" .. U.Short(cost), can and "go" or "wait")
		end
	end
	for _, x in ipairs(RL.Ab) do
		local a = x.A
		if not a.Auto then
			x.Set("Aim in game", "off")
		elseif AB.Ready(a.Ab) then
			x.Set("Use", "go")
		else
			local cd = AB.Cooldown(a.Ab)
			x.Set(cd > 0 and ("Ready in " .. math.ceil(cd) .. "s") or "Not now", "off")
		end
	end
	if RL.ARSet then RL.ARSet(AR.Allowed(e.Name)) end
	if RL.ARNote then
		RL.ARNote.Text = not Cfg.AutoReplace and "Auto-replace is off on the top bar" or (AR.Allowed(e.Name) and ("For every " .. e.Name) or ("Not for " .. e.Name))
	end
end
-- buy one level now (the remote hook skips Eleven's own calls, so the upgrade is noted here for re-upgrading and macros)
function App.CardUpgrade(h, path)
	local RL = App.RL
	if RL.Busy then return end
	local cur = AR.FindByHash(h)
	if not cur then return end
	local can, why = AR.UpCheck(cur.Obj, cur.Name, path)
	if can == false then App.Flash(cur.Name .. ": " .. tostring(why), T.Warn) return end
	RL.Busy = true
	local before = cur.Level
	pcall(App.UpdateCard, cur)
	task.spawn(function()
		local okU, err = pcall(AR.Upgrade, h, path, "card")
		if not okU then Con.Log("WARN", "tower card upgrade: " .. tostring(err)) end
		local t0 = os.clock()
		repeat
			task.wait(0.2)
			local okL, l = pcall(Hash.ObjLevel, cur.Obj)
		until not Live.Alive or (okL and l ~= nil and l ~= before) or os.clock() - t0 > 3
		pcall(Reg.Rebuild)
		local after = AR.FindByHash(h)
		if after and after.Level ~= nil and after.Level ~= before then
			AR.NoteUpgrade(h, path)
			if SR.Recording then pcall(SR.OnUpgrade, h, path, 1) end
			Con.Event("upgraded", cur.Name .. " #" .. tostring(h) .. " to " .. App.LevelText(after.Level))
		else
			App.Flash("The game didn't take that upgrade for " .. cur.Name, T.Warn)
		end
		RL.Busy = false
		pcall(App.UpdateRail)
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
		Con.Event("ability", "Used " .. a.Name .. "  ·  from the tower card")
	else
		App.Flash("Couldn't use " .. a.Name .. (ok and "" or (": " .. tostring(res))), T.Warn)
	end
	pcall(App.UpdateRail)
end

-- the next upgrade in your queue, and how close you are to it
OV.Next = OV.Add("nextup", "Next upgrade", App.Hud, {
	Ghost = Vector2.new(260, 66), Hint = "The next upgrade in your queue and how close you are to affording it.",
	Shown = function() return Live.Alive and not Live.Lobby and #UQ.List > 0 end,
})
App.NX = {}
do
	local NX = App.NX
	NX.Card = U.Text({ Class = "TextButton", Name = "Card", Parent = OV.Next.F, Text = "", BackgroundColor3 = T.Card, BackgroundTransparency = 0.05, Size = UDim2.fromOffset(260, 66), AutoButtonColor = false })
	U.Corner(14).Parent = NX.Card
	U.Stroke(0.86).Parent = NX.Card
	NX.Icon = U.Frame({ Parent = NX.Card, Position = UDim2.fromOffset(12, 12), Size = UDim2.fromOffset(28, 28) })
	U.Text({ Parent = NX.Card, Text = "NEXT UPGRADE", Font = T.Bold, TextSize = 10, TextColor3 = T.Muted, Position = UDim2.fromOffset(50, 9), Size = UDim2.fromOffset(120, 13) })
	NX.MoreT = U.Text({ Parent = NX.Card, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Muted, TextXAlignment = Enum.TextXAlignment.Right, Position = UDim2.fromOffset(150, 9), Size = UDim2.fromOffset(96, 13) })
	NX.Title = U.Text({ Parent = NX.Card, Text = "", Font = T.Bold, TextSize = 13, TextColor3 = T.Text, Position = UDim2.fromOffset(50, 23), Size = UDim2.fromOffset(196, 17), TextTruncate = Enum.TextTruncate.AtEnd })
	NX.Bar = U.Progress(NX.Card, { Position = UDim2.fromOffset(12, 46), Size = UDim2.fromOffset(110, 5) })
	NX.Sub = U.Text({ Parent = NX.Card, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Sub, Position = UDim2.fromOffset(130, 41), Size = UDim2.fromOffset(118, 14), TextXAlignment = Enum.TextXAlignment.Right, TextTruncate = Enum.TextTruncate.AtEnd })
	NX.Card.MouseButton1Click:Connect(function() U.Safe("next upgrade", function() App.OpenWindow() App.Go("Upgrades") end) end)
end
OV.Next.HitFrames = function() return { App.NX.Card } end
OV.Next.Body = App.NX.Card
function App.UpdateNext()
	OV.Refresh(OV.Next)
	if not OV.Next.F.Visible then return end
	local NX, q = App.NX, UQ.List[1]
	if not q then return end
	local cur = AR.FindByHash(q.Hash)
	if NX.IconName ~= q.Name then
		NX.IconName = q.Name
		for _, c in ipairs(NX.Icon:GetChildren()) do c:Destroy() end
		App.TowerIcon(NX.Icon, q.Name, 28)
	end
	NX.Title.Text = q.Name .. " #" .. tostring(q.Hash) .. "  →  " .. UQ.Text(q.Target)
	NX.MoreT.Text = #UQ.List > 1 and ("+" .. (#UQ.List - 1) .. " more") or ""
	local lv = cur and AR.ParseLevel(cur.Level)
	local path
	if lv then for p = 1, #q.Target do if lv[p] and lv[p] < q.Target[p] then path = p break end end end
	local cost = path and AR.UpCost(cur.Obj, cur.Name, path)
	local cash = App.Data and App.Data.Cash
	if cost and cash then
		NX.Bar(cash / math.max(cost, 1), cash >= cost and T.Good or T.Accent)
		NX.Sub.Text = cash >= cost and ("$" .. U.Short(cost) .. "  ·  buying") or ("$" .. U.Short(math.ceil(cost - cash)) .. " to go")
	else
		NX.Bar(0)
		NX.Sub.Text = tostring(q.Why or "waiting")
	end
end

-- your cash goal, under the top bar
OV.Goal = OV.Add("goal", "Cash goal", App.Hud, {
	Ghost = Vector2.new(300, 66), Hint = "Your cash goals and how far you are from each. Add them on the Match page.",
	Shown = function() return Live.Alive and not Live.Lobby and #App.Goals > 0 end,
})
App.GL = { Lines = {} }
do
	local GL = App.GL
	GL.Card = U.Text({ Class = "TextButton", Name = "Card", Parent = OV.Goal.F, Text = "", BackgroundColor3 = T.Card, BackgroundTransparency = 0.05, Size = UDim2.fromOffset(300, 0), AutomaticSize = Enum.AutomaticSize.Y, AutoButtonColor = false })
	U.Corner(12).Parent = GL.Card
	U.Stroke(0.88).Parent = GL.Card
	U.Pad(9, 14, 10, 14).Parent = GL.Card
	U.List(Enum.FillDirection.Vertical, 6).Parent = GL.Card
	for i = 1, 2 do
		local f = U.Frame({ Parent = GL.Card, Size = UDim2.fromOffset(272, 27), LayoutOrder = i, Visible = false })
		local n = U.Text({ Parent = f, Text = "", Font = T.Bold, TextSize = 12, TextColor3 = T.Text, Size = UDim2.fromOffset(170, 16), TextTruncate = Enum.TextTruncate.AtEnd })
		local s = U.Text({ Parent = f, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Sub, TextXAlignment = Enum.TextXAlignment.Right, Position = UDim2.fromOffset(172, 0), Size = UDim2.fromOffset(100, 16) })
		local bar = U.Progress(f, { Position = UDim2.fromOffset(0, 20), Size = UDim2.fromOffset(272, 5) })
		GL.Lines[i] = { F = f, N = n, S = s, Bar = bar }
	end
	GL.More = U.Text({ Parent = GL.Card, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Muted, Size = UDim2.fromOffset(272, 14), LayoutOrder = 3, Visible = false })
	GL.Card.MouseButton1Click:Connect(function() U.Safe("cash goal", function() App.OpenWindow() App.Go("Match") end) end)
end
OV.Goal.HitFrames = function() return { App.GL.Card } end
OV.Goal.Body = App.GL.Card
function App.UpdateGoalBar()
	OV.Refresh(OV.Goal)
	if not OV.Goal.F.Visible then return end
	local GL, cash = App.GL, App.Data and App.Data.Cash
	for i, line in ipairs(GL.Lines) do
		local g = App.Goals[i]
		line.F.Visible = g ~= nil
		if g then
			local cost = App.GoalCost(g)
			line.N.Text = g.Label
			if cost and cash then
				line.S.Text = cash >= cost and "you have it" or ("$" .. U.Short(math.ceil(cost - cash)) .. " to go")
				line.Bar(cash / math.max(cost, 1), cash >= cost and T.Good or T.Accent)
			else
				line.S.Text = cost and ("$" .. U.Short(cost)) or "cost not known yet"
				line.Bar(0)
			end
		end
	end
	GL.More.Visible = #App.Goals > 2
	if GL.More.Visible then GL.More.Text = "+" .. (#App.Goals - 2) .. " more on the Match page" end
end
function App.UpdateTowersOverlay()
	U.Safe("tower rail", App.UpdateRail)
	U.Safe("next upgrade", App.UpdateNext)
	U.Safe("cash goal bar", App.UpdateGoalBar)
end

--// ==========================================================
--// EDIT LAYOUT  (move, resize and hide the widgets; a dim screen so clicks don't reach the game meanwhile)
--// ==========================================================
OV.Dim = U.Text({ Class = "TextButton", Name = "EditDim", Parent = App.Hud, Text = "", BackgroundColor3 = T.Ink, BackgroundTransparency = 0.42, Size = UDim2.fromScale(1, 1), ZIndex = 0, Visible = false })
OV.LineX = U.Frame({ Name = "SnapX", Parent = App.EditGui, BackgroundColor3 = T.Accent, BackgroundTransparency = 0.25, Size = UDim2.new(0, 2, 1, 0), ZIndex = 15, Visible = false })
OV.LineY = U.Frame({ Name = "SnapY", Parent = App.EditGui, BackgroundColor3 = T.Accent, BackgroundTransparency = 0.25, Size = UDim2.new(1, 0, 0, 2), ZIndex = 15, Visible = false })
Theme.Bind(OV.LineX, "BackgroundColor3", function() return T.Accent end)
Theme.Bind(OV.LineY, "BackgroundColor3", function() return T.Accent end)
function OV.ShowLines(lines)
	OV.LineX.Visible = lines ~= nil and lines.X ~= nil
	OV.LineY.Visible = lines ~= nil and lines.Y ~= nil
	if OV.LineX.Visible then OV.LineX.Position = UDim2.fromOffset(lines.X - 1, 0) end
	if OV.LineY.Visible then OV.LineY.Position = UDim2.fromOffset(0, lines.Y - 1) end
end
-- the toolbar in the middle of the screen
OV.Tool = U.Frame({ Name = "EditBar", Parent = App.EditGui, BackgroundColor3 = T.Card, BackgroundTransparency = 0.02, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
	Size = UDim2.fromOffset(500, 0), AutomaticSize = Enum.AutomaticSize.Y, ZIndex = 20 })   -- above the outlines
OV.ToolScale = U.New("UIScale", { Parent = OV.Tool })
U.Corner(18).Parent = OV.Tool
U.Stroke(0.82).Parent = OV.Tool
U.Pad(18, 20, 18, 20).Parent = OV.Tool
U.List(Enum.FillDirection.Vertical, 12).Parent = OV.Tool
do
	local head = U.Text({ Class = "TextButton", Name = "Head", Parent = OV.Tool, Text = "", Size = UDim2.new(1, 0, 0, 36), LayoutOrder = 1 })
	U.Logo(head, 34, {})
	U.Text({ Parent = head, Text = "Edit layout", Font = T.Bold, TextSize = 17, TextColor3 = T.Text, Position = UDim2.fromOffset(46, 0), Size = UDim2.new(1, -150, 0, 20) })
	U.Text({ Parent = head, Text = "Every Eleven widget on your screen", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Position = UDim2.fromOffset(46, 20), Size = UDim2.new(1, -150, 0, 16) })
	local done = U.Button(head, "Done", "primary", function() OV.Edit(false) end, 84)
	done.AnchorPoint = Vector2.new(1, 0.5)
	done.Position = UDim2.new(1, 0, 0.5, 0)
	OV.DoneBtn = done
	-- the toolbar moves too, in case it's over the spot you want
	head.InputBegan:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then return end
		local from, pos = Vector2.new(input.Position.X, input.Position.Y), OV.Tool.Position
		local mv = S.UserInputService.InputChanged:Connect(function(i2)
			if i2.UserInputType == Enum.UserInputType.MouseMovement or i2.UserInputType == Enum.UserInputType.Touch then
				local dd = Vector2.new(i2.Position.X, i2.Position.Y) - from
				OV.Tool.Position = UDim2.new(pos.X.Scale, pos.X.Offset + dd.X, pos.Y.Scale, pos.Y.Offset + dd.Y)
			end
		end)
		local c
		c = input.Changed:Connect(function()
			if input.UserInputState == Enum.UserInputState.End then c:Disconnect() pcall(function() mv:Disconnect() end) end
		end)
	end)
	U.Text({ Parent = OV.Tool, Text = "Drag a widget to move it, and its corner dot to resize it. They snap to the screen edges, the middle and each other. Clicks don't reach the game until you press Done.",
		Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, TextWrapped = true, Size = UDim2.new(1, 0, 0, 30), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 2 })
	U.Divider(OV.Tool, 3)
	local _, pslot = U.OptionRow(OV.Tool, "Preset", "Puts every widget back.", 4, 280)
	table.insert(OV.Sets.Preset, (U.Segmented(pslot, OV.PRESET_NAMES, OV.Data().Preset, function(v) OV.PickPreset(v) end, 280)))
	local _, sslot = U.OptionRow(OV.Tool, "Size", "Auto fits your screen.", 5, 280)
	table.insert(OV.Sets.Size, (U.Segmented(sslot, OV.SIZE_NAMES, OV.SizeName(), function(v) OV.PickSize(v) end, 280)))
	local foot = U.Frame({ Parent = OV.Tool, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 6 })
	U.Text({ Parent = foot, Text = "Esc or Done to finish. It saves by itself.", Font = T.Regular, TextSize = 11, TextColor3 = T.Muted, Size = UDim2.new(1, -150, 1, 0) })
	local reset = U.Button(foot, "Reset to preset", "ghost", function() OV.PickPreset(OV.Data().Preset) end, 130)
	reset.AnchorPoint = Vector2.new(1, 0)
	reset.Position = UDim2.fromScale(1, 0)
end
function OV.Edit(on)
	on = on and true or false
	if OV.Editing == on then return end
	OV.Editing = on
	if on then
		OV.WasOpen = App.Visible and not App.Minimized
		if App.Visible then App.SetVisible(false) end
		for _, w in ipairs(OV.List) do OV.Chrome(w) end
		OV.ToolScale.Scale = OV.Global()
		OV.Tool.Position = UDim2.fromScale(0.5, 0.5)
		OV.SyncPickers()
	else
		OV.Drag = nil
		OV.ShowLines(nil)
		Store.Save()
		if OV.WasOpen then App.SetVisible(true) end
		OV.WasOpen = nil
	end
	OV.Dim.Visible = on
	App.EditGui.Enabled = on
	pcall(App.UpdateGuide)
	pcall(App.UpdateHud)
	OV.RefreshAll()
	if on then App.Flash("Editing the layout. Press Done or Esc when it's right.", T.Accent) end
end
OV.RefreshAll()

--// ==========================================================
--// WORLD LAYER: tags + glow
--// ==========================================================
function App.Adornee(m)
	if m:IsA("BasePart") then return m end
	return m.PrimaryPart or m:FindFirstChildWhichIsA("BasePart", true)
end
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
		if ok and cf and size then top = (cf.Position.Y + size.Y / 2) - part.Position.Y + 1.6 end
		t = {}
		t.Gui = U.New("BillboardGui", {
			Name = "ElevenTag", Adornee = part, AlwaysOnTop = true, LightInfluence = 0, MaxDistance = 260,
			Size = UDim2.fromOffset(240, 30), StudsOffsetWorldSpace = Vector3.new(0, top, 0), ResetOnSpawn = false,
		})
		t.Pill = U.Frame({
			Parent = t.Gui, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(0, 26),
			AutomaticSize = Enum.AutomaticSize.X, BackgroundColor3 = T.Card, BackgroundTransparency = 0.1,
		}, { U.Corner(UDim.new(1, 0)), U.Pad(0, 12, 0, 9), U.List(Enum.FillDirection.Horizontal, 7, nil, Enum.VerticalAlignment.Center) })
		t.Stroke = U.Stroke(0.85)
		t.Stroke.Parent = t.Pill
		t.Chip = U.Frame({ Parent = t.Pill, BackgroundTransparency = 0, Size = UDim2.fromOffset(8, 8), LayoutOrder = 1 }, { U.Corner(UDim.new(1, 0)) })
		t.Label = U.Text({ Parent = t.Pill, RichText = true, Font = T.Font, TextSize = 13, TextColor3 = T.Text, AutomaticSize = Enum.AutomaticSize.X, Size = UDim2.fromOffset(0, 22), LayoutOrder = 2, TextTruncate = Enum.TextTruncate.None })
		t.Gui.Parent = App.Host
		App.Tags[e.M] = t
	end
	t.Seen = App.Frame
	t.Gui.Enabled = Cfg.Tags and App.Visible
	t.Chip.BackgroundColor3 = e.Color
	local txt = '<font color="' .. T.Hex(e.Color) .. '"><b>' .. (e.Hash ~= nil and ("#" .. U.Esc(tostring(e.Hash))) or "?") .. "</b></font>  " .. U.Esc(e.Name)
	if e.Level then txt = txt .. '  <font color="' .. T.Hex(T.Sub) .. '">' .. U.Esc(App.LevelText(e.Level)) .. "</font>" end
	if t.Label.Text ~= txt then t.Label.Text = txt end
	local hot = App.Sel == e.M or App.Hover == e.M
	t.Stroke.Color = hot and e.Color or T.White
	t.Stroke.Transparency = hot and 0.1 or 0.85
	t.Stroke.Thickness = hot and 1.6 or 1
end
function App.Light(e, rank)
	local h = App.Lights[e.M]
	if not Cfg.Glow or not App.Visible or rank > 31 then
		if h then h.Enabled = false App.LightSeen[e.M] = App.Frame end
		return
	end
	if not h then
		h = U.New("Highlight", { Name = "ElevenGlow", Adornee = e.M, DepthMode = Enum.HighlightDepthMode.AlwaysOnTop, Parent = App.World })
		App.Lights[e.M] = h
	end
	local hot = App.Sel == e.M or App.Hover == e.M
	h.Enabled = true
	h.FillColor = e.Color
	h.OutlineColor = e.Color
	h.FillTransparency = hot and 0.45 or 0.84
	h.OutlineTransparency = hot and 0 or 0.4
	App.LightSeen[e.M] = App.Frame
end

--// ==========================================================
--// SYNC (tower list -> table, tags, glow, counters)
--// ==========================================================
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
function App.Sync()
	App.Frame += 1
	local shown, rows = {}, {}
	local total, mine, hashed = 0, 0, 0
	for _, e in ipairs(Reg.List) do
		if not e.Blocked then
			total += 1
			if e.Mine then   -- only your own towers are listed, tagged and glowed
				mine += 1
				if e.Hash ~= nil then hashed += 1 end
				table.insert(shown, e)
				local q = App.Query
				if q == "" or string.find(string.lower(e.Name), q, 1, true) or string.find("#" .. string.lower(tostring(e.Hash)), q, 1, true) then
					table.insert(rows, e)
				end
			end
		end
	end
	local sorter = App.SORTS[Cfg.Sort]
	if sorter then pcall(table.sort, rows, sorter) end
	-- glow (max 31): selected, hovered, then the rest
	local ranked = table.clone(shown)
	local function prio(e) return (e.M == App.Sel and 0) or (e.M == App.Hover and 1) or 2 end
	table.sort(ranked, function(a, b) return prio(a) < prio(b) end)
	for i, e in ipairs(ranked) do App.Light(e, i) end
	for m, h in pairs(App.Lights) do
		if App.LightSeen[m] ~= App.Frame then h:Destroy() App.Lights[m] = nil App.LightSeen[m] = nil end
	end
	for _, e in ipairs(shown) do App.Tag(e) end
	for m, t in pairs(App.Tags) do
		if t.Seen ~= App.Frame then t.Gui:Destroy() App.Tags[m] = nil end
	end
	-- table rows (pooled), only while the Towers page is on screen
	local compact = App.InspPane.Visible
	local tableShown = App.Visible ~= false and not App.Minimized and Cfg.Page == "Towers"
	App.RowsStale = not tableShown
	if tableShown then
		for i, e in ipairs(rows) do
			local r = App.Rows[i]
			if not r then
				r = App.NewRow()
				App.Rows[i] = r
				r.Btn.Parent = App.Rows.List
			end
			r.Btn.Visible = true
			App.FillRow(r, e, i, compact)
		end
		for i = #rows + 1, #App.Rows do
			App.Rows[i].Btn.Visible = false
			App.Rows[i].Model = nil
			App.Rows[i].Entry = nil
		end
		App.EmptyBox.Visible = #rows == 0
		if #rows == 0 and mine > 0 then
			App.EmptyTitle.Text = "No towers match \"" .. App.Search.Text .. "\""
			App.EmptyBody.Text = "Try a name, or a hash like #101."
		elseif #rows == 0 and total > 0 then
			App.EmptyTitle.Text = "None of the towers on the map are yours yet"
			App.EmptyBody.Text = "Place a tower and it shows up here straight away."
		elseif #rows == 0 then
			App.EmptyTitle.Text = "No towers yet"
			App.EmptyBody.Text = "Place a tower. Nothing after placing? Settings > Find tower list."
		end
	end
	App.PT.Sub.Text = string.format("%s placed  ·  %d with a hash", mine, hashed)
	App.NavBadge("Towers", mine > 0 and tostring(mine) or nil)
	-- inspector follows the selected tower (level changes, upgrades)
	if App.Sel then
		local e = App.FindEntry(App.Sel)
		if not e then
			-- the model was replaced (an upgrade): follow the same tower by hash. Only a tower with no hash is
			-- followed by position, so a neighbour is never shown in its place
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
				local wasFocused = App.Focused == App.Sel
				App.Sel = e.M
				if wasFocused then App.Focused = nil App.Focus(e.M) end
			elseif not App.Sel.Parent or (App.SelHash ~= nil and next(Hash.Snap) ~= nil) then
				App.CloseInspector()
			end
		end
		if e then
			App.SelEntry = e
			App.SelHash = e.Hash
			App.SelPos = D.Pivot(e.M) or App.SelPos
			App.RenderInspector(e)
		end
	end
end

--// ==========================================================
--// CAMERA + PICK MODE
--// ==========================================================
function App.Focus(m)
	local part = m and App.Adornee(m)
	local cam = workspace.CurrentCamera
	if part and cam then
		App.Focused = m
		cam.CameraSubject = part
		App.Flash("Camera on " .. (App.SelEntry and App.SelEntry.Name or m.Name) .. ". Press Esc to come back.", T.Accent)
	end
end
function App.Unfocus()
	if not App.Focused then return end
	App.Focused = nil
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
function App.BeginPick()
	App.Mode = "pick"
	App.Holder.Visible = false
	App.Flash("Click any tower in the world. Esc cancels.", T.Warn)
end
function App.EndPick()
	App.Mode = nil
	if not App.Minimized then App.Holder.Visible = App.Visible end
end

--// ==========================================================
--// REPORT / LAYOUT / VISIBILITY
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
	local P = SR.Play
	table.insert(out, string.format("PICTURES  on=%s  can=%s  downloaded=%d  failed=%d", tostring(Cfg.TowerPics), tostring(App.ImgCan()), App.Img.Got, App.Img.Failed))
	table.insert(out, string.format("MACRO  recording=%s  saved=%d  follow-waves=%s  place-call=%s  sell-call=%s", tostring(SR.Recording), #SR.Saved, tostring(Cfg.ReplayWaves),
		AR.Tpl and "learned" or (AR.DefaultTpl() and "default" or "none"), AR.SellTpl and "learned" or (AR.SellCall() and "default" or "none")))
	if SR.Rec then table.insert(out, string.format("  recording %s: %d steps, %d waiting to match", tostring(SR.Rec.Map), #SR.Rec.Steps, #SR.Pending)) end
	do
		GD.Load()
		local R = GD.Run
		table.insert(out, string.format("GUIDES  saved=%d  following=%s", #GD.List, R and (R.G.Name .. " step " .. R.I .. " of " .. #R.G.Steps) or "-"))
		local ws = {}
		for _, w in ipairs(OV.List) do
			local r = OV.Rec(w.Id)
			table.insert(ws, string.format("%s=%s(%g,%g %+d,%+d %d%%%s)", w.Id, w.F.Visible and "shown" or "off", r.A[1], r.A[2], math.floor(r.X + 0.5), math.floor(r.Y + 0.5), math.floor(r.S * 100 + 0.5), r.H and " hidden" or ""))
		end
		table.insert(out, string.format("OVERLAY  preset=%s  size=%s (%.2f)  topbar=%s  %s", OV.Data().Preset, OV.SizeName(), OV.Global(), Cfg.StatusHud and "on" or "off", table.concat(ws, "  ")))
	end
	if not Live.Lobby then
		local okM, lines = pcall(SR.MapReport)
		if okM then for _, l in ipairs(lines) do table.insert(out, l) end else table.insert(out, "MAP  error: " .. tostring(lines)) end
	end
	if P then
		table.insert(out, string.format("  replay %s: %s, step %d of %d, %d done, %d skipped  (%s)", P.Rec.Name, P.State, P.I, #P.Rec.Steps, P.Done, P.SkipCount, tostring(P.Why)))
		for i, why in pairs(P.Skipped) do table.insert(out, string.format("    skipped %d: %s", i, why)) end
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
function App.Layout()
	for _, t in pairs(App.Tags) do t.Gui.Enabled = Cfg.Tags and App.Visible end
end
function App.SetVisible(v)
	App.Visible = v
	App.Root.Enabled = v
	pcall(App.UpdateHud)
	OV.Refresh(OV.Toasts)
	for _, t in pairs(App.Tags) do t.Gui.Enabled = Cfg.Tags and v end
	for _, h in pairs(App.Lights) do h.Enabled = Cfg.Glow and v end
	if v and App.PageUpdate[Cfg.Page] then U.Safe("page", App.PageUpdate[Cfg.Page]) end
	if v and App.RowsStale then pcall(App.Sync) end
end
-- after "Reset all settings": apply the defaults to everything that shows
function App.Rebuild()
	T.SetAccent(Cfg.Accent)
	Theme.Apply()
	for key, sets in pairs(App.Switches) do for _, set in ipairs(sets) do pcall(set, Cfg[key]) end end
	pcall(OV.SyncPickers)
	pcall(OV.RefreshAll)
	pcall(App.UpdateHud)
	App.Holder.Size = UDim2.fromOffset(App.WinSize())
	App.Holder.Position = UDim2.fromScale(0.5, 0.5)
	App.Fit()
	for k, b in pairs(App.KeyBtns) do b.Text = Cfg[k] end
	App.Go(Cfg.Page)
end

--// ==========================================================
--// INPUT
--// ==========================================================
On(S.UserInputService.InputBegan, function(input, gp)
	local bind = App.Binding
	if bind and input.UserInputType == Enum.UserInputType.Keyboard then
		App.Binding = nil
		local name = input.KeyCode.Name
		local other = bind.Key == "ToggleKey" and "UnloadKey" or "ToggleKey"
		if name == "Escape" or name == "Unknown" then
			App.Flash("Key unchanged", T.Sub)
		elseif name == Cfg[other] then
			App.Flash(name .. " is already the key to " .. (other == "ToggleKey" and "show / hide" or "quit"), T.Warn)
		else
			Cfg[bind.Key] = name
			Store.Save()
			App.Flash((bind.Key == "ToggleKey" and "Show / hide" or "Quit") .. " is now " .. name, T.Good)
		end
		pcall(function() bind.Btn.Text = Cfg[bind.Key] end)
		pcall(function() App.AboutKeys.Toggle.Text = Cfg.ToggleKey App.AboutKeys.Quit.Text = Cfg.UnloadKey end)
		return
	end
	-- clicking anywhere else while a key is being picked cancels it
	if bind and (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) and os.clock() - bind.At > 0.2 then
		task.defer(function()
			if App.Binding == bind then
				App.Binding = nil
				pcall(function() bind.Btn.Text = Cfg[bind.Key] end)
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
	if input.KeyCode == Enum.KeyCode.Escape then
		if OV.Editing then
			OV.Edit(false)
		elseif App.Mode then
			App.EndPick()
			App.Flash("Pick cancelled", T.Sub)
		elseif App.Focused then
			App.Unfocus()
		elseif App.Sel then
			App.CloseInspector()
		end
		return
	end
	if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
		if App.Mode == "pick" then
			local m = App.RayHit()
			App.EndPick()
			if m then
				if App.Minimized then App.Restore() end
				App.Inspect(m)
				local h = Hash.Get(m)
				App.Flash(h ~= nil and ("Picked #" .. tostring(h)) or "Picked. This tower has no hash in the game's data.", h ~= nil and T.Good or T.Warn)
			else
				App.Flash("Nothing pickable there", T.Bad)
			end
			return
		end
	end
end)

--// ==========================================================
--// LOOP
--// ==========================================================
-- (no workspace-wide DescendantAdded here: a match adds ~170 parts a second - enemies, shots, effects - and each
-- one used to force a full rebuild. The list refreshes twice a second instead, sooner when Eleven changes something)
App.T = { Stats = 0, Scan = 0, Sweep = 0, AR = 0, Prune = os.clock() }
function App.Tick()
	local now = os.clock()
	local okT, wave, cash, hp, max = pcall(Tele.Read)
	local exact = AR.GameCash()
	if exact then cash = exact end
	App.Data = { Wave = okT and wave or nil, Cash = (okT or exact) and cash or nil, Hp = okT and hp or nil, Max = okT and max or nil }
	if #App.Goals > 0 then U.Safe("cash goals", App.CheckGoals, exact or App.Data.Cash) end
	local d = App.Data
	local okH, errH = pcall(App.UpdateHud)
	if not okH then Con.Log("WARN", "top bar: " .. tostring(errH)) end
	-- status bar
	local sep = '<font color="' .. T.Hex(T.Muted) .. '">   ·   </font>'
	local bits = {}
	if d.Wave ~= nil then table.insert(bits, "Wave <b>" .. tostring(d.Wave) .. "</b>") end
	if d.Cash ~= nil then table.insert(bits, "Cash <b>$" .. U.Short(d.Cash) .. "</b>") end
	if d.Hp then table.insert(bits, "Base <b>" .. ((d.Max and d.Max > 0) and (math.floor(d.Hp / d.Max * 100) .. "%") or U.Short(d.Hp)) .. "</b>") end
	if #bits == 0 then bits[1] = "Waiting for a match" end
	App.StatusL.Text = table.concat(bits, sep)
	local function state(on, label, extra)
		local col = on and T.Good or T.Muted
		return '<font color="' .. T.Hex(col) .. '">●</font> ' .. label .. (extra or "")
	end
	App.StatusR.Text = state(Cfg.AutoReplace, "Auto-replace", (Cfg.AutoReplace and #AR.Queue > 0) and (" (" .. #AR.Queue .. " waiting)") or "") .. sep
		.. state(Cfg.AutoAbility, "Auto-ability") .. sep .. Cfg.ToggleKey .. " hides"
	local okAB, errAB = pcall(AB.Step)
	if not okAB then Con.Log("WARN", "auto-ability: " .. tostring(errAB)) end
	-- the page you're looking at
	if App.Visible and not App.Minimized then
		local fn = App.PageUpdate[Cfg.Page]
		if fn then
			local ok, err = pcall(fn)
			if not ok then Con.Log("WARN", "page " .. tostring(Cfg.Page) .. ": " .. tostring(err)) end
		end
	end
	if App.SelEntry then pcall(App.UpdateInspStats, App.SelEntry) end
	-- sidebar
	App.NavBadge("Players", tostring(#S.Players:GetPlayers()))
	App.NavBadge("Auto-replace", (Cfg.AutoReplace and #AR.Queue > 0) and tostring(#AR.Queue) or nil, T.Warn)
	App.NavDot("Auto-replace", Cfg.AutoReplace and T.Good or T.Muted)
	App.NavDot("Abilities", Cfg.AutoAbility and T.Good or T.Muted)
	App.NavBadge("Upgrades", #UQ.List > 0 and tostring(#UQ.List) or nil, (#UQ.List > 0 and Cfg.UpgradeQueue) and T.Accent or nil)
	App.NavDot("Guides", GD.Run and T.Good or nil)
	App.NavDot("Macro", SR.Recording and T.Bad or (SR.Playing() and (SR.Play.State == "paused" and T.Warn or T.Good)) or nil)
	pcall(SR.MapStep)
	pcall(GD.Step)
	local okG, errG = pcall(App.UpdateGuide)
	if not okG then Con.Log("WARN", "guide window: " .. tostring(errG)) end
	pcall(SR.Autosave)
	do
		local okR, started, have = pcall(SR.AutoStep)
		if okR and started then
			App.Flash("Recording this match" .. ((have or 0) > 0 and (" (your " .. U.Plural(have, "tower") .. " already placed are the first steps)") or "") .. ". It's saved when you leave.", T.Sub)
			pcall(App.PageUpdate.Macro)
		elseif not okR then
			Con.Log("WARN", "record every match: " .. tostring(started))
		end
	end
	local okVS, errVS = pcall(VS.Step)
	if not okVS then Con.Log("WARN", "auto skip: " .. tostring(errVS)) end
	local nC = AR.Count(D.Containers)
	local hasList = Hash.HasList()
	App.SideList.Dot.BackgroundColor3 = (hasList and Hash.Stats.Live > 0) and T.Good or (nC > 0 and T.Warn or T.Bad)
	App.SideList.Value.Text = Hash.Scanning and "searching..." or (hasList and ("live  ·  " .. Hash.Stats.Live) or (nC > 0 and "folders only" or "not found"))
	App.SideHook.Dot.BackgroundColor3 = AR.Hooked() and T.Good or T.Warn
	App.SideHook.Value.Text = AR.Hooked() and "armed" or Hash.Stats.Spy
	-- loadout: rescan now and then (sooner while it hasn't been found)
	if now - AR.LoadoutScanAt > (AR.LoadoutFrom == "not found yet" and 30 or 120) then task.spawn(AR.ScanLoadout) end
	if now - App.T.Prune > 30 then
		App.T.Prune = now
		Theme.Prune()
	end
end
function App.LobbyTick()
	App.Data = {}
	local okJ, errJ = pcall(AJ.Step)
	if not okJ then Con.Log("WARN", "auto join: " .. tostring(errJ)) end
	pcall(App.UpdateHud)
	local sep = '<font color="' .. T.Hex(T.Muted) .. '">   ·   </font>'
	App.StatusL.Text = "Lobby" .. sep .. U.Esc(AJ.Why or "")
	local col = AJ.Teaching and T.Warn or (Cfg.AutoJoin and T.Good or T.Muted)
	App.StatusR.Text = '<font color="' .. T.Hex(col) .. '">●</font> Auto join' .. sep .. Cfg.ToggleKey .. " hides"
	if App.Visible and not App.Minimized then
		local fn = App.PageUpdate[Cfg.Page]
		if fn then
			local ok, err = pcall(fn)
			if not ok then Con.Log("WARN", "page " .. tostring(Cfg.Page) .. ": " .. tostring(err)) end
		end
	end
	App.NavDot("Auto join", col)
	App.NavDot("Guides", GD.Run and T.Good or nil)
	local okG, errG = pcall(App.UpdateGuide)
	if not okG then Con.Log("WARN", "guide window: " .. tostring(errG)) end
	App.SideList.Dot.BackgroundColor3 = T.Muted
	App.SideList.Value.Text = "in the lobby"
	App.SideHook.Dot.BackgroundColor3 = AR.Hooked() and T.Good or T.Warn
	App.SideHook.Value.Text = AR.Hooked() and "armed" or Hash.Stats.Spy
	local now = os.clock()
	if now - App.T.Prune > 30 then
		App.T.Prune = now
		Theme.Prune()
	end
end
function App.Beat()
	local now = os.clock()
	if Live.Lobby then
		-- no towers, waves or scans in the lobby
		if now - App.T.Stats > 0.5 then
			App.T.Stats = now
			local ok, err = pcall(App.LobbyTick)
			if not ok then Con.Log("WARN", "lobby tick: " .. tostring(err)) end
		end
		return
	end
	if now - App.T.Sweep > 3 then
		App.T.Sweep = now
		task.spawn(function() pcall(Hash.Sweep) end)
	end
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
	if OV.Editing then pcall(OV.SyncAll) end   -- the edit outlines stay glued to their widgets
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
		pcall(AJ.StopTeach)
		pcall(AA.StopTeach)
		pcall(App.Unfocus)
		pcall(Store.Flush)
		for _, t in pairs(App.Tags) do pcall(function() t.Gui:Destroy() end) end
		for _, g in ipairs({ App.Root, App.ToastGui, App.Hud, App.GuideGui, App.EditGui, App.World }) do pcall(function() g:Destroy() end) end
		print("[Eleven] unloaded")
	end,
	Hash = Hash, Registry = Reg, Containers = D.Containers, Version = VERSION, AR = AR, AB = AB, AA = AA, App = App, Con = Con, Cfg = Cfg, Tele = Tele, D = D, UQ = UQ, SR = SR, VS = VS, AJ = AJ, GD = GD,
}

App.Root.Parent = App.Host
App.ToastGui.Parent = App.Host
App.Hud.Parent = App.Host
App.GuideGui.Parent = App.Host
App.EditGui.Parent = App.Host
App.World.Parent = App.Host
App.Go(Cfg.Page)

Con.Log("INFO", "Eleven " .. VERSION .. " loaded  ·  " .. Cfg.ToggleKey .. " hides  ·  " .. Cfg.UnloadKey .. " quits")
local execInfo = string.format("hook %s  ·  gc %s  ·  clipboard %s",
	typeof(hookmetamethod) == "function" and "yes" or "no", typeof(getgc) == "function" and "yes" or "no",
	(typeof(setclipboard) == "function" or typeof(toclipboard) == "function") and "yes" or "no")
Con.Log("INFO", "executor: " .. execInfo)
if Store.Renamed then Con.Log("INFO", "renamed your old settings file " .. Store.OldFile .. " to " .. Store.File) end
if Store.LoadError then Con.Log("WARN", "couldn't read " .. Store.File .. " (" .. Store.LoadError .. ") - using the defaults") end
if Store.Skipped then Con.Log("INFO", "ignored " .. Store.Skipped .. " setting(s) in " .. Store.File .. " that weren't valid") end
-- always watch the tower remotes (cheap: only place / upgrade / sell calls are looked at), so the placement format,
-- sells and upgrade paths are learned before auto-replace is ever switched on
if Cfg.PlaceFormat and not Live.Lobby then
	local okT, loaded = pcall(AR.LoadTpl)
	Con.Log("INFO", (okT and loaded) and "auto-replace remembered the placement format from last time" or "the saved placement format no longer fits - place one tower by hand")
end
if not Hash.InstallSpy() then Con.Log("INFO", "no remote hook on this executor (" .. Hash.Stats.Spy .. ") - auto-replace can only replace towers seen at low health") end
do
	local rem = S.ReplicatedStorage:FindFirstChild("Remotes")
	if rem then
		local names = {}
		for _, r in ipairs(rem:GetChildren()) do if Hash.Watched(r) then table.insert(names, r.Name) end end
		if #names > 0 then Con.Log("INFO", "tower remotes: " .. table.concat(names, ", ")) end
	end
end
if Live.Lobby then
	pcall(function() On(LP.OnTeleport, AJ.OnTeleport) end)
	-- teaching Play Group step by step: which of the game's buttons you press
	On(S.UserInputService.InputBegan, function(input)
		if not (AJ.Teaching and AJ.Teaching.Guided) then return end
		local ty = input.UserInputType
		if ty == Enum.UserInputType.MouseButton1 or ty == Enum.UserInputType.Touch then
			local ok, err = pcall(AJ.OnClick, Vector2.new(input.Position.X, input.Position.Y))
			if not ok then Con.Log("WARN", "auto join: " .. tostring(err)) end
		end
	end)
	AJ.Reset()
	pcall(App.LobbyTick)
	if Cfg.AutoJoin and AJ.Get(Cfg.JoinPick) then
		task.delay(1, function() App.Flash("Auto join: " .. Cfg.JoinPick .. " in " .. (tonumber(Cfg.JoinDelay) or 10) .. "s. Cancel is on the Auto join page.", T.Accent) end)
	end
else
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
	pcall(D.Scan)
	pcall(Reg.Rebuild)
	pcall(App.Sync)
	pcall(App.Tick)
end
App.Scale.Scale = (App.BaseScale or 1) * 0.94
U.Tween(App.Scale, 0.5, { Scale = App.BaseScale or 1 }, Enum.EasingStyle.Back)
task.delay(0.9, function()
	if not Live.Alive then return end
	local okR, resumed = pcall(GD.Resume)
	if okR and resumed and GD.Run then
		pcall(App.UpdateGuide)
		if not Live.Lobby and GD.Run.I == 1 then App.Flash("Following " .. GD.Run.G.Name .. ". The guide window shows the first step.", T.Good) end
	end
end)
task.delay(0.6, function()
	if Live.Restarted then
		local e = Prof.Get()
		App.Flash("Now using the profile " .. (e and e.Name or "Main") .. ".", T.Good)
	else
		App.Flash("Eleven " .. VERSION .. " is ready. " .. Cfg.ToggleKey .. " hides the window.", T.Good)
	end
end)
if not Live.Lobby then
	task.delay(1.5, function() if Live.Alive then Hash.DeepScan(true) end end)
	task.spawn(function() if Live.Alive then AR.ScanLoadout() end end)
	task.spawn(UQ.Loop)
	task.spawn(SR.PlayLoop)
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
