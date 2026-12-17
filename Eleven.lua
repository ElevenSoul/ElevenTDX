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

local VERSION = "1.19.1"   -- bump on every release (major.minor.patch[-alpha|-beta]) and note it in the README changelog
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
	Accent = "Iris", UIScale = 1, Toasts = true, Sort = "Hash", UpgradeQueue = true, ChainAbilities = true, LoadAfterTeleport = true,
	AutoSkip = false, SkipMode = "all", SkipWaves = "", SkipFormat = false,
	LobbyWindow = true, LobbyPage = "Guides", Dock = "Right", PanelOpen = false, Tucked = false, TagsAlways = false, GlowAlways = false,
	AimCalls = false, AimMode = {}, RecordAll = false, RecordKeep = 25, MapPrints = {}, GuideRun = false,
}
local DEFAULTS = {}
for k, v in pairs(Cfg) do DEFAULTS[k] = type(v) == "table" and table.clone(v) or v end
-- options whose "off" value is false but whose real value is a table or a string
local FLEX = { WaveSource = "string", BaseSource = "string", PlaceFormat = "table", SellFormat = "table", SkipFormat = "table", Pinned = "table", AimCalls = "table", GuideRun = "table" }
local LISTS = { AbilityOff = true, ARSkip = true, LoadoutExtra = true }
local MAPS = { AimMode = true, MapPrints = true }   -- text -> text
local Store = { File = "Eleven.json", OldFile = "PrismHolo.json" }
-- profiles: each keeps its own settings. Eleven.json is the "Main" profile's file and also keeps the shared settings
local Prof = {
	SHARED = {
		PlaceFormat = true, SellFormat = true, SkipFormat = true, WaveSource = true, BaseSource = true, AimCalls = true, MapPrints = true,   -- what Eleven learned about the game
		Pinned = true, Page = true, LobbyPage = true, Dock = true, PanelOpen = true,                                      -- where things are on screen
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
-- settings older versions had: dropped quietly (ReplayWaves went with macro replay in 1.15.0; auto join, the window
-- and the overlay widgets went with the side panel in 1.16.0)
Store.RETIRED = {
	ReplayWaves = true, AutoJoin = true, JoinPick = true, JoinDelay = true, JoinCalls = true, StatusHud = true, HudPos = true,
	WinPos = true, Zoomed = true, GuidePos = true, Overlay = true, OverlayScale = true,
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
-- in the lobby Eleven shows the panel with guides, macros, profiles and settings, and does no match work.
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
	-- each line keeps the wave it was done on ("W5 place 2 farm"), and lines only join up within a wave
	local function wv(x) return type(x.Wave) == "number" and math.floor(x.Wave) or nil end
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
App.Root = U.New("ScreenGui", { Name = "Eleven", ResetOnSpawn = false, IgnoreGuiInset = true, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 60 })
App.ToastGui = U.New("ScreenGui", { Name = "ElevenToasts", ResetOnSpawn = false, IgnoreGuiInset = true, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 62 })
App.World = U.New("Folder", { Name = "ElevenWorld" })
App.Guis = { App.Root, App.ToastGui }
App.Tags, App.Lights, App.LightSeen, App.Rows, App.Pages = {}, {}, {}, {}, {}
App.Visible, App.Open, App.Mode, App.Frame, App.Query = true, false, nil, 0, ""
App.RAIL, App.DRAWER, App.FLOAT = 56, 372, 290   -- widths: a tab, the sheet, the guide and notification cards
App.PageUpdate = {}
App.Data = {}   -- what the game shows right now: Wave, Cash, Hp, Max (refreshed twice a second)

--// ----------------------------------------------------------
--// KIT  (the panel's building blocks)
--// A section is a small grey title over a rounded card. Settings in a card are rows split by hairlines, each with
--// a sliding switch. Buttons are soft rounded rectangles; your accent colour is kept for the main action and for
--// switches that are on. Choices are a segmented control with a sliding marker.
--// ----------------------------------------------------------
local K = {}
local AUTO_X, AUTO_Y, AUTO_NONE = Enum.AutomaticSize.X, Enum.AutomaticSize.Y, Enum.AutomaticSize.None
local DIR_H, DIR_V = Enum.FillDirection.Horizontal, Enum.FillDirection.Vertical
local AL_LEFT, AL_RIGHT, AL_CENTER = Enum.HorizontalAlignment.Left, Enum.HorizontalAlignment.Right, Enum.HorizontalAlignment.Center
local VA_CENTER = Enum.VerticalAlignment.Center
local TX_CENTER, TX_RIGHT = Enum.TextXAlignment.Center, Enum.TextXAlignment.Right
local NO_CUT = Enum.TextTruncate.None
local ROUND = UDim.new(1, 0)
-- the panel's surfaces: the sheet, the cards on it, and the hairlines between rows
T.Sheet, T.Tile, T.Tab, T.Well = Color3.fromRGB(21, 22, 29), Color3.fromRGB(29, 31, 40), Color3.fromRGB(27, 29, 37), Color3.fromRGB(13, 14, 19)

function U.Initials(name)
	name = tostring(name or "?")
	local a, b = string.match(name, "^(%w)%w*%s+(%w)")
	if a then return string.upper(a .. b) end
	return string.upper(string.sub(name, 1, 1)) .. string.lower(string.sub(name, 2, 2))
end
-- a rounded tile with letters on it (tower pictures sit on top of one)
function U.Avatar(parent, text, color, size, props)
	props = props or {}
	props.Parent = parent
	props.BackgroundColor3 = color or T.Raised
	props.BackgroundTransparency = 0.55
	props.Size = UDim2.fromOffset(size, size)
	local f = U.Frame(props)
	U.Corner(math.max(4, math.floor(size * 0.3))).Parent = f
	local l = U.Text({ Parent = f, Text = text, Font = T.Bold, TextSize = math.max(9, math.floor(size * 0.4)), TextColor3 = T.White, TextXAlignment = TX_CENTER, Size = UDim2.fromScale(1, 1), TextTruncate = NO_CUT })
	return f, l
end
function U.HealthColor(f)
	f = tonumber(f) or 0
	if f > 0.6 then return T.Good end
	if f > 0.3 then return T.Warn end
	return T.Bad
end
-- a hairline at the top of a row, unless it's the first thing in its card
local function hairline(parent, row, y)
	local first = true
	for _, c in ipairs(parent:GetChildren()) do
		if c ~= row and c:IsA("GuiObject") then first = false break end
	end
	if first then return end
	U.Frame({ Parent = row, BackgroundColor3 = T.White, BackgroundTransparency = 0.94, Position = UDim2.new(0, 0, 0, y or -5), Size = UDim2.new(1, 0, 0, 1) })
end
function K.Text(parent, text, size, color, font, order, props)
	props = props or {}
	props.Parent = parent
	props.Text = text or ""
	props.TextSize = size or 13
	props.TextColor3 = color or T.Text
	props.Font = font or T.Regular
	props.LayoutOrder = order
	props.Size = props.Size or UDim2.new(1, 0, 0, (size or 13) + 4)
	return U.Text(props)
end
-- a small grey label over a control
function K.Label(parent, text, order)
	return U.Text({ Parent = parent, Text = text, Font = T.Bold, TextSize = 11, TextColor3 = T.Sub, Size = UDim2.new(1, 0, 0, 14), LayoutOrder = order })
end
function K.Para(parent, text, color, order)
	return U.Text({ Parent = parent, Text = text or "", Font = T.Regular, TextSize = 12, TextColor3 = color or T.Sub, TextWrapped = true, RichText = true,
		AutomaticSize = AUTO_Y, Size = UDim2.new(1, 0, 0, 14), LayoutOrder = order })
end
function K.Stack(parent, order, gap, props)
	props = props or {}
	props.Parent = parent
	props.Size = props.Size or UDim2.new(1, 0, 0, 0)
	props.AutomaticSize = AUTO_Y
	props.LayoutOrder = order
	local f = U.Frame(props)
	U.List(DIR_V, gap or 8).Parent = f
	return f
end
function K.Flow(parent, order, gap)
	local f = U.Frame({ Parent = parent, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = AUTO_Y, LayoutOrder = order })
	local l = U.List(DIR_H, gap or 6, AL_LEFT, VA_CENTER)
	pcall(function() l.Wraps = true end)
	l.Parent = f
	return f
end
function K.Grid(parent, cols, h, order)
	local f = U.Frame({ Parent = parent, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = AUTO_Y, LayoutOrder = order })
	U.New("UIGridLayout", { Parent = f, CellSize = UDim2.new(1 / cols, -math.ceil(10 * (cols - 1) / cols), 0, h), CellPadding = UDim2.fromOffset(10, 10), SortOrder = Enum.SortOrder.LayoutOrder })
	return f
end
-- a section: a small grey title (with a slot on its right for buttons) over a rounded card. Returns the card's inside,
-- the slot, and the whole section
function K.Card(parent, title, order)
	local c = U.Frame({ Parent = parent, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = AUTO_Y, LayoutOrder = order })
	U.List(DIR_V, 8).Parent = c
	local right
	if title then
		local head = U.Frame({ Parent = c, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 1 })
		U.Text({ Parent = head, Name = "Title", Text = title, Font = T.Bold, TextSize = 12, TextColor3 = T.Sub, Position = UDim2.fromOffset(4, 0), Size = UDim2.new(1, -4, 1, 0) })
		right = U.Frame({ Parent = head, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 0, 0.5, 0), Size = UDim2.new(0.7, 0, 0, 30) })
		U.List(DIR_H, 6, AL_RIGHT, VA_CENTER).Parent = right
	end
	local body = U.Frame({ Parent = c, BackgroundColor3 = T.Tile, BackgroundTransparency = 0, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = AUTO_Y, LayoutOrder = 2 })
	U.Corner(16).Parent = body
	U.Stroke(0.945).Parent = body
	U.Pad(12, 14, 12, 14).Parent = body
	U.List(DIR_V, 10).Parent = body
	return body, right, c
end
-- a button. kind: nil (soft), "solid" (your accent colour), "danger", or "quiet" (text only). cb(button)
function K.Btn(parent, text, kind, cb, w, order)
	local solid, danger, quiet = kind == "solid", kind == "danger", kind == "quiet"
	local fill = solid and T.Accent or (danger and T.Bad or T.White)
	local rest = solid and 0 or (danger and 0.85 or (quiet and 1 or 0.92))
	local b = U.Text({
		Class = "TextButton", Parent = parent, Text = text, Font = T.Bold, TextSize = 12, TextXAlignment = TX_CENTER, TextTruncate = NO_CUT,
		TextColor3 = solid and T.White or (danger and T.Bad or T.Text), BackgroundColor3 = fill, BackgroundTransparency = rest,
		Size = UDim2.fromOffset(w or 0, 30), AutomaticSize = w and AUTO_NONE or AUTO_X, LayoutOrder = order, AutoButtonColor = false,
	})
	U.Corner(10).Parent = b
	if not w then U.Pad(0, 13, 0, 13).Parent = b end
	local st = U.Stroke(solid and 0.8 or (danger and 0.7 or (quiet and 1 or 0.92)), danger and T.Bad or T.White)
	st.Parent = b
	if solid then
		Theme.Bind(b, "BackgroundColor3", function() return T.Accent end)
		U.New("UIGradient", { Parent = b, Rotation = 90, Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(205, 205, 210)) })
	end
	local sc = U.New("UIScale", { Parent = b, Scale = 1 })
	b.MouseEnter:Connect(function() b.BackgroundTransparency = solid and 0 or math.max(0, rest - 0.05) if solid then b.TextTransparency = 0 end end)
	b.MouseLeave:Connect(function() b.BackgroundTransparency = rest sc.Scale = 1 end)
	b.MouseButton1Down:Connect(function() U.Tween(sc, 0.08, { Scale = 0.96 }) end)
	b.MouseButton1Up:Connect(function() U.Tween(sc, 0.12, { Scale = 1 }) end)
	b.MouseButton1Click:Connect(function() U.Safe("button " .. text, cb, b) end)
	return b
end
-- a sliding switch: grey with the knob on the left when off, your accent colour with the knob on the right when on.
-- Returns set(on) and the button
function K.Check(parent, on, cb)
	local b = U.Text({ Class = "TextButton", Parent = parent, Text = "", BackgroundColor3 = T.Raised, BackgroundTransparency = 0, Size = UDim2.fromOffset(40, 24), AutoButtonColor = false })
	U.Corner(ROUND).Parent = b
	local shade = U.Frame({ Parent = b, BackgroundColor3 = Color3.new(0, 0, 0), BackgroundTransparency = 0.7, AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 3, 0.5, 1), Size = UDim2.fromOffset(18, 18) })
	U.Corner(ROUND).Parent = shade
	local knob = U.Frame({ Parent = b, BackgroundColor3 = T.White, BackgroundTransparency = 0, AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 3, 0.5, 0), Size = UDim2.fromOffset(18, 18) })
	U.Corner(ROUND).Parent = knob
	local state = on and true or false
	local function set(v, anim)
		state = v and true or false
		local x = state and 19 or 3
		local t = anim and 0.16 or 0.01
		U.Tween(knob, t, { Position = UDim2.new(0, x, 0.5, 0) })
		U.Tween(shade, t, { Position = UDim2.new(0, x, 0.5, 1) })
		U.Tween(b, t, { BackgroundColor3 = state and T.Accent or T.Raised })
		knob.BackgroundColor3 = state and T.White or Color3.fromRGB(214, 217, 228)
	end
	set(state)
	Theme.Paint(b, function() b.BackgroundColor3 = state and T.Accent or T.Raised end)
	b.MouseButton1Click:Connect(function()
		set(not state, true)
		U.Safe("switch", cb, state)
	end)
	return function(v) set(v, true) end, b
end
-- a line in a card: a title (and a smaller line under it) on the left, a slot on the right. Rows after the first get a hairline
function K.Row(parent, title, desc, order, slotW)
	slotW = slotW or 40
	local r = U.Frame({ Parent = parent, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = AUTO_Y, LayoutOrder = order })
	hairline(parent, r, -5)
	U.Pad(2, 0, 2, 0).Parent = r
	local left = U.Frame({ Parent = r, Size = UDim2.new(1, -slotW - 12, 0, 0), AutomaticSize = AUTO_Y })
	U.List(DIR_V, 2).Parent = left
	local t = U.Text({ Parent = left, Text = title or "", Font = T.Bold, TextSize = 13, TextColor3 = T.Text, TextWrapped = true, AutomaticSize = AUTO_Y, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 1 })
	local d = U.Text({ Parent = left, Text = desc or "", Font = T.Regular, TextSize = 11, TextColor3 = T.Muted, TextWrapped = true, RichText = true, AutomaticSize = AUTO_Y,
		Size = UDim2.new(1, 0, 0, 13), LayoutOrder = 2, Visible = desc ~= nil and desc ~= "" })
	local slot = U.Frame({ Parent = r, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 0, 0.5, 0), Size = UDim2.fromOffset(slotW, 30) })
	U.List(DIR_H, 6, AL_RIGHT, VA_CENTER).Parent = slot
	return r, slot, t, d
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
end
function K.Option(parent, title, desc, key, order, after)
	local r, slot, _, d = K.Row(parent, title, desc, order, 40)
	if after then App.SwitchAfter[key] = after end
	App.BindSwitch(key, (K.Check(slot, Cfg[key], function(v) App.SetOption(key, v) end)))
	return r, d
end
-- a segmented control: the choices side by side in a dark well, a marker slides to the one you pick. Returns set(value)
function K.Choice(parent, options, value, cb, order)
	local track = U.Frame({ Parent = parent, BackgroundColor3 = T.Well, BackgroundTransparency = 0.2, Size = UDim2.new(1, 0, 0, 34), LayoutOrder = order })
	U.Corner(11).Parent = track
	U.Stroke(0.95).Parent = track
	local n = #options
	local mark = U.Frame({ Parent = track, BackgroundColor3 = T.Raised, BackgroundTransparency = 0, Position = UDim2.new(0, 3, 0, 3), Size = UDim2.new(1 / n, -6 / n, 1, -6) })
	U.Corner(8).Parent = mark
	U.Stroke(0.9).Parent = mark
	local btns, cur = {}, value
	local function paint(anim)
		local idx = 1
		for i, o in ipairs(options) do if o == cur then idx = i end end
		local pos = UDim2.new((idx - 1) / n, 3 - (idx - 1) * 6 / n, 0, 3)
		if anim then U.Tween(mark, 0.18, { Position = pos }) else mark.Position = pos end
		for o, b in pairs(btns) do b.TextColor3 = o == cur and T.Text or T.Muted end
	end
	for i, o in ipairs(options) do
		local b = U.Text({ Class = "TextButton", Parent = track, Text = o, Font = T.Bold, TextSize = 11, TextXAlignment = TX_CENTER, BackgroundTransparency = 1,
			Position = UDim2.fromScale((i - 1) / n, 0), Size = UDim2.fromScale(1 / n, 1), ZIndex = 2, TextTruncate = NO_CUT })
		btns[o] = b
		b.MouseButton1Click:Connect(function()
			if cur == o then return end
			cur = o
			paint(true)
			U.Safe("choice", cb, o)
		end)
	end
	paint(false)
	return function(v) cur = v paint(true) end, track
end
function K.Field(parent, placeholder, order, w)
	local b = U.New("TextBox", {
		Parent = parent, Text = "", PlaceholderText = placeholder or "", PlaceholderColor3 = T.Muted, Font = T.Regular, TextSize = 12, TextColor3 = T.Text,
		TextXAlignment = Enum.TextXAlignment.Left, ClearTextOnFocus = false, BackgroundColor3 = T.Well, BackgroundTransparency = 0.2, BorderSizePixel = 0,
		Size = w and UDim2.fromOffset(w, 34) or UDim2.new(1, 0, 0, 34), ClipsDescendants = true, LayoutOrder = order,
	})
	U.Corner(10).Parent = b
	U.Pad(0, 12, 0, 12).Parent = b
	local st = U.Stroke(0.93)
	st.Parent = b
	b.Focused:Connect(function() st.Color = T.Accent st.Transparency = 0.25 end)
	b.FocusLost:Connect(function() st.Color = T.White st.Transparency = 0.93 end)
	return b
end
-- a text box with a button at its end; cb(box) runs on the button (and on Enter, unless noEnter)
function K.FieldBtn(parent, placeholder, label, cb, order, kind, noEnter)
	local r = U.Frame({ Parent = parent, Size = UDim2.new(1, 0, 0, 34), LayoutOrder = order })
	local f = K.Field(r, placeholder)
	local bw = math.max(70, math.ceil(U.TextWidth(label, 12, T.Bold)) + 28)
	f.Size = UDim2.new(1, -bw - 8, 0, 34)
	local b = K.Btn(r, label, kind or "solid", function() cb(f) end, bw)
	b.Size = UDim2.fromOffset(bw, 34)
	b.AnchorPoint = Vector2.new(1, 0)
	b.Position = UDim2.fromScale(1, 0)
	if not noEnter then f.FocusLost:Connect(function(enter) if enter then U.Safe(label, cb, f) end end) end
	return f, b, r
end
-- a thin rounded bar. Returns set(fraction, colour) and the track
function K.Bar(parent, props)
	props = props or {}
	props.Parent = parent
	props.BackgroundColor3 = T.White
	props.BackgroundTransparency = 0.91
	props.Size = props.Size or UDim2.new(1, 0, 0, 4)
	local track = U.Frame(props)
	U.Corner(ROUND).Parent = track
	local fill = U.Frame({ Parent = track, BackgroundColor3 = T.Accent, BackgroundTransparency = 0, Size = UDim2.fromScale(0, 1) })
	U.Corner(ROUND).Parent = fill
	return function(f, col)
		fill.Size = UDim2.fromScale(math.clamp(tonumber(f) or 0, 0, 1), 1)
		fill.BackgroundColor3 = col or T.Accent
	end, track
end
function K.KV(parent, key, value, order, col)
	local r = U.Frame({ Parent = parent, Size = UDim2.new(1, 0, 0, 20), LayoutOrder = order })
	U.Text({ Parent = r, Text = key, Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Size = UDim2.new(0.45, 0, 1, 0) })
	return U.Text({ Parent = r, Text = value or "", RichText = true, Font = T.Bold, TextSize = 12, TextColor3 = col or T.Text, TextXAlignment = TX_RIGHT, Position = UDim2.fromScale(0.45, 0), Size = UDim2.new(0.55, 0, 1, 0) })
end
-- a number on its own card
function K.Stat(parent, label, order)
	local f = U.Frame({ Parent = parent, BackgroundColor3 = T.Tile, BackgroundTransparency = 0, LayoutOrder = order })
	U.Corner(16).Parent = f
	U.Stroke(0.945).Parent = f
	U.Text({ Parent = f, Text = label, Font = T.Bold, TextSize = 11, TextColor3 = T.Sub, Position = UDim2.fromOffset(14, 12), Size = UDim2.new(1, -28, 0, 14) })
	local v = U.Text({ Parent = f, Text = "–", Font = T.Black, TextSize = 24, TextColor3 = T.Text, Position = UDim2.fromOffset(14, 28), Size = UDim2.new(1, -28, 0, 28) })
	local s = U.Text({ Parent = f, Text = "", Font = T.Regular, TextSize = 10, TextColor3 = T.Muted, Position = UDim2.fromOffset(14, 57), Size = UDim2.new(1, -28, 0, 13) })
	local set, bar = K.Bar(f, { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 14, 1, -10), Size = UDim2.new(1, -28, 0, 4) })
	bar.Visible = false
	return { Value = v, Sub = s, SetBar = set, Bar = bar }
end
function K.Empty(parent, text, order)
	return U.Text({ Parent = parent, Text = text or "", Font = T.Regular, TextSize = 12, TextColor3 = T.Muted, TextWrapped = true, TextXAlignment = TX_CENTER,
		AutomaticSize = AUTO_Y, Size = UDim2.new(1, 0, 0, 44), LayoutOrder = order })
end
-- a small tinted label
function K.Tag(parent, text, col, order)
	local l = U.Text({ Parent = parent, Text = text or "", Font = T.Bold, TextSize = 10, TextColor3 = col or T.Sub, BackgroundColor3 = col or T.Sub, BackgroundTransparency = 0.85,
		Size = UDim2.fromOffset(0, 20), AutomaticSize = AUTO_X, TextXAlignment = TX_CENTER, LayoutOrder = order, TextTruncate = NO_CUT })
	U.Corner(7).Parent = l
	U.Pad(0, 7, 0, 7).Parent = l
	return l
end
function K.SetTag(l, text, col)
	l.Text = text
	l.TextColor3 = col or T.Sub
	l.BackgroundColor3 = col or T.Sub
end
-- one entry in a list inside a card: split from the one before it by a hairline
function K.Item(parent, order, gap)
	local r = U.Frame({ Parent = parent, BackgroundColor3 = T.White, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = AUTO_Y, LayoutOrder = order })
	U.Corner(12).Parent = r
	hairline(parent, r, -6)
	U.Pad(6, 0, 6, 0).Parent = r
	U.List(DIR_V, gap or 8).Parent = r
	return r
end
-- the head of a list entry: a tower picture (or nothing), a title and a line under it, and a slot on the right
function K.ItemHead(parent, icon, title, sub, order, slotW)
	slotW = slotW or 0
	local h = U.Frame({ Parent = parent, Size = UDim2.new(1, 0, 0, 36), LayoutOrder = order })
	local x = 0
	if icon then
		App.TowerIcon(h, icon, 36)
		x = 46
	end
	local t = U.Text({ Parent = h, Text = title or "", Font = T.Bold, TextSize = 13, TextColor3 = T.Text, Position = UDim2.fromOffset(x, 2), Size = UDim2.new(1, -x - slotW - 6, 0, 17) })
	local s = U.Text({ Parent = h, Text = sub or "", RichText = true, Font = T.Regular, TextSize = 11, TextColor3 = T.Sub, Position = UDim2.fromOffset(x, 19), Size = UDim2.new(1, -x - slotW - 6, 0, 14) })
	local slot = U.Frame({ Parent = h, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 0, 0.5, 0), Size = UDim2.fromOffset(slotW, 30) })
	U.List(DIR_H, 6, AL_RIGHT, VA_CENTER).Parent = slot
	return h, t, s, slot
end
function K.Clear(f)
	for _, c in ipairs(f:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
end
-- copy a code, or put it in a box when the executor can't copy
function K.CopyOr(code, box, what)
	local f = (typeof(setclipboard) == "function" and setclipboard) or (typeof(toclipboard) == "function" and toclipboard)
	if f and pcall(f, code) then
		App.Flash("Code for " .. what .. " copied", T.Good)
	elseif box then
		box.Text = code
		App.Flash("Your executor can't copy: the code is in the box, select it and press Ctrl+C", T.Warn)
	end
end
-- a button that needs a second press within 3 seconds
function K.Armed(btn, label, again)
	local t = btn:GetAttribute("ArmedAt")
	if not t or os.clock() - t > 3 then
		btn:SetAttribute("ArmedAt", os.clock())
		btn.Text = again or "Press again"
		task.delay(3, function() if btn.Parent and os.clock() - (btn:GetAttribute("ArmedAt") or 0) >= 2.9 then btn.Text = label end end)
		return false
	end
	btn:SetAttribute("ArmedAt", nil)
	return true
end
-- line icons drawn from frames, so they look the same on every client (16 x 16)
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
function App.ICONS.home(b) return { iconPart(b, 0, 0, 7, 7, 2), iconPart(b, 9, 0, 7, 7, 2), iconPart(b, 0, 9, 7, 7, 2), iconPart(b, 9, 9, 7, 7, 2) } end
function App.ICONS.towers(b) return { iconPart(b, 1, 8, 4, 8, 1), iconPart(b, 6, 2, 4, 14, 1), iconPart(b, 11, 5, 4, 11, 1) } end
function App.ICONS.replace(b) return { iconPart(b, 1.5, 1.5, 13, 13, ROUND, 2), iconPart(b, 10, 0, 6, 6, ROUND) } end
function App.ICONS.abilities(b) return { iconPart(b, 0.5, 0.5, 15, 15, ROUND, 1.5), iconPart(b, 4.5, 4.5, 7, 7, ROUND) } end
function App.ICONS.queue(b) return { iconPart(b, 0.75, 0.75, 14.5, 14.5, 4, 1.5), iconPart(b, 7, 3.5, 2, 9, 1), iconPart(b, 3.5, 7, 9, 2, 1) } end
function App.ICONS.macro(b) return { iconPart(b, 0, 0.5, 6, 6, ROUND), iconPart(b, 8.5, 2.5, 7.5, 2, 1), iconPart(b, 0, 9, 16, 2, 1), iconPart(b, 0, 13.5, 11, 2, 1) } end
function App.ICONS.guides(b) return { iconPart(b, 1.5, 0.75, 13, 14.5, 3, 1.5), iconPart(b, 4.5, 4.5, 7, 1.5, 1), iconPart(b, 4.5, 7.5, 7, 1.5, 1), iconPart(b, 4.5, 10.5, 4, 1.5, 1) } end
function App.ICONS.match(b) return { iconPart(b, 2, 1, 2, 14, 1), iconPart(b, 4, 1, 10, 7, 2) } end
function App.ICONS.profiles(b) return { iconPart(b, 4.5, 0, 7, 7, ROUND), iconPart(b, 1.5, 9, 13, 7, 4) } end
function App.ICONS.settings(b)
	return { iconPart(b, 0, 2.5, 16, 2, 1), iconPart(b, 0, 7, 16, 2, 1), iconPart(b, 0, 11.5, 16, 2, 1),
		iconPart(b, 2, 1, 5, 5, ROUND), iconPart(b, 9, 5.5, 5, 5, ROUND), iconPart(b, 5, 10, 5, 5, ROUND) }
end
function App.ICONS.skip(b) return { iconPart(b, 1, 3, 2.5, 10, 1), iconPart(b, 5, 3, 2.5, 10, 1), iconPart(b, 9.5, 2, 6, 12, 2) } end
-- Eleven's own icons: icons/sheet.png on GitHub, 4 x 4 white icons of 64 px (drawn from icons/src/*.svg),
-- downloaded once and recoloured here. Until the sheet is there, or if the executor can't show downloaded pictures,
-- the icons above (drawn from frames) stand in
App.ICON_INDEX = {
	home = 0, towers = 1, replace = 2, abilities = 3, queue = 4, guides = 5, macro = 6, match = 7,
	profiles = 8, settings = 9, skip = 10, close = 11, check = 12, alert = 13, info = 14, search = 15,
}
App.ICON_CELL, App.ICON_COLS = 64, 4
App.IconWaits = {}
-- cb(sheet) once the sheet is there (now, if it already is)
function App.OnIcons(cb)
	if App.IconSheet then pcall(cb, App.IconSheet) return end
	if App.IconsCan and App.IconsCan() then table.insert(App.IconWaits, cb) end
end
-- an icon (16 x 16 unless props.Size says otherwise), and set(colour) to recolour it
function App.Icon(kind, parent, props)
	props = props or {}
	props.Parent = parent
	props.Size = props.Size or UDim2.fromOffset(16, 16)
	local box = U.Frame(props)
	local color = T.Sub
	local idx = App.ICON_INDEX[kind]
	local img
	if idx then
		local cell = App.ICON_CELL
		img = U.New("ImageLabel", {
			Parent = box, Name = "Icon", BackgroundTransparency = 1, BorderSizePixel = 0, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.fromScale(1.25, 1.25), Image = App.IconSheet or "", ImageColor3 = color, ZIndex = box.ZIndex, ScaleType = Enum.ScaleType.Stretch,
			ImageRectOffset = Vector2.new((idx % App.ICON_COLS) * cell, math.floor(idx / App.ICON_COLS) * cell), ImageRectSize = Vector2.new(cell, cell),
		})
	end
	local parts = (not (img and App.IconSheet)) and App.ICONS[kind] and App.ICONS[kind](box) or {}
	local function set(c)
		color = c
		if img then img.ImageColor3 = c end
		for _, p in ipairs(parts) do
			if p.S then p.S.Color = c else p.F.BackgroundColor3 = c end
		end
	end
	if img and not App.IconSheet then
		App.OnIcons(function(id)
			if not img.Parent then return end
			img.Image = id
			for _, p in ipairs(parts) do pcall(function() p.F:Destroy() end) end
			parts = {}
		end)
	end
	return box, set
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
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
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

--// ==========================================================
--// PANEL  (notebook tabs on the edge of the screen, a sheet that slides out of it, and a bookmark)
--// Each section is a tab sticking out of the screen edge, with its own colour on its outer side. Pick one and the
--// sheet slides out with that section; the tabs ride along on its edge and the open one joins the sheet like a
--// divider in a notebook. The bookmark at the top (11, the wave and your base health) tucks everything away and
--// brings it back. The sheet is as tall as what's in it.
--// ==========================================================
local P = { Btns = {}, Scales = {}, Floats = {}, Shades = {} }
App.P = P
App.SECTION_COLORS = {
	Home = Color3.fromRGB(124, 108, 255), Towers = Color3.fromRGB(56, 189, 248), Replace = Color3.fromRGB(52, 211, 153),
	Abilities = Color3.fromRGB(251, 191, 36), Queue = Color3.fromRGB(167, 139, 250), Guides = Color3.fromRGB(45, 212, 191),
	Macro = Color3.fromRGB(248, 113, 113), Match = Color3.fromRGB(251, 146, 60), Profiles = Color3.fromRGB(244, 114, 182),
	Settings = Color3.fromRGB(148, 163, 184),
}
App.SECTIONS = Live.Lobby and {
	{ "Guides", "guides" }, { "Macro", "macro" }, { "Profiles", "profiles" }, { "Settings", "settings" },
} or {
	{ "Home", "home" }, { "Towers", "towers" }, { "Replace", "replace" }, { "Abilities", "abilities" }, { "Queue", "queue" },
	{ "Guides", "guides" }, { "Macro", "macro" }, { "Match", "match" }, { "Profiles", "profiles" }, { "Settings", "settings" },
}
App.Tucked = Cfg.Tucked and true or false
-- sizes: a tab (14 of it hidden under the sheet or past the screen edge), the sheet, the bookmark
P.TAB_W, P.TAB_ON, P.TAB_H, P.TAB_GAP, P.UNDER = 56, 64, 40, 6, 14
P.MARK_W, P.MARK_H = 60, 66
P.HEAD = 74
P.STRIP = Live.Lobby and 0 or 60
P.FOOT = 40
function P.Right() return Cfg.Dock ~= "Left" end
function P.Top()
	local ok, v = pcall(function() return S.GuiService:GetGuiInset() end)
	return (ok and v.Y or 36) + 10
end
function P.View()
	local cam = workspace.CurrentCamera
	return cam and cam.ViewportSize or Vector2.new(1280, 720)
end
function P.Scale()
	local h = P.View().Y
	return (tonumber(Cfg.UIScale) or 1) * math.clamp(h / 900, 0.78, 1)
end
function P.Scaled(f)
	local s = U.New("UIScale", { Parent = f, Scale = 1 })
	table.insert(P.Scales, s)
	return f
end
-- a floating surface: the sheet's colour, a hairline edge and a soft shadow under it
function P.Surface(f, radius)
	f.BackgroundColor3 = T.Sheet
	f.BackgroundTransparency = 0.02
	U.Corner(radius).Parent = f
	U.Stroke(0.93).Parent = f
	return f
end
-- a soft shadow: three dark rounded layers behind a frame, a little bigger each
function P.Shadow(parent, radius, z)
	local layers = {}
	for i, x in ipairs({ { 4, 0.82 }, { 10, 0.9 }, { 18, 0.95 } }) do
		local f = U.Frame({ Parent = parent, BackgroundColor3 = Color3.new(0, 0, 0), BackgroundTransparency = x[2], AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.new(0.5, 0, 0.5, 4 + i), Size = UDim2.new(1, x[1] * 2, 1, x[1] * 2), ZIndex = z or 0 })
		U.Corner(radius + x[1]).Parent = f
		layers[i] = f
	end
	return layers
end

-- the name of a tab, next to it while you point at it
App.Tip = U.Text({ Parent = App.Root, Text = "", Font = T.Bold, TextSize = 12, TextColor3 = T.Text, BackgroundColor3 = T.Tile, BackgroundTransparency = 0,
	AutomaticSize = AUTO_X, Size = UDim2.fromOffset(0, 28), Visible = false, ZIndex = 30, TextTruncate = NO_CUT })
U.Corner(9).Parent = App.Tip
U.Pad(0, 11, 0, 11).Parent = App.Tip
U.Stroke(0.9).Parent = App.Tip
function App.ShowTip(g, text)
	if not text then App.Tip.Visible = false return end
	App.Tip.Text = text
	local p, sz = g.AbsolutePosition, g.AbsoluteSize
	local right = P.Right()
	App.Tip.AnchorPoint = Vector2.new(right and 1 or 0, 0.5)
	App.Tip.Position = UDim2.fromOffset(right and (p.X - 8) or (p.X + sz.X + 8), p.Y + sz.Y / 2)
	App.Tip.Visible = true
end
function P.Tipped(g, text)
	g.MouseEnter:Connect(function() App.ShowTip(g, type(text) == "function" and text() or text) end)
	g.MouseLeave:Connect(function() App.ShowTip(g, nil) end)
end

--// the sheet ---------------------------------------------------
-- P.Sheet holds a shadow and the surface. It is 24 wider than you see: that part is past the screen edge, so the
-- sheet's outer corners never show
P.Sheet = P.Scaled(U.Frame({ Name = "Sheet", Parent = App.Root, ZIndex = 4, Visible = false }))
P.Shades.Sheet = P.Shadow(P.Sheet, 20)
P.Surf = P.Surface(U.Frame({ Parent = P.Sheet, Size = UDim2.fromScale(1, 1), ClipsDescendants = true }), 20)
P.Page = U.Frame({ Parent = P.Surf, Size = UDim2.new(1, -24, 1, 0) })
-- a wash of the section's colour behind the header
P.Wash = U.Frame({ Parent = P.Page, BackgroundColor3 = T.Accent, BackgroundTransparency = 0, Size = UDim2.new(1, 24, 0, 180) })
U.Corner(20).Parent = P.Wash
P.WashGrad = U.New("UIGradient", { Parent = P.Wash, Rotation = 90, Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.8), NumberSequenceKeypoint.new(1, 1) }) })
-- the header: the section's badge, its name, a line under it, close
P.Head = U.Frame({ Parent = P.Page, Size = UDim2.new(1, 0, 0, P.HEAD) })
P.Badge = U.Frame({ Parent = P.Head, BackgroundColor3 = T.Accent, BackgroundTransparency = 0.82, Position = UDim2.fromOffset(18, 18), Size = UDim2.fromOffset(40, 40) })
U.Corner(13).Parent = P.Badge
P.BadgeStroke = U.Stroke(0.6, T.Accent, 1)
P.BadgeStroke.Parent = P.Badge
P.Title = U.Text({ Parent = P.Head, Text = "", Font = T.Black, TextSize = 21, TextColor3 = T.Text, Position = UDim2.fromOffset(70, 18), Size = UDim2.new(1, -124, 0, 24) })
P.Sub = U.Text({ Parent = P.Head, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Sub, Position = UDim2.fromOffset(70, 42), Size = UDim2.new(1, -124, 0, 15) })
P.Close = U.Text({ Class = "TextButton", Parent = P.Head, Text = "×", Font = T.Bold, TextSize = 17, TextColor3 = T.Sub, TextXAlignment = TX_CENTER, BackgroundColor3 = T.White,
	BackgroundTransparency = 0.93, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -16, 0, 22), Size = UDim2.fromOffset(30, 30), TextTruncate = NO_CUT })
U.Corner(ROUND).Parent = P.Close
local _, paintClose = App.Icon("close", P.Close, { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(13, 13) })
paintClose(T.Sub)
App.OnIcons(function() P.Close.Text = "" end)
P.Close.MouseEnter:Connect(function() P.Close.BackgroundTransparency = 0.86 P.Close.TextColor3 = T.Text paintClose(T.Text) end)
P.Close.MouseLeave:Connect(function() P.Close.BackgroundTransparency = 0.93 P.Close.TextColor3 = T.Sub paintClose(T.Sub) end)
P.Close.MouseButton1Click:Connect(function() App.SetOpen(false) end)

-- the strip under the header, in a match: wave, cash, base, and switches for your automation
P.Read, P.Leds = {}, {}
if not Live.Lobby then
	P.Strip = U.Frame({ Parent = P.Page, BackgroundColor3 = T.Well, BackgroundTransparency = 0.25, Position = UDim2.fromOffset(18, P.HEAD), Size = UDim2.new(1, -36, 0, 46) })
	U.Corner(14).Parent = P.Strip
	U.Stroke(0.95).Parent = P.Strip
	local function readout(key, label, x, w)
		U.Text({ Parent = P.Strip, Text = label, Font = T.Bold, TextSize = 10, TextColor3 = T.Muted, Position = UDim2.fromOffset(x, 7), Size = UDim2.fromOffset(w, 12) })
		P.Read[key] = U.Text({ Parent = P.Strip, Text = "–", Font = T.Black, TextSize = 14, TextColor3 = T.Text, Position = UDim2.fromOffset(x, 20), Size = UDim2.fromOffset(w, 18) })
	end
	readout("Wave", "Wave", 14, 44)
	readout("Cash", "Cash", 62, 64)
	readout("Base", "Base", 130, 50)
	local sw = U.Frame({ Parent = P.Strip, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -7, 0.5, 0), Size = UDim2.fromOffset(110, 32) })
	U.List(DIR_H, 5, AL_RIGHT, VA_CENTER).Parent = sw
	local function led(key, icon, name, order, page)
		local b = U.Text({ Class = "TextButton", Parent = sw, Text = "", BackgroundColor3 = T.White, BackgroundTransparency = 0.95, Size = UDim2.fromOffset(32, 32), LayoutOrder = order })
		U.Corner(10).Parent = b
		local ring = U.Stroke(1, T.Good, 1)
		ring.Parent = b
		local _, paint = App.Icon(icon, b, { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5) })
		b.MouseButton1Click:Connect(function()
			App.SetOption(key, not Cfg[key])
			App.ShowTip(b, name .. (Cfg[key] and ": on" or ": off"))
		end)
		b.MouseButton2Click:Connect(function() App.Go(page) end)
		P.Tipped(b, function() return name .. (Cfg[key] and ": on" or ": off") .. "  ·  right-click for more" end)
		P.Leds[key] = { B = b, Ring = ring, Paint = paint }
	end
	led("AutoReplace", "replace", "Auto-replace", 1, "Replace")
	led("AutoAbility", "abilities", "Auto-ability", 2, "Abilities")
	led("AutoSkip", "skip", "Auto skip", 3, "Match")
end
-- the section, and keys at the bottom
P.BodyTop = P.HEAD + P.STRIP + 6
P.Body = U.Frame({ Parent = P.Page, Position = UDim2.fromOffset(0, P.BodyTop), Size = UDim2.new(1, 0, 1, -P.BodyTop - P.FOOT) })
P.Foot = U.Frame({ Parent = P.Page, AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 0, 1, 0), Size = UDim2.new(1, 0, 0, P.FOOT) })
U.Frame({ Parent = P.Foot, BackgroundColor3 = T.White, BackgroundTransparency = 0.94, Size = UDim2.new(1, 0, 0, 1) })
do
	local row = U.Frame({ Parent = P.Foot, Position = UDim2.fromOffset(18, 0), Size = UDim2.new(1, -36, 1, 0) })
	U.List(DIR_H, 6, AL_LEFT, VA_CENTER).Parent = row
	local function kbd(text, order)
		P.Keys = P.Keys or {}
		local k = U.Text({ Parent = row, Text = text, Font = T.Bold, TextSize = 10, TextColor3 = T.Text, TextXAlignment = TX_CENTER, BackgroundColor3 = T.Tile, BackgroundTransparency = 0,
			Size = UDim2.fromOffset(0, 20), AutomaticSize = AUTO_X, LayoutOrder = order, TextTruncate = NO_CUT })
		U.Corner(6).Parent = k
		U.Pad(0, 7, 2, 7).Parent = k
		U.Stroke(0.9).Parent = k
		return k
	end
	local function word(text, order) U.Text({ Parent = row, Text = text, Font = T.Regular, TextSize = 11, TextColor3 = T.Muted, Size = UDim2.fromOffset(0, 20), AutomaticSize = AUTO_X, LayoutOrder = order, TextTruncate = NO_CUT }) end
	P.HideKey = kbd(Cfg.ToggleKey, 1)
	word("hide", 2)
	U.Frame({ Parent = row, Size = UDim2.fromOffset(6, 1), LayoutOrder = 3 })
	kbd("Esc", 4)
	word("close", 5)
	U.Text({ Parent = P.Foot, Text = "v" .. VERSION, Font = T.Regular, TextSize = 11, TextColor3 = T.Muted, TextXAlignment = TX_RIGHT, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -18, 0, 0), Size = UDim2.new(0, 80, 1, 0) })
end

--// the bookmark ------------------------------------------------
P.Shades.Mark = {}
for _, x in ipairs({ { 3, 0.78 }, { 8, 0.9 } }) do
	local f = P.Scaled(U.Frame({ Parent = App.Root, BackgroundColor3 = Color3.new(0, 0, 0), BackgroundTransparency = x[2], Size = UDim2.fromOffset(P.MARK_W + x[1] * 2, P.MARK_H + x[1] * 2), ZIndex = 2 }))
	U.Corner(16 + x[1]).Parent = f
	table.insert(P.Shades.Mark, f)
end
P.Mark = P.Scaled(U.Text({ Class = "TextButton", Name = "Bookmark", Parent = App.Root, Text = "", BackgroundColor3 = T.Accent, BackgroundTransparency = 0, Size = UDim2.fromOffset(P.MARK_W, P.MARK_H), ZIndex = 3 }))
U.Corner(16).Parent = P.Mark
Theme.Bind(P.Mark, "BackgroundColor3", function() return T.Accent end)
U.New("UIGradient", { Parent = P.Mark, Rotation = 90, Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(200, 200, 206)) })
P.MarkIn = U.Frame({ Parent = P.Mark, Size = UDim2.new(1, -P.UNDER, 1, 0), ZIndex = 3 })
U.List(DIR_V, 0, AL_CENTER, VA_CENTER).Parent = P.MarkIn
U.Text({ Parent = P.MarkIn, Text = "11", Font = T.Black, TextSize = 17, TextColor3 = T.White, TextXAlignment = TX_CENTER, Size = UDim2.new(1, 0, 0, 19), LayoutOrder = 1, ZIndex = 3, TextTruncate = NO_CUT })
P.MarkWave = U.Text({ Parent = P.MarkIn, Text = Live.Lobby and "lobby" or "–", Font = T.Bold, TextSize = 10, TextColor3 = T.White, TextTransparency = 0.15, TextXAlignment = TX_CENTER,
	Size = UDim2.new(1, 0, 0, 13), LayoutOrder = 2, ZIndex = 3, TextTruncate = NO_CUT })
U.Frame({ Parent = P.MarkIn, Size = UDim2.new(1, 0, 0, 5), LayoutOrder = 3 })
P.MarkTrack = U.Frame({ Parent = P.MarkIn, BackgroundColor3 = T.White, BackgroundTransparency = 0.65, Size = UDim2.fromOffset(26, 3), LayoutOrder = 4, ZIndex = 3, Visible = false })
U.Corner(ROUND).Parent = P.MarkTrack
P.MarkHp = U.Frame({ Parent = P.MarkTrack, BackgroundColor3 = T.White, BackgroundTransparency = 0, Size = UDim2.fromScale(1, 1), ZIndex = 3 })
U.Corner(ROUND).Parent = P.MarkHp
P.Mark.MouseButton1Click:Connect(function() App.SetTucked(not App.Tucked) end)
P.Tipped(P.Mark, function() return App.Tucked and "Show Eleven" or "Tuck Eleven away" end)

--// the tabs ----------------------------------------------------
P.Tabs = P.Scaled(U.Frame({ Name = "Tabs", Parent = App.Root, Size = UDim2.fromOffset(P.TAB_ON, 0), AutomaticSize = AUTO_Y, ZIndex = 3 }))
P.TabList = U.List(DIR_V, P.TAB_GAP, AL_RIGHT)
P.TabList.Parent = P.Tabs
function P.NavBtn(sec, i)
	local name = sec[1]
	local col = App.SECTION_COLORS[name] or T.Accent
	local b = U.Text({ Class = "TextButton", Parent = P.Tabs, Text = "", BackgroundColor3 = T.Tab, BackgroundTransparency = 0, Size = UDim2.fromOffset(P.TAB_W, P.TAB_H), LayoutOrder = i, ZIndex = 3 })
	U.Corner(13).Parent = b
	U.Stroke(0.94).Parent = b
	local edge = U.Frame({ Parent = b, BackgroundColor3 = col, BackgroundTransparency = 0, Position = UDim2.new(0, 0, 0, 9), Size = UDim2.new(0, 3, 1, -18), ZIndex = 3 })
	U.Corner(ROUND).Parent = edge
	local icon, paint = App.Icon(sec[2], b, { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0, 23, 0.5, 0), ZIndex = 3 })
	for _, d in ipairs(icon:GetDescendants()) do if d:IsA("GuiObject") then d.ZIndex = 3 end end
	local badge = U.Text({ Parent = b, Text = "", Font = T.Bold, TextSize = 9, TextColor3 = T.White, TextXAlignment = TX_CENTER, BackgroundColor3 = T.Raised, BackgroundTransparency = 0,
		AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(2, 3), Size = UDim2.fromOffset(16, 16), AutomaticSize = AUTO_X, Visible = false, ZIndex = 4, TextTruncate = NO_CUT })
	U.Corner(ROUND).Parent = badge
	U.Pad(0, 4, 0, 4).Parent = badge
	local bst = U.Stroke(0, T.Well, 2)
	bst.Parent = badge
	local x = { B = b, Edge = edge, Icon = icon, Paint = paint, Badge = badge, Color = col, Hover = false }
	b.MouseEnter:Connect(function() x.Hover = true App.PaintNav() App.ShowTip(b, name) end)
	b.MouseLeave:Connect(function() x.Hover = false App.PaintNav() App.ShowTip(b, nil) end)
	b.MouseButton1Click:Connect(function() App.Go(name, true) end)
	P.Btns[name] = x
end
for i, sec in ipairs(App.SECTIONS) do P.NavBtn(sec, i) end
-- the open tab joins the sheet: the sheet's colour, wider, its icon in its colour
function App.PaintNav()
	for name, x in pairs(P.Btns) do
		local on = Cfg.Page == name and App.Open
		local w = on and P.TAB_ON or (x.Hover and P.TAB_W + 4 or P.TAB_W)
		if x.W ~= w then
			x.W = w
			U.Tween(x.B, 0.16, { Size = UDim2.fromOffset(w, P.TAB_H) })
		end
		x.B.BackgroundColor3 = on and T.Sheet or (x.Hover and T.Raised or T.Tab)
		x.Paint(on and x.Color or (x.Hover and T.Text or T.Sub))
	end
end
Theme.Paint(P.Tabs, function() pcall(App.PaintNav) end)
-- the badge on a tab: nil hides it, "●" is a dot, anything else is a count
function App.NavMark(name, text, col)
	local x = P.Btns[name]
	if not x then return end
	if text == nil then x.Badge.Visible = false return end
	local dot = text == "●"
	x.Badge.Text = dot and "" or text
	x.Badge.Size = dot and UDim2.fromOffset(10, 10) or UDim2.fromOffset(16, 16)
	x.Badge.AutomaticSize = dot and AUTO_NONE or AUTO_X
	x.Badge.BackgroundColor3 = col or T.Accent
	x.Badge.TextColor3 = (col == T.Warn or col == T.Good) and T.Well or T.White
	x.Badge.Visible = true
end
-- left or right: the coloured edge, the icon and the badge go on the tab's outer side
function P.Layout()
	local right = P.Right()
	P.TabList.HorizontalAlignment = right and AL_RIGHT or AL_LEFT
	for _, x in pairs(P.Btns) do
		x.Edge.AnchorPoint = Vector2.new(right and 0 or 1, 0)
		x.Edge.Position = UDim2.new(right and 0 or 1, 0, 0, 9)
		x.Icon.AnchorPoint = Vector2.new(0.5, 0.5)
		x.Icon.Position = right and UDim2.new(0, 23, 0.5, 0) or UDim2.new(1, -23, 0.5, 0)
		x.Badge.Position = right and UDim2.fromOffset(2, 3) or UDim2.new(1, -2, 0, 3)
	end
	P.MarkIn.Position = UDim2.fromOffset(right and 0 or P.UNDER, 0)
	P.Page.Position = UDim2.fromOffset(right and 0 or 24, 0)
	P.Wash.Position = UDim2.fromOffset(right and 0 or -24, 0)
end

-- the section's look in the header
function P.Paint(name)
	local col = App.SECTION_COLORS[name] or T.Accent
	P.Wash.BackgroundColor3 = col
	P.Badge.BackgroundColor3 = col
	P.BadgeStroke.Color = col
	K.Clear(P.Badge)
	local kind = "home"
	for _, sec in ipairs(App.SECTIONS) do if sec[1] == name then kind = sec[2] end end
	local _, paint = App.Icon(kind, P.Badge, { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(19, 19) })
	paint(col:Lerp(T.White, 0.25))
end

-- the strip and the bookmark: the match in numbers
function App.UpdateRail()
	if P.HideKey.Text ~= Cfg.ToggleKey then P.HideKey.Text = Cfg.ToggleKey end
	if Live.Lobby then return end
	local d = App.Data or {}
	P.Read.Wave.Text = d.Wave ~= nil and tostring(d.Wave) or "–"
	P.MarkWave.Text = d.Wave ~= nil and ("W" .. tostring(d.Wave)) or "–"
	P.Read.Cash.Text = d.Cash ~= nil and ("$" .. U.Short(d.Cash)) or "–"
	if d.Hp and d.Max and d.Max > 0 then
		local f = math.clamp(d.Hp / d.Max, 0, 1)
		P.Read.Base.Text = math.floor(f * 100 + 0.5) .. "%"
		P.Read.Base.TextColor3 = U.HealthColor(f)
		P.MarkTrack.Visible = true
		P.MarkHp.Size = UDim2.fromScale(f, 1)
	else
		P.Read.Base.Text = d.Hp and U.Short(d.Hp) or "–"
		P.Read.Base.TextColor3 = T.Text
		P.MarkTrack.Visible = false
	end
	for key, x in pairs(P.Leds) do
		local on = Cfg[key]
		local col = (key == "AutoReplace" and on and #AR.Queue > 0) and T.Warn or T.Good
		x.B.BackgroundColor3 = on and col or T.White
		x.B.BackgroundTransparency = on and 0.84 or 0.95
		x.Ring.Color = col
		x.Ring.Transparency = on and 0.5 or 1
		x.Paint(on and col or T.Muted)
	end
end

function App.NewPage(name, title, sub)
	local p = { Name = name, Title = title, SubText = sub or "" }
	p.Scroll = U.New("ScrollingFrame", {
		Parent = P.Body, BackgroundTransparency = 1, BorderSizePixel = 0, Size = UDim2.fromScale(1, 1), CanvasSize = UDim2.new(), AutomaticCanvasSize = AUTO_Y,
		ScrollBarThickness = 3, ScrollBarImageColor3 = T.White, ScrollBarImageTransparency = 0.8, Visible = false, ScrollingDirection = Enum.ScrollingDirection.Y,
	})
	U.Pad(12, 18, 18, 18).Parent = p.Scroll
	U.List(DIR_V, 20).Parent = p.Scroll
	p.Scroll:GetPropertyChangedSignal("AbsoluteCanvasSize"):Connect(function() if Cfg.Page == name then P.Fit(true) end end)
	App.Pages[name] = p
	return p
end
function App.SetSub(name, text)
	local p = App.Pages[name]
	if not p then return end
	p.SubText = text or ""
	if Cfg.Page == name and P.Sub.Text ~= p.SubText then P.Sub.Text = p.SubText end
end

--// where everything goes -----------------------------------------
-- the tallest the sheet may be, the shortest (it always reaches past the last tab), and what the section wants
function P.Heights()
	local s = P.Scale()
	local maxH = math.max(260, (P.View().Y - P.Top() - 12) / s)
	local minH = P.MarkTop() + P.MARK_H + 12 + #App.SECTIONS * (P.TAB_H + P.TAB_GAP) + 10
	local want = minH
	local p = App.Pages[Cfg.Page]
	if p then want = P.BodyTop + p.Scroll.AbsoluteCanvasSize.Y / s + P.FOOT + 2 end
	return math.clamp(want, math.min(minH, maxH), maxH), maxH
end
function P.MarkTop() return 30 end
function P.Fit(anim)
	local h = P.Heights()
	if P.H and math.abs(P.H - h) < 1 then return end
	P.H = h
	local size = UDim2.fromOffset(App.DRAWER + 24, h)
	if anim and P.Sheet.Visible then U.Tween(P.Sheet, 0.22, { Size = size }) else P.Sheet.Size = size end
end
-- how far from the screen edge the panel reaches (where the notifications and the guide card start)
function P.Edge()
	if not App.Visible then return 0 end
	local s = P.Scale()
	if App.Tucked then return (P.MARK_W - P.UNDER) * s end
	return ((App.Open and App.DRAWER or 0) + P.TAB_ON - P.UNDER) * s
end
function P.Place(anim)
	local s = P.Scale()
	for _, sc in ipairs(P.Scales) do sc.Scale = s end
	P.Layout()
	local top, right = P.Top(), P.Right()
	local ax = right and 1 or 0
	local sign = right and -1 or 1   -- multiplies a distance in from the screen edge
	local function move(g, pos, t)
		if anim then U.Tween(g, t or 0.34, { Position = pos }) else g.Position = pos end
	end
	-- the sheet
	P.Sheet.AnchorPoint = Vector2.new(ax, 0)
	P.H = nil
	P.Fit(false)
	local open = UDim2.new(ax, -sign * 24 * s, 0, top)
	local shut = UDim2.new(ax, -sign * (App.DRAWER + 64) * s, 0, top)
	P.Tok = (P.Tok or 0) + 1
	if App.Open then
		if anim and not P.Sheet.Visible then P.Sheet.Position = shut end
		P.Sheet.Visible = true
		move(P.Sheet, open)
	elseif anim and P.Sheet.Visible then
		local tok = P.Tok
		move(P.Sheet, shut, 0.28)
		task.delay(0.3, function() if P.Tok == tok and not App.Open then P.Sheet.Visible = false end end)
	else
		P.Sheet.Visible = false
		P.Sheet.Position = shut
	end
	-- the tabs ride on the sheet's edge, or on the screen's; tucked away they leave the screen
	local inner = ((App.Open and App.DRAWER or 0) - P.UNDER) * s
	local markTop = top + P.MarkTop() * s
	local tabsTop = markTop + (P.MARK_H + 12) * s
	P.Tabs.AnchorPoint = Vector2.new(ax, 0)
	move(P.Tabs, App.Tucked and UDim2.new(ax, -sign * (P.TAB_ON + 30) * s, 0, tabsTop) or UDim2.new(ax, sign * inner, 0, tabsTop))
	-- the bookmark: on top of the tabs, or alone at the screen edge when tucked away
	P.Mark.AnchorPoint = Vector2.new(ax, 0)
	move(P.Mark, App.Tucked and UDim2.new(ax, -sign * P.UNDER * s, 0, markTop) or UDim2.new(ax, sign * inner, 0, markTop))
	for _, f in ipairs(P.Shades.Mark) do
		f.AnchorPoint = Vector2.new(ax, 0)
		local pad = (f.Size.X.Offset - P.MARK_W) / 2
		local x = App.Tucked and -P.UNDER * s or inner
		move(f, UDim2.new(ax, sign * (x - pad * s), 0, markTop - pad * s + 5 * s))
	end
	pcall(App.PaintNav)
	P.PlaceFloats(anim)
end
-- the guide, the teaching prompt and notifications float next to the panel
function P.PlaceFloats(anim)
	local right, top = P.Right(), P.Top()
	local ax = right and 1 or 0
	local x = (P.Edge() + 12 * P.Scale()) * (right and -1 or 1)
	for _, fl in ipairs(P.Floats) do
		fl.F.AnchorPoint = Vector2.new(ax, fl.Bottom and 1 or 0)
		local pos = fl.Bottom and UDim2.new(ax, x, 1, -12) or UDim2.new(ax, x, 0, top + (fl.Y and fl.Y() or 0))
		if anim then U.Tween(fl.F, 0.34, { Position = pos }) else fl.F.Position = pos end
	end
end
function P.Float(f, bottom, y)
	table.insert(P.Floats, { F = f, Bottom = bottom, Y = y })
	return f
end
P.ViewConn = nil
function P.WatchView()
	local cam = workspace.CurrentCamera
	if not cam then return end
	if P.ViewConn then pcall(function() P.ViewConn:Disconnect() end) end
	P.ViewConn = On(cam:GetPropertyChangedSignal("ViewportSize"), function() pcall(P.Place, false) end)
end
P.WatchView()
On(workspace:GetPropertyChangedSignal("CurrentCamera"), function() pcall(P.WatchView) pcall(P.Place, false) end)

-- sections older versions had, and where they went
App.RENAMED = { Strategy = "Macro", Overview = "Home", ["Auto-replace"] = "Replace", Loadout = "Replace", Upgrades = "Queue",
	Players = "Match", About = "Settings", ["Auto join"] = "Guides" }
function App.Show(name)
	name = App.RENAMED[name] or name
	if not App.Pages[name] then name = App.SECTIONS[1][1] end
	if Cfg.Page ~= name then
		Cfg.Page = name
		if Live.Lobby then Cfg.LobbyPage = name end
		Store.Save()
	end
	for n, p in pairs(App.Pages) do p.Scroll.Visible = n == name end
	local p = App.Pages[name]
	P.Title.Text = p.Title
	P.Sub.Text = p.SubText
	P.Paint(name)
	pcall(App.PaintNav)
	P.Fit(true)
	if App.Open and App.PageUpdate[name] then U.Safe("page " .. name, App.PageUpdate[name]) end
	if App.Open and name == "Towers" then pcall(App.Sync) end
end
function App.Go(name, fromRail)
	if fromRail and App.Open and Cfg.Page == name then App.SetOpen(false) return end
	App.Show(name)
	if not App.Visible then App.SetVisible(true) end
	App.SetOpen(true)
end
function App.SetOpen(v)
	v = v and true or false
	if v and App.Tucked then
		App.Tucked = false
		Cfg.Tucked = false
	end
	if App.Open == v then P.Place(true) return end
	App.Open = v
	Cfg.PanelOpen = v
	Store.Save()
	P.Place(true)
	pcall(App.WorldRefresh)
	if v then
		if App.PageUpdate[Cfg.Page] then U.Safe("page " .. Cfg.Page, App.PageUpdate[Cfg.Page]) end
		if Cfg.Page == "Towers" then pcall(App.Sync) end
	end
end
-- tuck everything away behind the bookmark (the tabs and the sheet leave the screen), or bring it back as it was
function App.SetTucked(v)
	v = v and true or false
	if App.Tucked == v then return end
	App.Tucked = v
	Cfg.Tucked = v
	if v then
		App.WasOpen = App.Open
		App.Open = false
	else
		App.Open = App.WasOpen or false
		App.WasOpen = nil
	end
	Cfg.PanelOpen = App.Open
	Store.Save()
	App.ShowTip(P.Mark, nil)
	P.Place(true)
	pcall(App.WorldRefresh)
end
-- is this point over Eleven? (input positions may or may not count the top bar)
function App.OverEleven(pos)
	if not App.Visible then return false end
	local inset = Vector2.new(0, 0)
	pcall(function() inset = S.GuiService:GetGuiInset() end)
	local function inside(g)
		if not (g and g.Visible and g.Parent) then return false end
		local p, sz = g.AbsolutePosition, g.AbsoluteSize
		for _, q in ipairs({ pos, pos + inset }) do
			if q.X >= p.X and q.X <= p.X + sz.X and q.Y >= p.Y and q.Y <= p.Y + sz.Y then return true end
		end
		return false
	end
	if inside(P.Sheet) or inside(P.Tabs) or inside(P.Mark) then return true end
	for _, fl in ipairs(P.Floats) do if inside(fl.F) then return true end end
	for _, t in ipairs(App.ToastList or {}) do if inside(t.F) then return true end end
	return false
end

--// ----------------------------------------------------------
--// SHARED READINGS  (what several sections show)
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
	pcall(App.UpdateRail)
end
App.SwitchAfter.AutoAbility = function(v) App.Flash(v and "Auto-ability is on" or "Auto-ability is off", v and T.Good or T.Sub) pcall(App.UpdateRail) end
App.SwitchAfter.AutoSkip = function(v)
	VS.Done = {}
	App.Flash(v and "Auto skip is on" or "Auto skip is off", v and T.Good or T.Sub)
	pcall(App.UpdateRail)
end

--// ----------------------------------------------------------
--// HOME
--// ----------------------------------------------------------
if not Live.Lobby then
	local p = App.NewPage("Home", "Home", "Your match at a glance")
	local g = K.Grid(p.Scroll, 2, 80, 1)
	App.HWave, App.HCash, App.HBase, App.HTowers = K.Stat(g, "Wave", 1), K.Stat(g, "Cash", 2), K.Stat(g, "Base", 3), K.Stat(g, "Your towers", 4)
	local auto = K.Card(p.Scroll, "Automation", 2)
	App.HAuto = {}
	for i, x in ipairs({ { "AutoReplace", "Auto-replace" }, { "AutoAbility", "Auto-ability" }, { "UpgradeQueue", "Upgrade queue" }, { "AutoSkip", "Auto skip" } }) do
		local _, d = K.Option(auto, x[2], " ", x[1], i)
		App.HAuto[x[1]] = d
	end
	local act, aslot = K.Card(p.Scroll, "Recent", 3)
	K.Btn(aslot, "Clear", nil, function() table.clear(Con.Activity) Con.Rev += 1 end)
	App.HAct = K.Stack(act, 1, 3)
	local con = K.Card(p.Scroll, "Connection", 4)
	App.HCon = {
		List = K.KV(con, "Tower list", "", 1), Hook = K.KV(con, "Remote hook", "", 2),
		Format = K.KV(con, "Placement", "", 3), Game = K.KV(con, "Game data", "", 4),
	}
end
App.ACT_COLORS = { replaced = "Good", died = "Bad", sold = "Sub", upgraded = "Accent", ability = "Info", warn = "Warn", info = "Muted" }
function App.RenderActivity()
	K.Clear(App.HAct)
	if #Con.Activity == 0 then
		K.Empty(App.HAct, "Replacements, deaths, upgrades and abilities show up here.", 1)
		return
	end
	for i = 1, math.min(8, #Con.Activity) do
		local a = Con.Activity[i]
		local r = U.Frame({ Parent = App.HAct, Size = UDim2.new(1, 0, 0, 20), LayoutOrder = i })
		local col = T[App.ACT_COLORS[a.Kind] or "Muted"] or T.Muted
		U.Frame({ Parent = r, BackgroundColor3 = col, BackgroundTransparency = 0, Position = UDim2.new(0, 0, 0.5, -5), Size = UDim2.fromOffset(2, 10) })
		U.Text({ Parent = r, Text = a.Clock, Font = T.Mono, TextSize = 10, TextColor3 = T.Muted, Position = UDim2.fromOffset(8, 0), Size = UDim2.new(0, 40, 1, 0) })
		U.Text({ Parent = r, Text = a.Text, Font = T.Regular, TextSize = 12, TextColor3 = T.Text, Position = UDim2.fromOffset(50, 0), Size = UDim2.new(1, -50, 1, 0) })
	end
end
App.PageUpdate.Home = function()
	local d = App.Data
	App.HWave.Value.Text = d.Wave ~= nil and tostring(d.Wave) or "–"
	local u = Tele.WaveUsed
	App.HWave.Sub.Text = u and (u.Kind == "screen" and "from the screen" or "from game data") or "not found yet"
	App.HCash.Value.Text = d.Cash ~= nil and ("$" .. U.Short(d.Cash)) or "–"
	App.HCash.Sub.Text = AR.GameCash() and "exact" or (d.Cash ~= nil and "from the screen" or "not found yet")
	if d.Hp then
		local f = (d.Max and d.Max > 0) and d.Hp / d.Max or nil
		App.HBase.Value.Text = f and (math.floor(f * 100 + 0.5) .. "%") or U.Short(d.Hp)
		App.HBase.Sub.Text = d.Max and (U.Short(d.Hp) .. " / " .. U.Short(d.Max)) or "health"
		App.HBase.Bar.Visible = f ~= nil
		if f then App.HBase.SetBar(f, U.HealthColor(f)) end
	else
		App.HBase.Value.Text = "–"
		App.HBase.Sub.Text = "not found yet"
		App.HBase.Bar.Visible = false
	end
	local mine, hashed = App.MineCount()
	App.HTowers.Value.Text = tostring(mine)
	App.HTowers.Sub.Text = mine > 0 and (hashed .. " with a hash") or "place a tower"
	local work = App.ARWork()
	App.HAuto.AutoReplace.Text = not Cfg.AutoReplace and "Dead towers stay gone" or (#work > 0 and (U.Plural(#work, "tower") .. " in progress") or (AR.Tpl and ("Watching " .. U.Plural(mine, "tower")) or "Place one tower by hand so it learns how"))
	local any, ready, soon = App.NextAbility()
	App.HAuto.AutoAbility.Text = not Cfg.AutoAbility and "You use abilities yourself" or (not any and "None it can use on your towers" or (ready > 0 and (ready .. " ready now") or ((soon < math.huge and soon > 0) and ("Next in " .. math.ceil(soon) .. "s") or "Waiting")))
	App.HAuto.UpgradeQueue.Text = #UQ.List > 0 and (U.Plural(#UQ.List, "tower") .. " queued" .. (Cfg.UpgradeQueue and "" or ", paused")) or "Nothing queued"
	App.HAuto.AutoSkip.Text = Cfg.AutoSkip and tostring(VS.Why or "on") or "You vote yourself"
	if App.ActRev ~= Con.Rev then
		App.ActRev = Con.Rev
		App.RenderActivity()
	end
	local nC = AR.Count(D.Containers)
	local hasList = Hash.HasList()
	App.HCon.List.Text = hasList and ("live  ·  " .. Hash.Stats.Live) or (nC > 0 and "folders only" or "not found")
	App.HCon.List.TextColor3 = (hasList and Hash.Stats.Live > 0) and T.Good or (nC > 0 and T.Warn or T.Bad)
	App.HCon.Hook.Text = AR.Hooked() and "armed" or tostring(Hash.Stats.Spy)
	App.HCon.Hook.TextColor3 = AR.Hooked() and T.Good or T.Warn
	App.HCon.Format.Text = AR.Tpl and (AR.TplSaved and "remembered" or "learned") or "place one by hand"
	App.HCon.Format.TextColor3 = AR.Tpl and T.Good or T.Warn
	App.HCon.Game.Text = AR.GameMods and "connected" or "not found"
	App.HCon.Game.TextColor3 = AR.GameMods and T.Good or T.Muted
end

--// ----------------------------------------------------------
--// TOWERS  (your towers; click one for what you can do with it)
--// ----------------------------------------------------------
if not Live.Lobby then
	local p = App.NewPage("Towers", "Towers", "")
	App.PT = p
	App.TTools = K.Stack(p.Scroll, 1, 6)
	App.Search = K.Field(App.TTools, "Search name or #hash", 1)
	do
		local _, paint = App.Icon("search", App.Search, { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, -21, 0.5, 0), Size = UDim2.fromOffset(13, 13) })
		paint(T.Muted)
		App.OnIcons(function()
			local pad = App.Search:FindFirstChildOfClass("UIPadding")
			if pad then pad.PaddingLeft = UDim.new(0, 33) end
		end)
	end
	App.Search:GetPropertyChangedSignal("Text"):Connect(function()
		App.Query = string.lower(App.Search.Text)
		Reg.Dirty = true
	end)
	App.SetSort = K.Choice(App.TTools, { "Hash", "Name", "Level", "Stats" }, Cfg.Sort, function(v) Cfg.Sort = v Store.Save() Reg.Dirty = true end, 2)
	App.Rows.List = K.Stack(p.Scroll, 2, 8)
	App.TEmpty = K.Empty(p.Scroll, "", 3)
	App.TDetail = K.Stack(p.Scroll, 4, 8)
	App.TDetail.Visible = false
end
function App.NewRow()
	local r = {}
	r.Btn = U.Text({ Class = "TextButton", Text = "", BackgroundColor3 = T.Tile, BackgroundTransparency = 0, Size = UDim2.new(1, 0, 0, 56) })
	U.Corner(14).Parent = r.Btn
	U.Stroke(0.945).Parent = r.Btn
	-- a ring in the tower's hash colour around its picture
	r.Edge = U.Frame({ Parent = r.Btn, BackgroundColor3 = T.Muted, BackgroundTransparency = 0.55, Position = UDim2.fromOffset(9, 9), Size = UDim2.fromOffset(38, 38) })
	U.Corner(13).Parent = r.Edge
	r.Icon = U.Frame({ Parent = r.Btn, Position = UDim2.fromOffset(11, 11), Size = UDim2.fromOffset(34, 34) })
	r.Name = U.Text({ Parent = r.Btn, Text = "", Font = T.Bold, TextSize = 13, TextColor3 = T.Text, Position = UDim2.fromOffset(56, 10), Size = UDim2.new(1, -150, 0, 17) })
	r.Sub = U.Text({ Parent = r.Btn, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Muted, Position = UDim2.fromOffset(56, 28), Size = UDim2.new(1, -150, 0, 14) })
	r.Lv = U.Text({ Parent = r.Btn, Text = "", Font = T.Bold, TextSize = 11, TextColor3 = T.Text, TextXAlignment = TX_CENTER, BackgroundColor3 = T.White, BackgroundTransparency = 0.92,
		AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 9), Size = UDim2.fromOffset(0, 20), AutomaticSize = AUTO_X, TextTruncate = NO_CUT })
	U.Corner(ROUND).Parent = r.Lv
	U.Pad(0, 9, 0, 9).Parent = r.Lv
	r.SetHp, r.Hp = K.Bar(r.Btn, { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 36), Size = UDim2.fromOffset(60, 4) })
	r.Btn.MouseEnter:Connect(function()
		App.Hover = r.Model
		r.Btn.BackgroundColor3 = T.Raised
		Reg.Dirty = true
	end)
	r.Btn.MouseLeave:Connect(function()
		if App.Hover == r.Model then App.Hover = nil end
		r.Btn.BackgroundColor3 = T.Tile
		Reg.Dirty = true
	end)
	r.Btn.MouseButton1Click:Connect(function() if r.Model then App.Inspect(r.Model) end end)
	return r
end
function App.FillRow(r, e, i)
	r.Model, r.Entry = e.M, e
	r.Btn.LayoutOrder = i
	r.Edge.BackgroundColor3 = e.Color or T.Muted
	if r.IconName ~= e.Name then
		r.IconName = e.Name
		K.Clear(r.Icon)
		App.TowerIcon(r.Icon, e.Name, 34)
	end
	r.Name.Text = e.Name
	r.Sub.Text = (e.Hash ~= nil and ("#" .. tostring(e.Hash)) or "no hash") .. "  ·  " .. AB.StatText(e.Obj)
	r.Lv.Text = App.LevelText(e.Level)
	local okH, hp, max = pcall(Hash.Health, e.Obj, e.M)
	if okH and hp and max and max > 0 then
		local f = math.clamp(hp / max, 0, 1)
		r.Hp.Visible = true
		r.SetHp(f, U.HealthColor(f))
	else
		r.Hp.Visible = false
	end
end
-- one tower: what it is, buying its next levels, its abilities, the upgrade queue, auto-replace and the camera
function App.Inspect(m)
	if not m or not m.Parent or not App.PT then return end
	App.Sel, App.Hover = m, nil
	local e = App.FindEntry(m) or Reg.Entry(m, "picked", Hash.Snap[m])
	App.SelEntry = e
	App.SelHash = e.Hash
	App.SelPos = D.Pivot(m)
	App.SelSig = nil
	App.TTools.Visible, App.Rows.List.Visible, App.TEmpty.Visible = false, false, false
	App.TDetail.Visible = true
	App.Go("Towers")
	App.RenderInspector(e)
	pcall(function() App.PT.Scroll.CanvasPosition = Vector2.new(0, 0) end)
	Reg.Dirty = true
end
function App.CloseInspector()
	App.Sel, App.SelEntry, App.SelSig = nil, nil, nil
	if App.PT then
		App.TDetail.Visible = false
		App.TTools.Visible, App.Rows.List.Visible = true, true
	end
	App.Unfocus()
	Reg.Dirty = true
	pcall(App.Sync)
end
function App.RenderInspector(e)
	local sig = table.concat({ tostring(e.Hash), e.Name, tostring(e.Level), tostring(e.Mine), e.Src, tostring(e.Blocked), tostring(App.InspDetails), tostring(#AB.List(e.Obj)), tostring(App.Focused == e.M) }, "|")
	if sig == App.SelSig then return end
	App.SelSig = sig
	local m = e.M
	local box = App.TDetail
	K.Clear(box)
	App.IU, App.IAb, App.InspQStatus = {}, {}, nil
	K.Btn(box, "‹  All towers", nil, function() App.CloseInspector() end, nil, 0)
	-- who it is
	local head = U.Frame({ Parent = box, Size = UDim2.new(1, 0, 0, 48), LayoutOrder = 1 })
	App.TowerIcon(head, e.Name, 46, { Position = UDim2.fromOffset(0, 1) })
	U.Frame({ Parent = head, BackgroundColor3 = e.Color or T.Muted, BackgroundTransparency = 0, Position = UDim2.fromOffset(0, 46), Size = UDim2.fromOffset(46, 2) })
	U.Text({ Parent = head, Text = e.Name, Font = T.Black, TextSize = 17, TextColor3 = T.Text, Position = UDim2.fromOffset(56, 2), Size = UDim2.new(1, -56, 0, 22) })
	U.Text({ Parent = head, RichText = true, Font = T.Mono, TextSize = 11, TextColor3 = T.Sub, Position = UDim2.fromOffset(56, 26), Size = UDim2.new(1, -56, 0, 16),
		Text = '<font color="' .. T.Hex(e.Color or T.Muted) .. '">' .. (e.Hash ~= nil and ("#" .. U.Esc(tostring(e.Hash))) or "no hash") .. "</font>  ·  " .. U.Esc(App.LevelText(e.Level)) .. "  ·  " .. (e.Mine and "yours" or U.Esc(e.Owner and e.Owner.Name or "not yours")) })
	local lv = AR.ParseLevel(e.Level)
	-- buy the next level now
	if e.Mine and e.Hash ~= nil and lv then
		local up = K.Card(box, "Upgrade now", 2)
		for p = 1, #lv do
			local _, slot, t = K.Row(up, "Path " .. p, nil, p, 120)
			local b = K.Btn(slot, "", nil, function() App.CardUpgrade(e.Hash, p) end, 116)
			App.IU[p] = { L = t, B = b }
		end
	end
	-- its abilities
	local abs = AB.List(e.Obj)
	if e.Mine and #abs > 0 then
		local ac = K.Card(box, "Abilities", 3)
		for i, a in ipairs(abs) do
			local _, slot, _, d = K.Row(ac, a.Name, "", i, 110)
			local b = K.Btn(slot, "", nil, function() App.CardAbility(a) end, 106)
			table.insert(App.IAb, { A = a, B = b, D = d })
		end
	end
	-- the upgrade queue: pick the levels you want, Eleven buys them as soon as you can afford them
	if e.Mine and e.Hash ~= nil and lv then
		local qp = K.Card(box, "Queue levels", 4)
		local q = UQ.Find(e.Hash)
		if not (App.QFor ~= nil and Hash.Same(App.QFor, e.Hash)) then
			App.QFor = e.Hash
			App.QTarget = q and table.clone(q.Target) or nil
		end
		local target = App.QTarget or {}
		for p = 1, #lv do target[p] = math.max(target[p] or (q and q.Target[p]) or lv[p], lv[p]) end
		App.QTarget = target
		for p = 1, #lv do
			local _, slot = K.Row(qp, "Path " .. p .. "   " .. lv[p] .. "  →", nil, p, 110)
			local val
			local function show() val.Text = tostring(target[p]) val.TextColor3 = target[p] > lv[p] and T.AccentHi or T.Text end
			K.Btn(slot, "-", nil, function() target[p] = math.max(lv[p], target[p] - 1) show() end, 26, 1)
			val = U.Text({ Parent = slot, Text = "", Font = T.Mono, TextSize = 14, TextXAlignment = TX_CENTER, Size = UDim2.fromOffset(28, 26), LayoutOrder = 2 })
			K.Btn(slot, "+", nil, function() target[p] = math.min(lv[p] + 10, target[p] + 1) show() end, 26, 3)
			show()
		end
		local acts = K.Flow(qp, 10)
		K.Btn(acts, q and "Update" or "Add to queue", "solid", function()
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
			K.Btn(acts, "Remove", "danger", function()
				UQ.Remove(e.Hash)
				App.QTarget = nil
				App.Flash("Took " .. e.Name .. " #" .. tostring(e.Hash) .. " off the upgrade queue", T.Sub)
				App.SelSig = nil
				if App.SelEntry then App.RenderInspector(App.SelEntry) end
			end, nil, 2)
		end
		App.InspQStatus = K.Para(qp, "", T.Sub, 11)
	end
	-- auto-replace, for every tower of this type
	if e.Mine then
		local ar = K.Card(box, "Auto-replace", 5)
		local _, slot, _, d = K.Row(ar, "Replace " .. e.Name .. " when it dies", "", 1, 56)
		App.IARNote = d
		K.Check(slot, AR.Allowed(e.Name), function(v)
			AR.SetAllowed(e.Name, v)
			App.Flash(e.Name .. (v and " will be auto-replaced" or " won't be auto-replaced"), v and T.Good or T.Sub)
		end)
	end
	-- live numbers
	local st = K.Card(box, "Live", 6)
	App.InspDmg = K.KV(st, "Damage dealt", "", 1)
	App.InspCash = K.KV(st, "Cash earned", "", 2)
	App.InspHeal = K.KV(st, "Healing done", "", 3)
	App.InspHp = K.KV(st, "Health", "", 4)
	-- what you can do with it
	local acts = K.Flow(box, 7)
	K.Btn(acts, App.Focused == m and "Camera back" or "Camera on it", "solid", function()
		if App.Focused and App.Focused == App.Sel then App.Unfocus() else App.Focus(App.Sel) end
		App.SelSig = nil
	end, nil, 1)
	K.Btn(acts, "Copy hash", nil, function()
		if App.SelEntry and App.SelEntry.Hash ~= nil then U.Copy(tostring(App.SelEntry.Hash)) else App.Flash("This tower has no hash yet", T.Warn) end
	end, nil, 2)
	K.Btn(acts, "Track folder", nil, function() App.TrackFolder(App.Sel) end, nil, 3)
	K.Btn(acts, App.InspDetails and "Hide details" or "Details", nil, function()
		App.InspDetails = not App.InspDetails
		App.SelSig = nil
		if App.SelEntry then App.RenderInspector(App.SelEntry) end
	end, nil, 4)
	if App.InspDetails then
		local info = K.Card(box, "Details", 8)
		K.KV(info, "Found by", U.Esc(e.Src), 1)
		K.KV(info, "Folder", U.Esc(m.Parent and m.Parent.Name or "–"), 2)
		local n = 2
		for k, v in pairs(m:GetAttributes()) do
			n += 1
			K.KV(info, U.Esc(k), U.Esc(U.Fmt(v)), n, Hash.KeyLike(k) and T.AccentHi or nil)
		end
		for _, c in ipairs(m:GetChildren()) do
			if c:IsA("ValueBase") then
				n += 1
				local ok, v = pcall(function() return c.Value end)
				K.KV(info, U.Esc(c.Name), U.Esc(ok and U.Fmt(v) or "?"), n, Hash.KeyLike(c.Name) and T.AccentHi or nil)
			end
		end
		if e.Obj then
			local og = K.Card(box, "Client object", 9)
			local c = 0
			for k, v in next, e.Obj do
				c += 1
				if c > 24 then K.KV(og, "…", "", c) break end
				K.KV(og, U.Esc(tostring(k)), U.Esc(U.Fmt(v)), c)
			end
		end
		U.Text({ Parent = box, Text = m:GetFullName(), Font = T.Mono, TextSize = 10, TextColor3 = T.Muted, TextWrapped = true, AutomaticSize = AUTO_Y, Size = UDim2.new(1, 0, 0, 12), LayoutOrder = 10 })
	end
	App.UpdateInspStats(e)
end
function App.UpdateInspStats(e)
	if not (e and App.InspDmg and App.InspDmg.Parent) then return end
	local cash = App.Data and App.Data.Cash
	local lv = AR.ParseLevel(e.Level) or {}
	for p, u in pairs(App.IU or {}) do
		local cost = AR.UpCost(e.Obj, e.Name, p)
		local cur = lv[p] or 0
		if App.UpBusy then
			u.L.Text = "Path " .. p .. "   " .. cur
			u.B.Text = "Buying…"
		elseif not cost then
			u.L.Text = "Path " .. p .. "   " .. cur .. "  ·  max"
			u.B.Text = "–"
		else
			u.L.Text = "Path " .. p .. "   " .. cur .. "  →  " .. (cur + 1)
			local can = cash == nil or cash >= cost
			u.B.Text = (can and "Buy  $" or "$") .. U.Short(cost)
			u.B.TextColor3 = can and T.Good or T.Muted
		end
	end
	for _, x in ipairs(App.IAb or {}) do
		local a = x.A
		if not a.Auto then
			x.B.Text, x.D.Text = "–", "aimed: use it in the game"
		elseif AB.Ready(a.Ab) then
			x.B.Text, x.D.Text = "Use", "ready"
			x.B.TextColor3 = T.Good
		else
			local cd = AB.Cooldown(a.Ab)
			x.B.Text, x.D.Text = cd > 0 and (math.ceil(cd) .. "s") or "–", cd > 0 and "cooling down" or "not usable right now"
			x.B.TextColor3 = T.Muted
		end
		x.D.Visible = true
	end
	if App.InspQStatus and App.InspQStatus.Parent then
		local q, i = UQ.Find(e.Hash)
		App.InspQStatus.Text = q and string.format("Number %d in the queue, to %s  ·  %s%s", i, UQ.Text(q.Target), q.Why or "waiting", Cfg.UpgradeQueue and "" or " (queue is paused)")
			or "Pick the levels you want. Eleven buys them as soon as you can afford them."
	end
	if App.IARNote and App.IARNote.Parent then
		App.IARNote.Text = Cfg.AutoReplace and "Every " .. e.Name .. " you place" or "Auto-replace itself is off (Replace section)"
		App.IARNote.Visible = true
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
end
-- buy one level now (the remote hook skips Eleven's own calls, so the upgrade is noted here for re-upgrading and macros)
function App.CardUpgrade(h, path)
	if App.UpBusy then return end
	local cur = AR.FindByHash(h)
	if not cur then return end
	local can, why = AR.UpCheck(cur.Obj, cur.Name, path)
	if can == false then App.Flash(cur.Name .. ": " .. tostring(why), T.Warn) return end
	App.UpBusy = true
	local before = cur.Level
	pcall(App.UpdateInspStats, cur)
	task.spawn(function()
		local okU, err = pcall(AR.Upgrade, h, path, "card")
		if not okU then Con.Log("WARN", "upgrade now: " .. tostring(err)) end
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
		App.UpBusy = false
		if App.SelEntry then pcall(App.UpdateInspStats, App.SelEntry) end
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
App.PageUpdate.Towers = function()
	if App.SelEntry then pcall(App.UpdateInspStats, App.SelEntry) end
end

--// ----------------------------------------------------------
--// REPLACE  (auto-replace and the towers it may place)
--// ----------------------------------------------------------
if not Live.Lobby then
	local p = App.NewPage("Replace", "Replace", "Puts your towers back when they die")
	local hero = K.Card(p.Scroll, "Auto-replace", 1)
	K.Option(hero, "Replace towers that die", "Same tower, same spot, the moment the game allows it.", "AutoReplace", 1)
	K.Option(hero, "Re-upgrade to its old level", "Follows the path you took. Waits for cash as long as it takes.", "ReUpgrade", 2)
	K.Option(hero, "Replace towers I sell", "Off: a tower you sell stays gone.", "ReplaceSold", 3)
	local g = K.Grid(hero, 4, 54, 4)
	App.ARStat = {}
	for i, k in ipairs({ "Replaced", "Upgrades", "Died", "Sold" }) do
		local c = U.Frame({ Parent = g, BackgroundColor3 = T.White, BackgroundTransparency = 0.955, LayoutOrder = i })
		U.Corner(16).Parent = c
		App.ARStat[k] = U.Text({ Parent = c, Text = "0", Font = T.Black, TextSize = 18, TextColor3 = T.Text, TextXAlignment = TX_CENTER, Position = UDim2.fromOffset(0, 9), Size = UDim2.new(1, 0, 0, 22) })
		U.Text({ Parent = c, Text = k == "Upgrades" and "Re-ups" or k, Font = T.Font, TextSize = 10, TextColor3 = T.Muted, TextXAlignment = TX_CENTER, Position = UDim2.fromOffset(0, 32), Size = UDim2.new(1, 0, 0, 12), TextTruncate = NO_CUT })
	end
	local wait, wslot = K.Card(p.Scroll, "Waiting", 2)
	K.Btn(wslot, "Retry", nil, function()
		for _, q in ipairs(AR.Queue) do q.Next = 0 end
		App.Flash(#AR.Queue > 0 and ("Retrying " .. U.Plural(#AR.Queue, "waiting tower")) or "Nothing is waiting", T.Sub)
	end)
	K.Btn(wslot, "Clear", "danger", function()
		local n = #AR.Queue
		for _, q in ipairs(AR.Queue) do q.Cancelled = true end
		AR.Queue = {}
		App.Flash(n > 0 and ("Cleared " .. U.Plural(n, "waiting tower")) or "Nothing is waiting", T.Sub)
	end)
	App.ARList = K.Stack(wait, 1, 3)
	local lo, lslot = K.Card(p.Scroll, "Loadout", 3)
	K.Btn(lslot, "All on", nil, function() for _, n in ipairs(AR.Loadout) do AR.SetAllowed(n, true) end App.RenderLoadout() end)
	K.Btn(lslot, "All off", nil, function() for _, n in ipairs(AR.Loadout) do AR.SetAllowed(n, false) end App.RenderLoadout() end)
	K.Btn(lslot, "Refresh", "solid", function()
		AR.LoadoutSig, AR.MemAt = nil, nil
		task.spawn(function()
			AR.ScanLoadout()
			App.Flash(#AR.Loadout > 0 and ("Loadout: " .. U.Plural(#AR.Loadout, "tower")) or "Couldn't find your loadout - add towers by name", #AR.Loadout > 0 and T.Good or T.Warn)
		end)
	end)
	App.LoadoutFrom = K.KV(lo, "Found from", "", 1)
	K.FieldBtn(lo, "Missing one? Type its name", "Add", function(field)
		local name = string.gsub(field.Text, "^%s*(.-)%s*$", "%1")
		if name == "" then return end
		field.Text = ""
		for _, n in ipairs(Cfg.LoadoutExtra) do if AR.Key(n) == AR.Key(name) then return end end
		table.insert(Cfg.LoadoutExtra, name)
		Store.Save()
		AR.LoadoutSig = nil
		task.spawn(AR.ScanLoadout)
		App.Flash("Added " .. name .. " to your loadout", T.Good)
	end, 2, nil)
	App.LoadoutList = K.Stack(lo, 3, 3)
	local setup = K.Card(p.Scroll, "Setup", 4)
	App.ARFormat = K.KV(setup, "Placement format", "", 1)
	App.ARSell = K.KV(setup, "Sell detection", "", 2)
	App.ARGame = K.KV(setup, "Game checks", "", 3)
end
function App.RenderLoadout()
	if not App.LoadoutList then return end
	K.Clear(App.LoadoutList)
	if #AR.Loadout == 0 then
		K.Empty(App.LoadoutList, "No towers yet. Press Refresh in a match, or add them by name.", 1)
		return
	end
	local counts = {}
	for _, e in ipairs(Reg.List) do if e.Mine and e.Name then counts[AR.Key(e.Name)] = (counts[AR.Key(e.Name)] or 0) + 1 end end
	for i, name in ipairs(AR.Loadout) do
		local placed = counts[AR.Key(name)] or 0
		local custom = false
		for _, n in ipairs(Cfg.LoadoutExtra) do if AR.Key(n) == AR.Key(name) then custom = true end end
		local it = K.Item(App.LoadoutList, i)
		local _, _, _, slot = K.ItemHead(it, name, name, (placed > 0 and (placed .. " placed") or "none placed") .. (custom and "  ·  added by you" or ""), 1, custom and 84 or 56)
		if custom then
			K.Btn(slot, "×", nil, function()
				for j = #Cfg.LoadoutExtra, 1, -1 do if AR.Key(Cfg.LoadoutExtra[j]) == AR.Key(name) then table.remove(Cfg.LoadoutExtra, j) end end
				Store.Save()
				AR.LoadoutSig = nil
				task.spawn(AR.ScanLoadout)
			end, 24, 1)
		end
		local set, b = K.Check(slot, AR.Allowed(name), function(v)
			AR.SetAllowed(name, v)
			App.Flash(name .. (v and " will be auto-replaced" or " won't be auto-replaced"), v and T.Good or T.Sub)
		end)
		b.LayoutOrder = 2
	end
end
App.PageUpdate.Replace = function()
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
		K.Clear(App.ARList)
		if #work == 0 then K.Empty(App.ARList, Cfg.AutoReplace and "All your towers are standing." or "Auto-replace is off.", 1) end
		for i, w in ipairs(work) do
			local it = K.Item(App.ARList, i)
			local _, _, _, slot = K.ItemHead(it, w.Name, w.Name, w.Why, 1, 80)
			K.Tag(slot, w.Busy and (w.Up and "UPGRADING" or "PLACING") or "WAITING", w.Busy and T.Accent or T.Warn)
		end
	end
	App.LoadoutFrom.Text = AR.LoadoutBusy and "scanning..." or U.Esc(tostring(AR.LoadoutFrom))
	local counts = {}
	for _, e in ipairs(Reg.List) do if e.Mine and e.Name then counts[AR.Key(e.Name)] = (counts[AR.Key(e.Name)] or 0) + 1 end end
	local lparts = {}
	for _, n in ipairs(AR.Loadout) do table.insert(lparts, n .. "=" .. tostring(counts[AR.Key(n)] or 0)) end
	local lsig = table.concat(lparts, ",")
	if lsig ~= App.LoadoutCountSig then
		App.LoadoutCountSig = lsig
		App.RenderLoadout()
	end
	App.ARFormat.Text = AR.Tpl and (AR.TplSaved and "remembered" or "learned") or "place one by hand"
	App.ARFormat.TextColor3 = AR.Tpl and T.Good or T.Warn
	App.ARSell.Text = AR.Hooked() and "watching sells" or "low health only"
	App.ARSell.TextColor3 = AR.Hooked() and T.Good or T.Warn
	App.ARGame.Text = AR.GameMods and "the game's own" or "guessing"
	App.ARGame.TextColor3 = AR.GameMods and T.Good or T.Muted
end

--// ----------------------------------------------------------
--// ABILITIES
--// ----------------------------------------------------------
if not Live.Lobby then
	local p = App.NewPage("Abilities", "Abilities", "Used the moment they're ready, aimed ones too")
	local hero = K.Card(p.Scroll, "Auto-ability", 1)
	K.Option(hero, "Use abilities automatically", "As soon as each is off cooldown and you can afford it.", "AutoAbility", 1)
	K.Option(hero, "Chain the same ability", "Towers with the same ability take turns, so the effect never drops.", "ChainAbilities", 2)
	App.ABCount = K.Para(hero, "", T.Muted, 3)
	local list = K.Card(p.Scroll, "Your towers' abilities", 2)
	App.ABList = K.Stack(list, 1, 4)
	App.ABRows = {}
end
function App.RenderAbilities(groups)
	K.Clear(App.ABList)
	App.ABRows = {}
	if #groups == 0 then
		K.Empty(App.ABList, "None of your towers have an ability right now.", 1)
		return
	end
	for i, g in ipairs(groups) do
		local aimable = g.Aim and g.Aim ~= "manual"
		local taught = aimable and AA.Tpl(g.Key) ~= nil
		local teaching = aimable and AA.Teaching and AA.Teaching.Key == g.Key
		local key = g.Key
		local it = K.Item(App.ABList, i)
		local _, _, sub, slot = K.ItemHead(it, g.Tower, g.Name, "", 1, 120)
		local tag = K.Tag(slot, "", T.Sub, 1)
		if g.Auto or (taught and not teaching) then
			local set, b = K.Check(slot, AB.Allowed(key), function(v)
				AB.SetAllowed(key, v)
				App.Flash(g.Name .. (v and " will be used automatically" or " won't be used automatically"), v and T.Good or T.Sub)
			end)
			b.LayoutOrder = 2
		end
		if aimable then
			local acts = K.Flow(it, 2)
			if teaching then
				K.Btn(acts, "Cancel", "danger", function()
					AA.StopTeach("cancelled")
					App.AimTaught(false, "Stopped teaching " .. g.Name .. ".")
				end, nil, 1)
			else
				K.Btn(acts, taught and "Teach again" or "Teach", taught and nil or "solid", function() App.AimTeach(g) end, nil, 1)
			end
			if taught and not teaching then
				local labels, byLabel = {}, {}
				for _, m in ipairs(AA.MODES[g.Aim] or {}) do
					table.insert(labels, m[2])
					byLabel[m[2]] = m[1]
				end
				K.Text(it, "Aim at", 11, T.Sub, T.Bold, 3, { Size = UDim2.new(1, 0, 0, 14) })
				K.Choice(it, labels, AA.ModeLabel(g.Aim, AA.ModeOf(key, g.Aim)), function(v)
					AA.SetMode(key, byLabel[v])
					App.Flash(g.Name .. " aims at: " .. v, T.Accent)
				end, 4)
			end
		end
		table.insert(App.ABRows, { Sub = sub, Tag = tag, Key = key })
	end
end
-- start teaching an aimed ability: the drawer gets out of the way while you aim
function App.AimTeach(g)
	local ok, why = AA.Teach(g)
	if not ok then App.Flash(tostring(why), T.Warn) return end
	if not Hash.InstallSpy() then Con.Log("INFO", "no remote hook: teaching " .. g.Name .. " will learn the spot you click") end
	App.ABSig = nil
	if App.Open then App.AimClosed = true App.SetOpen(false) end
	pcall(App.UpdatePrompt)
	App.Flash("Teaching " .. g.Name .. ": use it now on any " .. g.Tower .. " and aim it where you normally would.", T.Accent)
end
-- teaching ended (learned, or not): say so and bring the drawer back
function App.AimTaught(ok, msg)
	App.ABSig = nil
	if msg then App.Flash(msg, ok and T.Good or T.Warn) end
	if App.AimClosed then
		App.AimClosed = nil
		pcall(App.Go, "Abilities")
	end
	pcall(App.UpdatePrompt)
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
		local g = byKey[x.Key]
		if g then
			local gap = (g.Auto or g.Aim) and AB.ChainGap(g)
			local txt = g.Tower .. "  ·  " .. U.Plural(#g.Items, "tower")
			if g.Aim == "manual" then
				txt ..= "  ·  moves the tower: yours to use"
			elseif g.Aim and AA.Teaching and AA.Teaching.Key == g.Key then
				txt ..= "  ·  use it now and aim it"
			elseif g.Aim and not AA.Tpl(g.Key) then
				txt ..= "  ·  aimed " .. (g.Aim == "path" and "at the path" or (g.Aim == "ground" and "at the ground" or ("at " .. (g.Aim == "enemy" and "an enemy" or "a tower"))))
			elseif g.Aim and AA.Broken[g.Key] then
				txt ..= "  ·  stopped: " .. AA.Broken[g.Key]
			elseif g.Aim and Cfg.AutoAbility and AA.Why[g.Key] then
				txt ..= "  ·  " .. AA.Why[g.Key]
			elseif gap then
				txt ..= (AB.FullCd[g.Key] or 0) > 0 and ("  ·  one every " .. math.ceil(gap) .. "s") or "  ·  chained"
			end
			if g.Aim and AA.Tpl(g.Key) and AA.Tpl(g.Key).Click and not AA.Broken[g.Key] then txt ..= "  ·  clicks for you" end
			x.Sub.Text = U.Esc(txt)
			local st, col = App.AbilityState(g)
			K.SetTag(x.Tag, st, col)
		end
	end
	local any, ready, soon = App.NextAbility()
	local nextTxt = (any and soon < math.huge and soon > 0 and ready == 0) and ("  ·  next in " .. math.ceil(soon) .. "s") or (ready > 0 and ("  ·  " .. ready .. " ready now") or "")
	App.ABCount.Text = AB.Used .. " used this session" .. (AA.Shots > 0 and (", " .. AA.Shots .. " aimed") or "") .. (Cfg.AutoAbility and nextTxt or "")
end

--// ----------------------------------------------------------
--// QUEUE  (upgrades bought as soon as you can afford them)
--// ----------------------------------------------------------
if not Live.Lobby then
	local p = App.NewPage("Queue", "Upgrade queue", "Bought as soon as you can afford them")
	local hero = K.Card(p.Scroll, "Queue", 1)
	K.Option(hero, "Buy queued upgrades", "Top first, one level at a time. Replacing dead towers goes first.", "UpgradeQueue", 1)
	App.UQCount = K.Para(hero, "", T.Muted, 2)
	local list, slot = K.Card(p.Scroll, "Towers", 2)
	K.Btn(slot, "Clear", "danger", function()
		if #UQ.List == 0 then return end
		local n = #UQ.List
		UQ.List = {}
		App.QTarget = nil
		App.SelSig = nil
		App.Flash("Cleared the upgrade queue (" .. U.Plural(n, "tower") .. ")", T.Sub)
	end)
	App.UQList = K.Stack(list, 1, 4)
	App.UQRows = {}
	K.Para(p.Scroll, "To add one, open it in Towers and pick its levels under Queue levels. A tower that's sold or dies leaves the queue.", T.Muted, 3)
end
App.PageUpdate.Queue = function()
	local keys = {}
	for _, q in ipairs(UQ.List) do table.insert(keys, tostring(q.Hash)) end
	local sig = table.concat(keys, "|")
	if sig ~= App.UQSig then
		App.UQSig = sig
		K.Clear(App.UQList)
		App.UQRows = {}
		if #UQ.List == 0 then K.Empty(App.UQList, "Nothing queued.", 1) end
		for i, q in ipairs(UQ.List) do
			local it = K.Item(App.UQList, i)
			local _, _, sub = K.ItemHead(it, q.Name, i .. ".  " .. q.Name .. "  #" .. tostring(q.Hash), "", 1, 0)
			local acts = K.Flow(it, 2)
			local h = q.Hash
			local function moveBy(d)
				local _, at = UQ.Find(h)
				if at then UQ.Move(at, d) end
				App.UQSig = nil
				pcall(App.PageUpdate.Queue)
			end
			if i > 1 then K.Btn(acts, "Up", nil, function() moveBy(-1) end, nil, 1) end
			if i < #UQ.List then K.Btn(acts, "Down", nil, function() moveBy(1) end, nil, 2) end
			K.Btn(acts, "Open", nil, function() local cur = AR.FindByHash(h) if cur then App.Inspect(cur.M) end end, nil, 3)
			K.Btn(acts, "Remove", "danger", function()
				UQ.Remove(h)
				App.SelSig = nil
				App.UQSig = nil
				pcall(App.PageUpdate.Queue)
			end, nil, 4)
			table.insert(App.UQRows, { Sub = sub, Q = q })
		end
	end
	for _, x in ipairs(App.UQRows) do
		local q = x.Q
		local cur = AR.FindByHash(q.Hash)
		x.Sub.Text = U.Esc(string.format("%s  →  %s  ·  %s", cur and App.LevelText(cur.Level) or "?", UQ.Text(q.Target), Cfg.UpgradeQueue and (q.Why or "waiting") or "paused"))
	end
	App.UQCount.Text = U.Plural(UQ.Bought, "level") .. " bought from the queue this match" .. (Cfg.UpgradeQueue and "" or "  ·  paused")
end

--// ----------------------------------------------------------
--// MACRO  (record a match; it becomes a guide you play yourself)
--// ----------------------------------------------------------
do
	local p = App.NewPage("Macro", "Macro", "Record a match, follow it as a guide")
	App.PSR = p
	local hero = K.Card(p.Scroll, "Recorder", 1)
	local top = U.Frame({ Parent = hero, Size = UDim2.new(1, 0, 0, 36), LayoutOrder = 1 })
	App.SRDot = U.Frame({ Parent = top, BackgroundColor3 = T.Muted, BackgroundTransparency = 0, Position = UDim2.fromOffset(0, 4), Size = UDim2.fromOffset(8, 8) })
	U.Corner(UDim.new(1, 0)).Parent = App.SRDot
	App.SRTitle = U.Text({ Parent = top, Text = "Not recording", Font = T.Bold, TextSize = 13, TextColor3 = T.Text, Position = UDim2.fromOffset(16, 0), Size = UDim2.new(1, -16, 0, 17) })
	App.SRSub = U.Text({ Parent = top, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Sub, Position = UDim2.fromOffset(16, 18), Size = UDim2.new(1, -16, 0, 14) })
	local acts = U.Frame({ Parent = hero, Size = UDim2.new(1, 0, 0, 26), LayoutOrder = 2 })
	App.SRName = K.Field(acts, "Name (optional)")
	App.SRName.Size = UDim2.new(1, -96, 0, 26)
	App.SRRec = K.Btn(acts, "Record", "solid", function()
		if Live.Lobby then App.Flash("Join a match first: recording happens in a match", T.Warn) return end
		if not AR.Hooked() then App.Flash("Recording needs the remote hook, and this executor doesn't have one", T.Warn) return end
		local have = SR.Start()
		App.Flash(have and have > 0 and ("Recording. Your " .. U.Plural(have, "tower") .. " already placed are the first steps.") or "Recording. Place, upgrade and sell as usual.", T.Bad)
		pcall(App.PageUpdate.Macro)
	end, 88)
	App.SRStop = K.Btn(acts, "Stop", "danger", function()
		local rec = SR.Stop(App.SRName.Text)
		App.SRName.Text = ""
		App.SRSavedSig = nil
		local g
		if rec then
			local okG, gg = pcall(GD.ForMacro, rec)
			if okG then g = gg else Con.Log("WARN", "recording to guide: " .. tostring(gg)) end
		end
		App.GDSig = nil
		if g then
			App.Flash("Saved as the guide " .. g.Name .. " (" .. U.Plural(#g.Steps, "step") .. "). Follow it from Guides.", T.Good)
		else
			App.Flash(rec and ("Saved " .. rec.Name .. " (" .. U.Plural(#rec.Steps, "step") .. ")") or "Nothing was recorded", rec and T.Good or T.Sub)
		end
		pcall(App.PageUpdate.Macro)
	end, 88)
	for _, b in ipairs({ App.SRRec, App.SRStop }) do
		b.AnchorPoint = Vector2.new(1, 0)
		b.Position = UDim2.fromScale(1, 0)
	end
	App.SRStop.Visible = false
	K.Para(hero, "Every place, upgrade and sell is saved with its wave and cash. Stop turns it into a guide. Towers auto-replace puts back aren't recorded; queued upgrades are.", T.Muted, 3)
	K.Option(hero, "Record every match", "Each match records by itself and saves when you leave.", "RecordAll", 4, function(v)
		if v then
			App.Flash(Live.Lobby and "Your next matches will be recorded" or "Recording this match and every match after it", T.Good)
		else
			App.Flash(SR.Recording and "Record every match is off. This match keeps recording until you press Stop." or "Record every match is off", T.Sub)
		end
	end)
	K.Label(hero, "Keep the last", 5)
	local KEEP = { "10", "25", "50" }
	local curK = tostring(Cfg.RecordKeep)
	if not table.find(KEEP, curK) then curK = "25" end
	K.Choice(hero, KEEP, curK, function(v)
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
	end, 6)
	if not Live.Lobby then
		K.Label(hero, "This map", 7)
		App.SRMapBox = K.Field(hero, "Type the map's name, press Enter", 8)
		App.SRMapWhy = K.Para(hero, "", T.Muted, 9)
		App.SRMapBox.FocusLost:Connect(function(enter)
			if not enter then App.SRMapBox.Text = "" App.SRMapShown = nil return end
			local name, kept = SR.NameMap(App.SRMapBox.Text)
			App.SRMapShown = nil
			if name then
				App.SRSavedSig = nil
				App.Flash(kept and ("This map is " .. name .. ". Eleven will know it next time too.") or ("This map is " .. name .. " for this match"), T.Good)
			else
				App.Flash("Map name cleared. Eleven looks for it by itself again.", T.Sub)
			end
			pcall(App.PageUpdate.Macro)
		end)
	end
	local cur = K.Card(p.Scroll, "This recording", 2)
	App.SRSteps = K.Stack(cur, 1, 2)
	local saved = K.Card(p.Scroll, "Saved", 3)
	App.SRSaved = K.Stack(saved, 1, 4)
	App.SRCode = K.FieldBtn(saved, "Paste a macro code from a friend", "Import", function(box)
		local code = box.Text
		if string.gsub(code, "%s", "") == "" then App.Flash("Paste a macro code first", T.Warn) return end
		local rec, why = SR.Import(code)
		if not rec then App.Flash("Couldn't import: " .. tostring(why), T.Warn) return end
		box.Text = ""
		App.SRSavedSig = nil
		App.Flash("Imported " .. rec.Name .. " (" .. U.Plural(#rec.Steps, "step") .. ")", T.Good)
		pcall(App.PageUpdate.Macro)
	end, 2)
end
function App.MacroGuides()
	local n = 0
	for _, r in ipairs(SR.Saved) do if r.GuideId and GD.Find(r.GuideId) then n += 1 end end
	return n
end
function App.SRRenderSteps()
	K.Clear(App.SRSteps)
	local rec = SR.Rec
	if not rec or #rec.Steps == 0 then
		K.Empty(App.SRSteps, SR.Recording and "Waiting for your first move. Place a tower and it shows up here." or "Nothing recorded yet. Press Record, then play as usual.", 1)
		return
	end
	for i = #rec.Steps, math.max(1, #rec.Steps - 39), -1 do
		local s = rec.Steps[i]
		local r = U.Frame({ Parent = App.SRSteps, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = #rec.Steps - i + 1 })
		local col = s.K == "place" and T.Good or (s.K == "sell" and T.Bad or T.AccentHi)
		U.Frame({ Parent = r, BackgroundColor3 = col, BackgroundTransparency = 0, Position = UDim2.fromOffset(0, 6), Size = UDim2.fromOffset(2, 18) })
		U.Text({ Parent = r, Text = SR.Describe(rec, s) .. (s.Start and "  (already placed)" or ""), Font = T.Font, TextSize = 12, TextColor3 = T.Text, Position = UDim2.fromOffset(10, 1), Size = UDim2.new(1, -10, 0, 15) })
		U.Text({ Parent = r, Text = "#" .. tostring(s.I) .. "  ·  " .. (s.Wave ~= nil and ("wave " .. tostring(s.Wave)) or "wave ?") .. (s.Cash and ("  ·  $" .. U.Short(s.Cash)) or ""),
			Font = T.Mono, TextSize = 10, TextColor3 = T.Muted, Position = UDim2.fromOffset(10, 16), Size = UDim2.new(1, -10, 0, 13) })
	end
end
function App.SRRenderSaved()
	K.Clear(App.SRSaved)
	if #SR.Saved == 0 then K.Empty(App.SRSaved, "No saved macros. Record a match and it's saved here.", 1) end
	for i, r in ipairs(SR.Saved) do
		local it = K.Item(App.SRSaved, i, 4)
		local tags = (r.Imported and "  ·  imported" or "") .. (r.Auto and "  ·  by itself" or "") .. (r.Unfinished and "  ·  unfinished" or "")
		K.Text(it, r.Name .. tags, 13, T.Text, T.Bold, 1)
		local places, ups, sells = 0, 0, 0
		for _, s in ipairs(r.Steps) do
			if s.K == "place" then places += 1 elseif s.K == "upgrade" then ups += 1 elseif s.K == "sell" then sells += 1 end
		end
		local unknown = r.Map == nil or r.Map == SR.UNKNOWN
		K.Para(it, string.format("%s  ·  %s, %s, %s  ·  to wave %s", unknown and "unknown map" or U.Esc(tostring(r.Map)), U.Plural(places, "tower"), U.Plural(ups, "upgrade"), U.Plural(sells, "sell"), tostring(r.Waves or "?")), unknown and T.Warn or T.Sub, 2)
		local mapBox = K.Field(it, unknown and "Which map was this? Press Enter" or "Fix the map: type it, press Enter", 3)
		mapBox.Visible = false
		mapBox.FocusLost:Connect(function(enter)
			local name = enter and SR.CanonMap(mapBox.Text) or nil
			if name and not SR.MapSame(name, r.Map) then
				SR.SetRecMap(r, name)
				SR.Write()
				App.Flash(r.Name .. " is now on " .. name, T.Good)
			end
			App.SRSavedSig = nil
			pcall(App.PageUpdate.Macro)
		end)
		local acts = K.Flow(it, 4, 4)
		K.Btn(acts, "Guide", "solid", function()
			local okG, g, made = pcall(GD.ForMacro, r)
			if not okG or not g then App.Flash("Couldn't make a guide: " .. tostring(g), T.Warn) return end
			App.GDSig = nil
			App.Go("Guides")
			pcall(App.EditGuide, g)
			App.Flash(made and ("Made the guide " .. g.Name .. " from this recording (" .. U.Plural(#g.Steps, "step") .. "). Add tips, then Save.") or ("This is the guide made from " .. r.Name .. "."), T.Good)
		end, nil, 1)
		K.Btn(acts, "Share", nil, function()
			local ok, code = pcall(SR.Export, r)
			if not ok then App.Flash("Couldn't make a code: " .. tostring(code), T.Warn) return end
			K.CopyOr(code, App.SRCode, r.Name)
		end, nil, 2)
		K.Btn(acts, "Map", nil, function()
			mapBox.Visible = true
			mapBox.Text = unknown and "" or tostring(r.Map)
			pcall(function() mapBox:CaptureFocus() end)
		end, nil, 3)
		if r.Auto then
			K.Btn(acts, "Keep", nil, function()
				SR.Keep(r)
				App.SRSavedSig = nil
				App.Flash("Keeping " .. r.Name .. " for good", T.Good)
				pcall(App.PageUpdate.Macro)
			end, nil, 4)
		end
		K.Btn(acts, "Delete", "danger", function(b)
			if not K.Armed(b, "Delete", "Sure?") then return end
			SR.Delete(r)
			App.SRSavedSig = nil
			App.Flash("Deleted " .. r.Name, T.Sub)
			pcall(App.PageUpdate.Macro)
		end, nil, 5)
	end
end
App.PageUpdate.Macro = function()
	local rec = SR.Rec
	App.SRRec.Visible = not SR.Recording
	App.SRStop.Visible = SR.Recording
	if SR.Recording and rec then
		local secs = math.floor(os.clock() - rec.Started)
		App.SRDot.BackgroundColor3 = T.Bad
		App.SRTitle.Text = string.format("Recording  ·  %s  ·  %d:%02d", U.Plural(#rec.Steps, "step"), secs // 60, secs % 60)
		App.SRSub.Text = "Map: " .. rec.Map .. ((#SR.Pending > 0) and ("  ·  matching " .. U.Plural(#SR.Pending, "new tower")) or "")
	else
		App.SRDot.BackgroundColor3 = T.Muted
		App.SRTitle.Text = "Not recording"
		App.SRSub.Text = Live.Lobby and "Recording happens in a match" or ("Map: " .. SR.MapName())
	end
	if App.SRMapBox then
		local name, from = SR.MapInfo()
		local typing = false
		pcall(function() typing = App.SRMapBox:IsFocused() end)
		if not typing then
			local show = name ~= SR.UNKNOWN and name or ""
			if App.SRMapShown ~= show then App.SRMapShown = show App.SRMapBox.Text = show end
		end
		local why
		if name == SR.UNKNOWN then why = "Not found yet. It shows once the map loads, or type it here."
		elseif from == "you named it" or from == "you named it before" then why = "You named it. Empty the box and press Enter to undo."
		else why = "Found by itself. Wrong? Type the right name and press Enter." end
		App.SRMapWhy.Text = why
	end
	local rev = (SR.Rev or 0) .. "|" .. tostring(rec) .. "|" .. tostring(SR.Recording)
	if App.SRStepsRev ~= rev then
		App.SRStepsRev = rev
		App.SRRenderSteps()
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
		App.SRRenderSaved()
	end
end

--// ----------------------------------------------------------
--// GUIDES  (strats you play yourself)
--// ----------------------------------------------------------
App.GD_HELP = "place 1 farm\nplace 4 2-x oil derrick\nplace 2 x-2 sniper\nupgrade 4 3-x oil derrick\nplace 1 2-x/2 commander\nremove 1 farm"
do
	local p = App.NewPage("Guides", "Guides", "Strats you play yourself, step by step")
	App.PGD = p
	local list, lslot = K.Card(p.Scroll, "Your guides", 1)
	App.GDListCard = list.Parent
	K.Btn(lslot, "New", "solid", function()
		if App.GDEdit and App.GDDirty then App.Flash("Save or close the guide you're editing first", T.Warn) return end
		local g = GD.New("New guide")
		App.GDSig = nil
		App.EditGuide(g)
		App.Flash("New guide. Name it, add its loadout and write the steps.", T.Good)
	end)
	App.GDList = K.Stack(list, 1, 4)
	App.GDCode = K.FieldBtn(list, "Paste a guide code from a friend", "Import", function(box)
		local code = box.Text
		if string.gsub(code, "%s", "") == "" then App.Flash("Paste a guide code first", T.Warn) return end
		local g, why = GD.Import(code)
		if not g then App.Flash("Couldn't import: " .. tostring(why), T.Warn) return end
		box.Text = ""
		App.GDSig = nil
		App.Flash("Imported " .. g.Name .. " (" .. U.Plural(#g.Steps, "step") .. ")", T.Good)
		pcall(App.PageUpdate.Guides)
	end, 2)
	K.Para(list, "Begin shows the step to do now next to the panel. Begin in the lobby to check your loadout; the guide carries on in your match.", T.Muted, 3)

	-- the editor takes the whole page while it's open
	local ed, eslot, edCard = K.Card(p.Scroll, "Edit guide", 2)
	App.GDEditor = edCard
	edCard.Visible = false
	App.GDClose = K.Btn(eslot, "Close", nil, function() App.CloseGuideEditor() end, nil, 1)
	App.GDSave = K.Btn(eslot, "Save", "solid", function() App.SaveGuide(true) end, nil, 2)
	K.Label(ed, "Name", 1)
	App.GDName = K.Field(ed, "Name of the strat", 2)
	local two = K.Grid(ed, 2, 52, 3)
	local mcol = K.Stack(two, 1, 2)
	K.Label(mcol, "Map", 1)
	App.GDMap = K.Field(mcol, "Optional", 2)
	local ocol = K.Stack(two, 2, 2)
	K.Label(ocol, "Mode", 1)
	App.GDMode = K.Field(ocol, "Easy, Elite...", 2)
	K.Label(ed, "Loadout", 4)
	App.GDAddTower = K.FieldBtn(ed, "Add a tower, press Enter", "Use mine", function()
		local mine = AR.LoadoutFromSlots(LP)
		if not mine or #mine == 0 then App.Flash("Couldn't read your loadout here", T.Warn) return end
		App.GDEdit.Loadout = table.clone(mine)
		App.GDDirty = true
		App.RenderGuideLoadout()
		App.Flash("Loadout set to yours: " .. table.concat(mine, ", "), T.Good)
	end, 5, "quiet", true)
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
	App.GDLoad = K.Flow(ed, 6, 4)
	K.Label(ed, "Steps", 7)
	K.Para(ed, "One per line: place, upgrade or remove, how many, the level, the tower. 2-x is path 1 at 2, x-2 is path 2, 2-x/2 is either.", T.Muted, 8)
	App.GDText = U.New("TextBox", {
		Parent = ed, Text = "", PlaceholderText = App.GD_HELP, PlaceholderColor3 = T.Muted, Font = T.Mono or T.Regular, TextSize = 12, TextColor3 = T.Text,
		TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top, MultiLine = true, ClearTextOnFocus = false, TextWrapped = false,
		BackgroundColor3 = T.Ink, BackgroundTransparency = 0.35, BorderSizePixel = 0, Size = UDim2.new(1, 0, 0, 180), ClipsDescendants = true, LayoutOrder = 9,
	}, { U.Corner(4), U.Pad(8, 10, 8, 10) })
	App.GDText:GetPropertyChangedSignal("Text"):Connect(function()
		if App.GDFilling then return end
		App.GDDirty = true
		App.GDParseAt = os.clock() + 0.4
	end)
	K.Label(ed, "What Eleven read", 10)
	App.GDPrev = K.Stack(ed, 11, 2)
end
function App.RenderGuideLoadout()
	K.Clear(App.GDLoad)
	local g = App.GDEdit
	if not g then return end
	local mine = AR.LoadoutFromSlots(LP)
	if #g.Loadout == 0 then
		K.Text(App.GDLoad, "No towers yet.", 12, T.Muted, nil, 1, { Size = UDim2.fromOffset(200, 18) })
		return
	end
	for i, name in ipairs(g.Loadout) do
		local have = true
		if mine then
			have = false
			for _, m in ipairs(mine) do if GD.Same(m, name) then have = true break end end
		end
		local b = U.Text({ Class = "TextButton", Parent = App.GDLoad, Text = "", Size = UDim2.fromOffset(54, 50), LayoutOrder = i })
		App.TowerIcon(b, name, 32, { Position = UDim2.fromOffset(11, 0) }, not have)
		U.Text({ Parent = b, Text = name, Font = T.Regular, TextSize = 9, TextColor3 = have and T.Sub or T.Warn, TextXAlignment = TX_CENTER, Position = UDim2.fromOffset(0, 34), Size = UDim2.new(1, 0, 0, 12) })
		b.MouseButton1Click:Connect(function()
			table.remove(g.Loadout, i)
			App.GDDirty = true
			App.RenderGuideLoadout()
			App.Flash("Took " .. name .. " out of the loadout", T.Sub)
		end)
	end
end
function App.RenderGuidePreview()
	K.Clear(App.GDPrev)
	local g = App.GDEdit
	if not g then return end
	local steps, meta, problems = GD.Parse(App.GDText.Text, g.Loadout)
	App.GDMeta = meta
	local bad = {}
	for _, pr in ipairs(problems) do bad[pr.Line] = pr.Why end
	if #steps == 0 then
		K.Empty(App.GDPrev, "Steps you write above show up here as Eleven reads them.", 1)
		return
	end
	for i, s in ipairs(steps) do
		if i > 80 then
			K.Text(App.GDPrev, "and " .. (#steps - 80) .. " more", 11, T.Muted, nil, i)
			break
		end
		local r = U.Frame({ Parent = App.GDPrev, Size = UDim2.new(1, 0, 0, 24), LayoutOrder = i })
		U.Text({ Parent = r, Text = s.Wave and ("W" .. s.Wave) or tostring(i), Font = T.Mono, TextSize = 10, TextColor3 = s.Wave and T.AccentHi or T.Muted, Size = UDim2.new(0, 30, 1, 0) })
		if s.Tower then App.TowerIcon(r, s.Tower, 18, { Position = UDim2.fromOffset(32, 3) }) end
		local col = s.K == "place" and T.Good or (s.K == "sell" and T.Bad or (s.K == "note" and T.Sub or T.AccentHi))
		local why = bad[s.Line]
		U.Text({ Parent = r, Text = GD.Describe(s) .. (s.Tip and ("  ·  " .. s.Tip) or "") .. (why and ("   line " .. s.Line .. ": " .. why) or ""),
			Font = T.Font, TextSize = 11, TextColor3 = why and T.Warn or col, Position = UDim2.fromOffset(56, 0), Size = UDim2.new(1, -56, 1, 0) })
	end
end
function App.EditGuide(g)
	App.GDEdit, App.GDDirty = g, false
	App.GDFilling = true
	App.GDName.Text = g.Name or ""
	App.GDMap.Text = g.Map or ""
	App.GDMode.Text = g.Mode or ""
	App.GDText.Text = g.Text or ""
	App.GDFilling = false
	App.GDEditor.Visible = true
	App.GDListCard.Visible = false
	App.RenderGuideLoadout()
	App.RenderGuidePreview()
	App.GDSig = nil
	App.SetSub("Guides", "Editing " .. (g.Name or "a guide"))
	pcall(function() App.PGD.Scroll.CanvasPosition = Vector2.new(0, 0) end)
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
	if App.GDDirty and not K.Armed(App.GDClose, "Close", "Drop changes?") then
		App.Flash("You have changes that aren't saved. Press again to drop them, or Save.", T.Warn)
		return
	end
	App.GDEdit, App.GDDirty = nil, false
	App.GDEditor.Visible = false
	App.GDListCard.Visible = true
	App.GDSig = nil
	App.SetSub("Guides", "Strats you play yourself, step by step")
	pcall(App.PageUpdate.Guides)
end
App.PageUpdate.Guides = function()
	GD.Load()
	if App.GDParseAt and os.clock() >= App.GDParseAt then
		App.GDParseAt = nil
		pcall(App.RenderGuidePreview)
	end
	local run = GD.Run and GD.Run.G
	local keys = { tostring(GD.Rev or 0), tostring(run and run.Id) }
	for _, g in ipairs(GD.List) do table.insert(keys, g.Id .. g.Name .. #g.Steps .. (g.Updated or "")) end
	local sig = table.concat(keys, "|")
	if sig == App.GDSig then return end
	App.GDSig = sig
	K.Clear(App.GDList)
	if #GD.List == 0 then
		K.Empty(App.GDList, "No guides yet. Press New, or make one from a recording in Macro.", 1)
		return
	end
	local mine = AR.LoadoutFromSlots(LP)
	local function has(n)
		if not mine then return true end
		for _, m in ipairs(mine) do if GD.Same(m, n) then return true end end
		return false
	end
	for i, g in ipairs(GD.List) do
		local running = run == g
		local it = K.Item(App.GDList, i, 6)
		if running then
			local st = U.Stroke(0.4, T.Good, 1)
			st.Parent = it
		end
		K.Text(it, g.Name .. (g.Imported and "  ·  imported" or ""), 13, running and T.Good or T.Text, T.Bold, 1)
		local bits, missing = {}, 0
		if g.Map and g.Map ~= "" then table.insert(bits, g.Map) end
		if g.Mode and g.Mode ~= "" then table.insert(bits, g.Mode) end
		table.insert(bits, U.Plural(#g.Steps, "step"))
		for _, n in ipairs(g.Loadout) do if not has(n) then missing += 1 end end
		if missing > 0 then table.insert(bits, missing .. " not in your loadout") end
		K.Para(it, U.Esc(table.concat(bits, "  ·  ")), missing > 0 and T.Warn or T.Sub, 2)
		if #g.Loadout > 0 then
			local icons = K.Flow(it, 3, 3)
			for j, n in ipairs(g.Loadout) do
				if j > 10 then break end
				local f = U.Frame({ Parent = icons, Size = UDim2.fromOffset(22, 22), LayoutOrder = j })
				App.TowerIcon(f, n, 22, nil, not has(n))
			end
		end
		local acts = K.Flow(it, 4, 4)
		K.Btn(acts, running and "Stop" or "Begin", running and "danger" or "solid", function()
			if GD.Run and GD.Run.G == g then
				GD.End()
				App.Flash("Stopped following " .. g.Name, T.Sub)
			else
				if App.GDEdit == g and App.GDDirty then App.SaveGuide(false) end
				local ok, why = GD.Begin(g)
				if not ok then App.Flash("Can't begin: " .. tostring(why), T.Warn) return end
				local _, miss = GD.LoadoutCheck(g)
				App.Flash(Live.Lobby and ("Following " .. g.Name .. ". Check your loadout, then join a match.") or ("Following " .. g.Name .. ". The guide card shows what to do."), T.Good)
				if miss and miss > 0 then task.delay(2.5, function() App.Flash(U.Plural(miss, "tower") .. " from this guide aren't in your loadout", T.Warn) end) end
			end
			App.GDSig = nil
			pcall(App.UpdateGuide)
			pcall(App.PageUpdate.Guides)
		end, nil, 1)
		K.Btn(acts, "Edit", nil, function()
			if App.GDEdit and App.GDDirty then App.Flash("Save or close the guide you're editing first", T.Warn) return end
			App.EditGuide(g)
		end, nil, 2)
		K.Btn(acts, "Share", nil, function()
			local ok, code = pcall(GD.Export, g)
			if not ok then App.Flash("Couldn't make a code: " .. tostring(code), T.Warn) return end
			K.CopyOr(code, App.GDCode, g.Name)
		end, nil, 3)
		K.Btn(acts, "Delete", "danger", function(b)
			if not K.Armed(b, "Delete", "Sure?") then return end
			if App.GDEdit == g then
				App.GDEdit, App.GDDirty = nil, false
				App.GDEditor.Visible = false
				App.GDListCard.Visible = true
			end
			GD.Delete(g)
			App.GDSig = nil
			App.Flash("Deleted " .. g.Name, T.Sub)
			pcall(App.UpdateGuide)
			pcall(App.PageUpdate.Guides)
		end, nil, 4)
	end
end

--// ----------------------------------------------------------
--// MATCH  (auto skip, cash goals, the players here, where numbers come from, back to the lobby)
--// ----------------------------------------------------------
App.Goals = {}
if not Live.Lobby then
	local p = App.NewPage("Match", "Match", "This server, read live")
	-- auto skip
	local vs = K.Card(p.Scroll, "Auto skip", 1)
	K.Option(vs, "Vote to skip waves", "Votes for you when the game's skip vote comes up.", "AutoSkip", 1)
	App.VS_LABEL = { all = "Every wave", only = "Only these", except = "All but these" }
	App.VS_MODE = { ["Every wave"] = "all", ["Only these"] = "only", ["All but these"] = "except" }
	K.Choice(vs, { "Every wave", "Only these", "All but these" }, App.VS_LABEL[Cfg.SkipMode] or "Every wave", function(v)
		Cfg.SkipMode = App.VS_MODE[v] or "all"
		Store.Save()
		VS.Done = {}
		pcall(App.PageUpdate.Match)
	end, 2)
	local function saveWaves(box)
		local ranges, bad = VS.Parse(box.Text)
		Cfg.SkipWaves = VS.Text(ranges)
		box.Text = Cfg.SkipWaves
		Store.Save()
		VS.Done = {}
		if #bad > 0 then
			App.Flash("Didn't understand: " .. table.concat(bad, ", ") .. ". Use numbers, ranges like 1-10, or 30+ for 30 and up", T.Warn)
		else
			App.Flash(#ranges > 0 and ("Waves saved: " .. Cfg.SkipWaves) or "Wave list cleared", T.Good)
		end
		pcall(App.PageUpdate.Match)
	end
	local _, _, row = K.FieldBtn(vs, "Waves, like 1-10, 15, 30+", "Save", saveWaves, 3)
	App.VSList = row
	for _, c in ipairs(row:GetChildren()) do if c:IsA("TextBox") then c.Text = Cfg.SkipWaves end end
	App.VSNow = K.KV(vs, "Right now", "", 4)
	App.VSFrom = K.KV(vs, "Skip vote", "", 5)
	K.Para(vs, "If votes don't go through, press the game's skip button once yourself and Eleven learns how.", T.Muted, 6)

	-- cash goals
	local cg = K.Card(p.Scroll, "Cash goals", 2)
	K.Para(cg, "Eleven tells you the moment you can afford it, even with the panel hidden.", T.Muted, 1)
	K.FieldBtn(cg, "An amount, like 5000 or 12.5k", "Add", function(box)
		local txt = string.lower(string.gsub(box.Text, "[%s,%$]", ""))
		local n, suf = string.match(txt, "^(%d+%.?%d*)([km]?)$")
		n = tonumber(n)
		if not n then App.Flash("Type an amount, like 5000 or 12.5k", T.Warn) return end
		n = math.floor(n * (suf == "k" and 1000 or (suf == "m" and 1000000 or 1)))
		box.Text = ""
		App.AddGoal({ Kind = "amount", Amount = n, Label = "$" .. U.Short(n) })
	end, 2)
	App.GoalTowers = K.Flow(cg, 3, 4)
	App.GoalBox = K.Stack(cg, 4, 4)
	App.GoalRows, App.GoalSig, App.GoalTowerSig = {}, nil, nil

	-- who's here
	local pl = K.Card(p.Scroll, "Players", 3)
	App.PlayerBox = K.Stack(pl, 1, 6)
	App.PlayersSig = nil

	-- where wave and base health come from
	local src = K.Card(p.Scroll, "Sources", 4)
	App.WaveFrom = K.KV(src, "Wave", "", 1)
	local wacts = K.Flow(src, 2, 4)
	K.Btn(wacts, "Choose wave", nil, function() App.ShowSources("wave") end, nil, 1)
	K.Btn(wacts, "Automatic", nil, function()
		Cfg.WaveSource = false
		Store.Save()
		K.Clear(App.SourceBox)
		App.Flash("Wave detection is back to automatic", T.Sub)
	end, nil, 2)
	App.BaseFrom = K.KV(src, "Base health", "", 3)
	local bacts = K.Flow(src, 4, 4)
	K.Btn(bacts, "Choose base", nil, function() App.ShowSources("base") end, nil, 1)
	K.Btn(bacts, "Automatic", nil, function()
		Cfg.BaseSource = false
		Store.Save()
		K.Clear(App.SourceBox)
		App.Flash("Base health is back to automatic", T.Sub)
	end, nil, 2)
	App.SourceBox = K.Stack(src, 5, 4)

	-- leave
	local lv = K.Card(p.Scroll, "Leave", 5)
	local _, slot = K.Row(lv, "Back to the lobby", "Press twice, so a stray click can't end your match.", 1, 110)
	App.LobbyBtn = K.Btn(slot, "Go to lobby", "danger", function(b) App.BackToLobby(b) end, 106)
end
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
	K.Clear(App.GoalBox)
	App.GoalRows = {}
	for i, g in ipairs(App.Goals) do
		local it = K.Item(App.GoalBox, i, 4)
		local _, _, sub, slot = K.ItemHead(it, g.Kind == "tower" and g.Name or nil, g.Label, "", 1, 30)
		K.Btn(slot, "×", nil, function()
			for j, x in ipairs(App.Goals) do if x == g then table.remove(App.Goals, j) break end end
			App.GoalSig = nil
			pcall(App.PageUpdate.Match)
		end, 26)
		local set = K.Bar(it, { LayoutOrder = 2 })
		table.insert(App.GoalRows, { Sub = sub, Bar = set, G = g })
	end
end
function App.HpText(hp, max)
	if hp == nil then return "?" end
	return max and (U.Short(hp) .. " / " .. U.Short(max)) or U.Short(hp)
end
-- the places a wave number or base health could come from; pick one to pin it
function App.ShowSources(kind)
	K.Clear(App.SourceBox)
	local wave = kind == "wave"
	if wave then Tele.RefreshWaves() Tele.Wave() else Tele.RefreshHp() Tele.Hp() end
	local cands = wave and Tele.WaveCands or Tele.HpCands
	K.Text(App.SourceBox, wave and "WAVE COULD COME FROM" or "BASE HEALTH COULD COME FROM", 10, T.Muted, T.Bold, 0)
	if #cands == 0 then
		K.Empty(App.SourceBox, wave and "Nothing on screen or in the game data looks like a wave number." or "Nothing looks like base health. Copy report (Settings) and send it over so it can be added.", 1)
		return
	end
	for i, c in ipairs(cands) do
		if i > 12 then break end
		local ok, a, b = pcall(c.Get)
		local value = ok and (wave and tostring(a) or App.HpText(a, b)) or "?"
		local hidden = c.Kind == "screen" and not Tele.Visible(c.Inst)
		local it = K.Item(App.SourceBox, i, 2)
		local inUse = (wave and Cfg.WaveSource or Cfg.BaseSource) == c.Label
		local _, _, _, slot = K.ItemHead(it, nil, value, U.Esc((c.Kind == "screen" and (hidden and "hidden text · " or "on screen · ") or (c.Kind .. " · ")) .. c.Label), 1, 64)
		K.Btn(slot, inUse and "In use" or "Use", inUse and "solid" or nil, function()
			if wave then Cfg.WaveSource = c.Label else Cfg.BaseSource = c.Label end
			Store.Save()
			App.Flash((wave and "Wave" or "Base health") .. " is now read from " .. (wave and c.Inst.Name or c.Label), T.Good)
			K.Clear(App.SourceBox)
		end, 60)
	end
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
function App.RenderPlayers(list)
	K.Clear(App.PlayerBox)
	for i, x in ipairs(list) do
		local p = x.P
		local it = K.Item(App.PlayerBox, i, 6)
		local head = U.Frame({ Parent = it, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 1 })
		local av = U.New("ImageLabel", { Parent = head, BackgroundColor3 = T.Raised, BackgroundTransparency = 0, BorderSizePixel = 0, Size = UDim2.fromOffset(30, 30),
			Image = "rbxthumb://type=AvatarHeadShot&id=" .. tostring(p.UserId) .. "&w=150&h=150" })
		U.Corner(ROUND).Parent = av
		U.Text({ Parent = head, Text = U.Esc(p.DisplayName) .. (p == LP and '  <font color="' .. T.Hex(T.AccentHi) .. '">YOU</font>' or ""), RichText = true, Font = T.Bold, TextSize = 13, TextColor3 = T.Text, Position = UDim2.fromOffset(38, 0), Size = UDim2.new(1, -38, 0, 16) })
		local pl = x.Placed
		local sub = x.Loadout and (pl.N > 0 and (U.Plural(pl.N, "tower") .. " on the map") or "No towers on the map")
			or (pl.N > 0 and "Loadout hidden: towers they've placed" or "Loadout not visible yet")
		U.Text({ Parent = head, Text = sub, Font = T.Regular, TextSize = 11, TextColor3 = T.Sub, Position = UDim2.fromOffset(38, 16), Size = UDim2.new(1, -38, 0, 14) })
		local names = x.Loadout or pl.Names
		if #names > 0 then
			local tiles = K.Flow(it, 2, 4)
			for j, n in ipairs(names) do
				local cnt = pl.ByKey[AR.Key(n)] or 0
				local bright = cnt > 0 or x.Loadout == nil
				local t = U.Frame({ Parent = tiles, Size = UDim2.fromOffset(34, 34), LayoutOrder = j })
				App.TowerIcon(t, n, 34, nil, not bright)
				if cnt > 0 then
					local badge = U.Text({ Parent = t, Text = tostring(cnt), Font = T.Bold, TextSize = 9, TextColor3 = T.White, TextXAlignment = TX_CENTER, BackgroundColor3 = T.Accent, BackgroundTransparency = 0,
						AnchorPoint = Vector2.new(1, 1), Position = UDim2.new(1, 2, 1, 2), Size = UDim2.fromOffset(14, 14), ZIndex = 4, TextTruncate = NO_CUT })
					U.Corner(ROUND).Parent = badge
				end
			end
		end
	end
end
-- leave the match for the lobby (press twice)
function App.BackToLobby(btn)
	if btn and not K.Armed(btn, "Go to lobby") then
		App.Flash("Press Go to lobby again to leave this match", T.Warn)
		return
	end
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
App.PageUpdate.Match = function()
	local d = App.Data
	App.VSList.Visible = Cfg.SkipMode ~= "all"
	local listTxt = Cfg.SkipWaves ~= "" and Cfg.SkipWaves or "none listed"
	local rule = Cfg.SkipMode == "only" and ("only " .. listTxt) or (Cfg.SkipMode == "except" and ("all but " .. listTxt) or "every wave")
	App.VSNow.Text = Cfg.AutoSkip and (U.Esc(VS.Why or "") .. '<font color="' .. T.Hex(T.Muted) .. '">  ·  ' .. U.Esc(rule) .. "  ·  " .. U.Plural(VS.Votes, "vote") .. "</font>") or "Off"
	local _, from = VS.Call()
	App.VSFrom.Text = U.Esc(from)
	-- goals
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
			r.Sub.Text = string.format("$%s of $%s  ·  $%s to go", U.Short(d.Cash), U.Short(cost), U.Short(math.max(0, math.ceil(cost - d.Cash))))
			r.Bar(d.Cash / math.max(cost, 1), d.Cash >= cost and T.Good or T.Accent)
		else
			r.Sub.Text = cost and ("$" .. U.Short(cost)) or "cost not known yet"
			r.Bar(0)
		end
	end
	local tsig = table.concat(AR.Loadout, "|")
	if tsig ~= App.GoalTowerSig then
		App.GoalTowerSig = tsig
		K.Clear(App.GoalTowers)
		for i, n in ipairs(AR.Loadout) do
			local cost = AR.TowerCost(n)
			K.Btn(App.GoalTowers, n .. (cost and ("  $" .. U.Short(cost)) or ""), nil, function()
				App.AddGoal({ Kind = "tower", Name = n, Label = n })
			end, nil, i)
		end
		if #AR.Loadout == 0 then K.Text(App.GoalTowers, "Your loadout hasn't been found yet.", 11, T.Muted, nil, 1, { Size = UDim2.fromOffset(260, 16) }) end
	end
	-- players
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
		table.insert(parts, x.P.UserId .. ":" .. table.concat(x.Loadout or {}, ","))
		for _, name in ipairs(x.Placed.Names) do table.insert(parts, name .. "=" .. x.Placed.ByKey[AR.Key(name)]) end
	end
	local psig = table.concat(parts, "|")
	if psig ~= App.PlayersSig then
		App.PlayersSig = psig
		App.RenderPlayers(list)
	end
	-- sources
	local u, bu = Tele.WaveUsed, Tele.HpUsed
	App.WaveFrom.Text = u and ((Cfg.WaveSource and "pinned · " or "") .. (u.Kind == "screen" and "screen " or (u.Kind .. " ")) .. U.Esc(u.Inst.Name)) or "nothing found"
	App.BaseFrom.Text = bu and ((Cfg.BaseSource and "pinned · " or "") .. (bu.Kind == "screen" and "screen " or (bu.Kind .. " ")) .. U.Esc(bu.Label)) or "nothing found"
end

--// ----------------------------------------------------------
--// PROFILES
--// ----------------------------------------------------------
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
function App.AccentOf(name)
	for _, a in ipairs(T.ACCENTS) do if a[1] == name then return a[2] end end
	return T.ACCENTS[1][2]
end
App.ProfNames = {}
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
	local p = App.NewPage("Profiles", "Profiles", "Each keeps its own settings and notes")
	App.PPr = p
	local acct = K.Card(p.Scroll, "This account", 1)
	local top = U.Frame({ Parent = acct, Size = UDim2.new(1, 0, 0, 36), LayoutOrder = 1 })
	local pic = U.New("ImageLabel", { Parent = top, BackgroundColor3 = T.Raised, BackgroundTransparency = 0, Size = UDim2.fromOffset(36, 36),
		Image = "rbxthumb://type=AvatarHeadShot&id=" .. tostring(LP.UserId) .. "&w=150&h=150" })
	U.Corner(ROUND).Parent = pic
	U.Text({ Parent = top, Text = LP.DisplayName ~= "" and LP.DisplayName or LP.Name, Font = T.Bold, TextSize = 14, TextColor3 = T.Text, Position = UDim2.fromOffset(46, 1), Size = UDim2.new(1, -46, 0, 18) })
	App.ProfAcct = U.Text({ Parent = top, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Sub, RichText = true, Position = UDim2.fromOffset(46, 19), Size = UDim2.new(1, -46, 0, 14) })
	local _, lslot = K.Row(acct, "Always open this profile here", "Other accounts keep the profile you pick on them. Handy for alts.", 2)
	App.ProfLinkSet = K.Check(lslot, Prof.LinkOf() ~= nil, function(v)
		Prof.Link(v)
		App.RenderProfiles()
		local e = Prof.Get()
		App.Flash(v and ("This account always opens with " .. (e and e.Name or "this profile")) or "This account uses the profile you picked last", v and T.Good or T.Sub)
	end)
	local list, slot = K.Card(p.Scroll, "Profiles", 2)
	App.ProfCount = K.Tag(slot, "", T.Sub, 1)
	K.Btn(slot, "New", "solid", function() App.NewProfile(nil) end, nil, 2)
	App.ProfList = K.Stack(list, 1, 6)
	K.Para(p.Scroll, "Shared by every profile: what Eleven learned about the game, your macros and guides, the keys and the panel's side.", T.Muted, 3)
end
function App.ProfCard(e, order, idx)
	local isCur = e.Id == Prof.Cur
	local c = Prof.ReadCfg(e.Id)
	local col = App.AccentOf(c.Accent)
	local it = K.Item(App.ProfList, order, 6)
	if isCur then
		local st = U.Stroke(0.5, T.Accent, 1)
		st.Parent = it
		Theme.Bind(st, "Color", function() return T.Accent end)
	end
	local head = U.Frame({ Parent = it, Size = UDim2.new(1, 0, 0, 34), LayoutOrder = 1 })
	local _, initials = U.Avatar(head, U.Initials(e.Name), col, 32)
	local nameBox = U.New("TextBox", {
		Parent = head, Text = e.Name, PlaceholderText = "Name", PlaceholderColor3 = T.Muted, Font = T.Bold, TextSize = 13, TextColor3 = T.Text,
		TextXAlignment = Enum.TextXAlignment.Left, ClearTextOnFocus = false, BackgroundColor3 = T.Ink, BackgroundTransparency = 1, BorderSizePixel = 0,
		Position = UDim2.fromOffset(38, -1), Size = UDim2.new(1, -110, 0, 20), ClipsDescendants = true,
	}, { U.Corner(8), U.Pad(0, 6, 0, 6) })
	App.ProfNames[e.Id] = nameBox
	local gen = App.ProfGen
	nameBox.Focused:Connect(function() nameBox.BackgroundTransparency = 0.3 end)
	nameBox.FocusLost:Connect(function(_, input)
		nameBox.BackgroundTransparency = 1
		if gen ~= App.ProfGen or not nameBox.Parent then return end
		local okK, key = pcall(function() return input.KeyCode end)
		if (okK and key == Enum.KeyCode.Escape) or nameBox.Text == e.Name then
			nameBox.Text = e.Name
			return
		end
		local name, why = Prof.Rename(e.Id, nameBox.Text)
		if not name then
			nameBox.Text = e.Name
			App.Flash(why or "Couldn't rename it", T.Warn)
			return
		end
		e.Name = name
		nameBox.Text = name
		initials.Text = U.Initials(name)
		App.ProfDrawn = App.ProfSig(Prof.Idx)
		if App.SetProfRow then pcall(App.SetProfRow) end
		App.Flash("Renamed to " .. name, T.Good)
	end)
	U.Text({ Parent = head, Text = "used " .. App.When(e.LastUsed) .. "  ·  " .. U.Plural(e.Matches, "match", "matches"), Font = T.Regular, TextSize = 11, TextColor3 = T.Sub,
		Position = UDim2.fromOffset(42, 19), Size = UDim2.new(1, -110, 0, 14) })
	local tags = U.Frame({ Parent = head, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, 0), Size = UDim2.fromOffset(70, 34) })
	U.List(DIR_V, 3, AL_RIGHT).Parent = tags
	if isCur then K.Tag(tags, "IN USE", T.Good, 1) end
	local n = 0
	for uid, pid in pairs(idx.Accounts) do
		if pid == e.Id and n < 1 then
			n += 1
			K.Tag(tags, uid == Prof.UserKey() and "LINKED" or ("@" .. tostring(idx.Names[uid] or uid)), T.Info, 2)
		end
	end
	-- what it does
	local bits = {}
	table.insert(bits, (c.AutoReplace and "Replace" or "no replace"))
	table.insert(bits, (c.AutoAbility and "Abilities" or "no abilities"))
	table.insert(bits, (c.AutoSkip and "Skip" or "no skip"))
	table.insert(bits, '<font color="' .. T.Hex(col) .. '">' .. U.Esc(tostring(c.Accent)) .. "</font>")
	K.Para(it, table.concat(bits, "  ·  "), T.Sub, 2)
	local notes = U.New("TextBox", {
		Parent = it, Text = e.Notes or "", PlaceholderText = "Notes: what it's for, which account...", PlaceholderColor3 = T.Muted,
		Font = T.Regular, TextSize = 11, TextColor3 = T.Text, TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top,
		TextWrapped = true, MultiLine = true, ClearTextOnFocus = false, BackgroundColor3 = T.White, BackgroundTransparency = 0.95, BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, 42), ClipsDescendants = true, LayoutOrder = 3,
	}, { U.Corner(12), U.Pad(7, 12, 7, 12) })
	notes.FocusLost:Connect(function()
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
	local acts = K.Flow(it, 4, 4)
	if not isCur then K.Btn(acts, "Use", "solid", function() App.UseProfile(e.Id) end, nil, 1) end
	K.Btn(acts, "Rename", nil, function() pcall(function() nameBox:CaptureFocus() end) end, nil, 2)
	K.Btn(acts, "Copy", nil, function() App.NewProfile(e.Id) end, nil, 3)
	if e.Id ~= "main" and not isCur then
		K.Btn(acts, "Delete", "danger", function(btn)
			if not K.Armed(btn, "Delete") then return end
			local ok, why = Prof.Delete(e.Id)
			if not ok then App.Flash(why or "Couldn't delete it", T.Bad) return end
			App.RenderProfiles()
			App.Flash("Deleted " .. e.Name, T.Sub)
		end, nil, 4)
	end
end
function App.ProfSig(idx)
	local parts = { Prof.Cur, tostring(Cfg.AutoReplace), tostring(Cfg.AutoAbility), tostring(Cfg.AutoSkip), tostring(Cfg.Accent) }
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
	return ok and box ~= nil and box:IsDescendantOf(App.PPr.Scroll)
end
-- look at the file every 2 seconds (another Roblox window may change it); redraw only on a change, never while you type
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
	K.Clear(App.ProfList)
	idx = idx or Prof.Read()
	Prof.Idx = idx
	App.ProfReadAt = os.clock()
	App.ProfDrawn = App.ProfSig(idx)
	if not Store.Can then K.Empty(App.ProfList, "Profiles need file saving, and this executor has no writefile.", 0) end
	local list = table.clone(idx.List)
	if not Prof.Find(idx, Prof.Cur) then
		table.insert(list, { Id = Prof.Cur, Name = "Profile", Notes = "", Created = os.time(), LastUsed = os.time(), Uses = 1, Matches = 0 })
	end
	table.sort(list, function(a, b)
		if (a.Id == Prof.Cur) ~= (b.Id == Prof.Cur) then return a.Id == Prof.Cur end
		if a.LastUsed ~= b.LastUsed then return a.LastUsed > b.LastUsed end
		return a.Created < b.Created
	end)
	for i, e in ipairs(list) do App.ProfCard(e, i, idx) end
	K.SetTag(App.ProfCount, #idx.List .. " / " .. Prof.MAX, T.Sub)
	local e = Prof.Get()
	App.ProfAcct.Text = "@" .. U.Esc(LP.Name) .. "  ·  opens with <b>" .. U.Esc(e and e.Name or "Main") .. "</b>" .. (Prof.LinkOf() and "  ·  always" or "")
	App.ProfLinkSet(Prof.LinkOf() ~= nil)
	if App.SetProfRow then pcall(App.SetProfRow) end
end
App.PageUpdate.Profiles = App.RefreshProfiles

--// ----------------------------------------------------------
--// SETTINGS  (and what used to be About)
--// ----------------------------------------------------------
App.KeyBtns = {}
function App.KeyRow(parent, title, key, order)
	local _, slot = K.Row(parent, title, nil, order, 120)
	local b = K.Btn(slot, Cfg[key], nil, function(btn)
		if App.Binding and App.Binding.Btn == btn then
			App.Binding = nil
			btn.Text = Cfg[key]
			return
		end
		if App.Binding then pcall(function() App.Binding.Btn.Text = Cfg[App.Binding.Key] end) end
		App.Binding = { Key = key, Btn = btn, At = os.clock() }
		btn.Text = "Press a key..."
	end, 116)
	App.KeyBtns[key] = b
end
do
	local p = App.NewPage("Settings", "Settings", "Saved as you change them  ·  v" .. VERSION)
	local sc = p.Scroll
	-- profile
	local pr = K.Card(sc, "Profile", 1)
	local _, pslot, ptitle = K.Row(pr, "", "Each profile keeps its own settings.", 1, 80)
	K.Btn(pslot, "Profiles", nil, function() App.Go("Profiles") end, 76)
	function App.SetProfRow()
		local e = Prof.Get()
		ptitle.Text = "In use: " .. (e and e.Name or "Main")
	end
	App.SetProfRow()

	-- the panel
	local look = K.Card(sc, "Panel", 2)
	K.Label(look, "Side of the screen", 1)
	K.Choice(look, { "Left", "Right" }, Cfg.Dock == "Left" and "Left" or "Right", function(v)
		Cfg.Dock = v
		Store.Save()
		P.Place(false)
		App.Flash("The panel is on the " .. string.lower(v) .. " now", T.Sub)
	end, 2)
	K.Label(look, "Size", 3)
	local SIZES = { ["90%"] = 0.9, ["100%"] = 1, ["110%"] = 1.1, ["125%"] = 1.25 }
	local cur = "100%"
	for k, v in pairs(SIZES) do if math.abs(v - (tonumber(Cfg.UIScale) or 1)) < 0.01 then cur = k end end
	K.Choice(look, { "90%", "100%", "110%", "125%" }, cur, function(v)
		Cfg.UIScale = SIZES[v] or 1
		Store.Save()
		P.Place(false)
	end, 4)
	K.Label(look, "Accent colour", 5)
	local sw = K.Flow(look, 6, 10)
	App.Swatches = {}
	for i, a in ipairs(T.ACCENTS) do
		local b = U.Text({ Class = "TextButton", Parent = sw, Text = "", BackgroundColor3 = a[2], BackgroundTransparency = 0, Size = UDim2.fromOffset(28, 28), LayoutOrder = i })
		U.Corner(ROUND).Parent = b
		local ring = U.Stroke(1, T.White, 2.5)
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
	Theme.Paint(sw, function()
		for name, ring in pairs(App.Swatches) do ring.Transparency = name == T.AccentName and 0 or 1 end
	end)
	K.Option(look, "Tower pictures", "Each tower's picture instead of its letters. Downloaded once.", "TowerPics", 7, function()
		App.PlayersSig = nil
		App.ABSig = nil
		pcall(App.RenderLoadout)
	end)
	K.Option(look, "Notifications while hidden", "Pop-ups like \"Replaced EDJ\" even when Eleven is hidden.", "Toasts", 8)
	K.Option(look, "Run in the lobby", "Guides, macros and settings in the lobby. Off: Eleven waits for a match.", "LobbyWindow", 9)

	-- tags and glow on your towers
	local world = K.Card(sc, "On your towers", 3)
	K.Option(world, "Name tags", "A tag over each tower: its name, level, hash, and a ring that shows its health.", "Tags", 1, function() pcall(App.WorldRefresh) end)
	K.Option(world, "Outlines", "Traces each tower in its hash colour.", "Glow", 2, function() pcall(App.WorldRefresh) end)
	K.Option(world, "Tags always", "Keep the tags up with the panel closed or tucked away. Off: only while the panel is open.", "TagsAlways", 3, function() pcall(App.WorldRefresh) end)
	K.Option(world, "Outlines always", "Keep the outlines up with the panel closed or tucked away. Off: only while the panel is open.", "GlowAlways", 4, function() pcall(App.WorldRefresh) end)
	K.Para(world, "The tower you pick or point at in the panel always lights up. Roblox draws at most 31 outlines at once; the nearest get them.", T.Muted, 5)

	-- keys
	local keys = K.Card(sc, "Keyboard", 4)
	App.KeyRow(keys, "Show / hide Eleven", "ToggleKey", 1)
	App.KeyRow(keys, "Quit Eleven", "UnloadKey", 2)
	local _, eslot = K.Row(keys, "Close the drawer, a pick or the camera", nil, 3, 60)
	local _, bslot = K.Row(keys, "Tuck Eleven away", "Press the 11 bookmark above the tabs. Press it again to bring Eleven back.", 4, 60)
	K.Tag(bslot, "11", T.Accent)
	K.Tag(eslot, "Esc", T.Sub)

	-- troubleshooting
	local det = K.Card(sc, "Troubleshooting", 5)
	K.Para(det, "Towers missing from the list? Try these in order.", T.Sub, 1)
	local acts = K.Flow(det, 2, 4)
	K.Btn(acts, "Pick a tower", "solid", function() App.BeginPick() end, nil, 1)
	K.Btn(acts, "Find tower list", nil, function() task.spawn(Hash.DeepScan) end, nil, 2)
	K.Btn(acts, "Rescan folders", nil, function() D.Scan() Reg.Dirty = true App.Flash("Folders rescanned", T.Sub) end, nil, 3)
	K.Option(det, "Log tower remotes", "Every place / upgrade / sell call goes to the console and the report.", "SpyLog", 3)
	K.Option(det, "Start again after a teleport", "Eleven starts by itself in your next match, even if auto-execute doesn't.", "LoadAfterTeleport", 4,
		function() if Cfg.LoadAfterTeleport then pcall(App.QueueTeleport) end end)
	local _, rslot = K.Row(det, "Copy report", "Everything Eleven sees, to send in. No account details.", 5, 80)
	K.Btn(rslot, "Copy", "solid", function() App.Report() end, 76)

	-- this executor and performance
	local about = K.Card(sc, "Eleven " .. VERSION, 6)
	local caps = K.Flow(about, 1, 4)
	local function cap(name, ok, order) K.Tag(caps, name .. (ok and "" or " · missing"), ok and T.Good or T.Bad, order) end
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
	K.KV(about, "Executor", U.Esc(exec), 2)
	App.AboutPerf = {
		Frame = K.KV(about, "Work per frame", "measuring...", 3),
		Share = K.KV(about, "Share of a 60 FPS frame", "", 4),
		Worst = K.KV(about, "Slowest moment", "", 5),
		Sent = K.KV(about, "Requests to the game", "", 6),
	}
	K.Para(about, "Requests are placements, upgrades, abilities and votes. Eleven sends nothing else.", T.Muted, 7)

	-- reset
	local reset = K.Card(sc, "Reset", 7)
	local _, xslot = K.Row(reset, "Reset all settings", "Press twice. What Eleven learned about placing is kept.", 1, 80)
	K.Btn(xslot, "Reset", "danger", function(b)
		if not K.Armed(b, "Reset", "Sure?") then return end
		local keep = Cfg.PlaceFormat
		for k, v in pairs(DEFAULTS) do Cfg[k] = type(v) == "table" and table.clone(v) or v end
		Cfg.PlaceFormat = keep
		Cfg.Page = "Settings"
		Store.Save()
		Store.Flush()
		App.Flash("Settings reset - reloading the look", T.Good)
		task.defer(App.Rebuild)
	end, 76)
end
App.PageUpdate.Settings = function()
	local p = Perf.Summary()
	if p.Secs < 2 then return end
	local share = p.PerFrame / (1000 / 60) * 100
	App.AboutPerf.Frame.Text = string.format("%.2f ms", p.PerFrame)
	App.AboutPerf.Share.Text = string.format("%.1f%%", share)
	App.AboutPerf.Share.TextColor3 = share < 3 and T.Good or (share < 10 and T.Warn or T.Bad)
	App.AboutPerf.Worst.Text = string.format("%.1f ms", p.Worst)
	App.AboutPerf.Sent.Text = p.Sent == 0 and "none" or tostring(p.Sent)
end

--// ----------------------------------------------------------
--// NOTIFICATIONS  (stack down from the top, next to the panel)
--// ----------------------------------------------------------
App.ToastList = {}
App.TOAST_MAX = 4
App.ToastHolder = P.Scaled(U.Frame({ Name = "Toasts", Parent = App.ToastGui, Size = UDim2.fromOffset(App.FLOAT, 300) }))
U.List(DIR_V, 6).Parent = App.ToastHolder
P.Float(App.ToastHolder, false, function()
	local y = 0
	if App.Prompt and App.Prompt.Visible then y += App.Prompt.AbsoluteSize.Y + 6 end
	return y
end)
function App.DropToast(t)
	local i = table.find(App.ToastList, t)
	if not i then return end
	table.remove(App.ToastList, i)
	U.Tween(t.F, 0.18, { BackgroundTransparency = 1 })
	for _, d in ipairs(t.F:GetDescendants()) do
		if d:IsA("TextLabel") then U.Tween(d, 0.18, { TextTransparency = 1 }) elseif d:IsA("Frame") then U.Tween(d, 0.18, { BackgroundTransparency = 1 }) end
	end
	task.delay(0.2, function() pcall(function() t.F:Destroy() end) end)
end
function App.Flash(text, col)
	if not Live.Alive or not App.ToastHolder or not App.ToastHolder.Parent then return end
	if not App.Visible and not Cfg.Toasts then return end
	col = col or T.Accent
	text = tostring(text)
	local top = App.ToastList[1]
	if top and top.Text == text then
		top.Token += 1
		local tok = top.Token
		top.Bar.Size = UDim2.new(1, 40, 0, 2)
		U.Tween(top.Bar, 4, { Size = UDim2.new(0, 0, 0, 2) }, Enum.EasingStyle.Linear)
		task.delay(4, function() if top.Token == tok then App.DropToast(top) end end)
		return
	end
	App.ToastOrder = (App.ToastOrder or 0) - 1
	local f = U.Frame({ Parent = App.ToastHolder, BackgroundColor3 = T.Tile, BackgroundTransparency = 0.02, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = AUTO_Y, LayoutOrder = App.ToastOrder })
	U.Corner(14).Parent = f
	U.Stroke(0.91).Parent = f
	U.Pad(13, 14, 14, 54).Parent = f
	-- a square in the notification's colour with a dot in it
	local sq = U.Frame({ Parent = f, BackgroundColor3 = col, BackgroundTransparency = 0.84, AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, -42, 0.5, 0), Size = UDim2.fromOffset(30, 30) })
	U.Corner(10).Parent = sq
	local core = U.Frame({ Parent = sq, BackgroundColor3 = col, BackgroundTransparency = 0, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(9, 9) })
	U.Corner(ROUND).Parent = core
	if App.IconSheet then
		core.Visible = false
		local kind = (col == T.Good and "check") or (col == T.Warn and "alert") or (col == T.Bad and "close") or "info"
		local _, paint = App.Icon(kind, sq, { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(14, 14) })
		paint(col)
	end
	U.Text({ Parent = f, Text = text, Font = T.Bold, TextSize = 12, TextColor3 = T.Text, TextWrapped = true, AutomaticSize = AUTO_Y, Size = UDim2.new(1, 0, 0, 15) })
	local bar = U.Frame({ Parent = f, BackgroundColor3 = col, BackgroundTransparency = 0.35, AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, -40, 1, 12), Size = UDim2.new(1, 40, 0, 2) })
	local t = { F = f, Text = text, Bar = bar, Token = 1 }
	table.insert(App.ToastList, 1, t)
	while #App.ToastList > App.TOAST_MAX do App.DropToast(App.ToastList[#App.ToastList]) end
	U.Tween(bar, 4, { Size = UDim2.new(0, 0, 0, 2) }, Enum.EasingStyle.Linear)
	task.delay(4, function() if t.Token == 1 then App.DropToast(t) end end)
end

--// ----------------------------------------------------------
--// PROMPT  (a strip over the notifications while you teach an aimed ability or pick a tower)
--// ----------------------------------------------------------
App.Prompt = P.Scaled(U.Frame({ Name = "Prompt", Parent = App.Root, BackgroundColor3 = T.Accent, BackgroundTransparency = 0.1, Size = UDim2.fromOffset(App.FLOAT, 0), AutomaticSize = AUTO_Y, Visible = false, ZIndex = 8 }))
U.Corner(18).Parent = App.Prompt
U.Pad(12, 14, 12, 16).Parent = App.Prompt
Theme.Bind(App.Prompt, "BackgroundColor3", function() return T.Accent end)
P.Float(App.Prompt, false, nil)
App.PromptText = U.Text({ Parent = App.Prompt, Text = "", Font = T.Bold, TextSize = 12, TextColor3 = T.White, TextWrapped = true, AutomaticSize = AUTO_Y, Size = UDim2.new(1, -76, 0, 14), ZIndex = 9 })
App.PromptBtn = U.Text({ Class = "TextButton", Parent = App.Prompt, Text = "Cancel", Font = T.Bold, TextSize = 11, TextColor3 = T.White, TextXAlignment = TX_CENTER, BackgroundColor3 = Color3.new(0, 0, 0),
	BackgroundTransparency = 0.75, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 0, 0.5, 0), Size = UDim2.fromOffset(68, 28), ZIndex = 9, TextTruncate = NO_CUT })
U.Corner(ROUND).Parent = App.PromptBtn
App.PromptBtn.MouseButton1Click:Connect(function()
	if App.Mode == "pick" then App.EndPick() end
	if AA.Teaching then
		local name = AA.Teaching.Name
		AA.StopTeach("cancelled")
		App.AimTaught(false, "Stopped teaching " .. tostring(name) .. ".")
	end
	pcall(App.UpdatePrompt)
end)
function App.UpdatePrompt()
	local text
	if App.Mode == "pick" then
		text = "Click one of your towers to pick it.  Esc cancels."
	elseif AA.Teaching then
		text = "Teaching " .. tostring(AA.Teaching.Name) .. ": use it on any " .. tostring(AA.Teaching.Tower or "of these towers") .. " and aim it where you normally would."
	end
	local was = App.Prompt.Visible
	App.Prompt.Visible = text ~= nil and App.Visible
	if text then App.PromptText.Text = text end
	if was ~= App.Prompt.Visible then P.PlaceFloats(false) end
end

--// ----------------------------------------------------------
--// GUIDE CARD  (while you follow a guide: the step to do now, and what's next; at the bottom, next to the panel)
--// ----------------------------------------------------------
App.GuideCard = P.Scaled(U.Frame({ Name = "Guide", Parent = App.Root, Size = UDim2.fromOffset(App.FLOAT, 0), AutomaticSize = AUTO_Y, Visible = false, ZIndex = 6 }))
P.Surface(App.GuideCard, 22)
U.Pad(14, 14, 14, 14).Parent = App.GuideCard
U.List(DIR_V, 8).Parent = App.GuideCard
P.Float(App.GuideCard, true)
do
	local c = App.GuideCard
	local head = U.Frame({ Parent = c, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 0 })
	App.GWName = U.Text({ Parent = head, Text = "", Font = T.Bold, TextSize = 13, TextColor3 = T.Text, Size = UDim2.new(1, -64, 0, 16) })
	App.GWCount = U.Text({ Parent = head, Text = "", Font = T.Mono, TextSize = 10, TextColor3 = T.Muted, Position = UDim2.fromOffset(0, 16), Size = UDim2.new(1, -64, 0, 13) })
	local function hbtn(text, x, cb)
		local b = U.Text({ Class = "TextButton", Parent = head, Text = text, Font = T.Bold, TextSize = 14, TextColor3 = T.Sub, TextXAlignment = TX_CENTER, BackgroundColor3 = T.White,
			BackgroundTransparency = 0.93, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, x, 0, 1), Size = UDim2.fromOffset(28, 28), TextTruncate = NO_CUT })
		U.Corner(ROUND).Parent = b
		b.MouseButton1Click:Connect(cb)
		return b
	end
	App.GWFold = hbtn("–", -32, function()
		App.GuideFolded = not App.GuideFolded
		App.GWDrawn = nil
		pcall(App.UpdateGuide)
	end)
	hbtn("×", 0, function()
		local g = GD.Run and GD.Run.G
		GD.End()
		App.GDSig = nil
		App.Flash(g and ("Stopped following " .. g.Name) or "Guide closed", T.Sub)
		pcall(App.UpdateGuide)
	end)
	App.SetGWProgress = K.Bar(c, { LayoutOrder = 1, Size = UDim2.new(1, 0, 0, 4) })
	App.GWLoad = K.Stack(c, 2, 4)
	App.GWIcons = K.Flow(App.GWLoad, 1, 4)
	App.GWLoadText = K.Para(App.GWLoad, "", T.Sub, 2)
	App.GWInfo = U.Text({ Parent = c, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Sub, RichText = true, Size = UDim2.new(1, 0, 0, 14), LayoutOrder = 3 })
	-- now: a block with a stripe in your accent colour
	App.GWNow = U.Frame({ Parent = c, BackgroundColor3 = T.Accent, BackgroundTransparency = 0.88, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = AUTO_Y, LayoutOrder = 4 })
	Theme.Bind(App.GWNow, "BackgroundColor3", function() return T.Accent end)
	U.Corner(16).Parent = App.GWNow
	U.Pad(12, 12, 12, 12).Parent = App.GWNow
	App.GWNowIcon = U.Frame({ Parent = App.GWNow, Size = UDim2.fromOffset(40, 40) })
	local txt = U.Frame({ Parent = App.GWNow, Position = UDim2.fromOffset(50, 0), Size = UDim2.new(1, -50, 0, 0), AutomaticSize = AUTO_Y })
	U.List(DIR_V, 2).Parent = txt
	App.GWNowWave = U.Text({ Parent = txt, Text = "", Font = T.Bold, TextSize = 10, TextColor3 = T.AccentHi, Size = UDim2.new(1, 0, 0, 12), LayoutOrder = 1 })
	App.GWNowText = U.Text({ Parent = txt, Text = "", Font = T.Bold, TextSize = 14, TextColor3 = T.Text, TextWrapped = true, AutomaticSize = AUTO_Y, Size = UDim2.new(1, 0, 0, 17), LayoutOrder = 2 })
	App.GWNowTip = U.Text({ Parent = txt, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Text, TextWrapped = true, AutomaticSize = AUTO_Y, Size = UDim2.new(1, 0, 0, 14), LayoutOrder = 3 })
	App.GWNowState = U.Text({ Parent = txt, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Sub, TextWrapped = true, AutomaticSize = AUTO_Y, Size = UDim2.new(1, 0, 0, 14), LayoutOrder = 4 })
	local btns = U.Frame({ Parent = c, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 5 })
	U.List(DIR_H, 6, AL_RIGHT, VA_CENTER).Parent = btns
	App.GWBack = K.Btn(btns, "Back", nil, function() GD.Back() pcall(App.UpdateGuide) end, 64, 1)
	App.GWNext = K.Btn(btns, "Next", "solid", function()
		local R = GD.Run
		if R and R.I > #R.G.Steps then
			GD.End()
			App.GDSig = nil
			App.Flash("Guide finished. Nice.", T.Good)
		else
			GD.Next()
		end
		pcall(App.UpdateGuide)
	end, 80, 2)
	App.GWNextL = K.Text(c, "Up next", 11, T.Muted, T.Font, 6, { Size = UDim2.new(1, 0, 0, 13) })
	App.GWList = K.Stack(c, 7, 3)
end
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
	App.GuideCard.Visible = R ~= nil and App.Visible
	if not R then App.GWDrawn = nil return end
	local folded = App.GuideFolded
	App.GWFold.Text = folded and "+" or "–"
	App.GWInfo.Visible = not folded
	local g = R.G
	local n = #g.Steps
	local done = R.I > n
	App.GWName.Text = g.Name
	App.GWCount.Text = done and "DONE" or ("STEP " .. R.I .. " / " .. n)
	App.SetGWProgress(n > 0 and math.min(R.I - 1, n) / n or 0)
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
		if d.Cash ~= nil then table.insert(bits, "<b>$" .. U.Short(d.Cash) .. "</b>") end
	else
		table.insert(bits, "Lobby")
	end
	App.GWInfo.Text = table.concat(bits, sep)
	local check, missing = GD.LoadoutCheck(g)
	local showLoad = #check > 0 and (Live.Lobby or R.I <= 1 or (missing or 0) > 0) and not folded
	App.GWLoad.Visible = showLoad
	local sig = table.concat({ tostring(R.Rev or 0), R.I, tostring(g.Updated), tostring(missing), tostring(showLoad), tostring(Live.Lobby), tostring(folded) }, "|")
	if sig ~= App.GWDrawn then
		App.GWDrawn = sig
		K.Clear(App.GWIcons)
		local miss, names = {}, {}
		for i, x in ipairs(check) do
			local f = U.Frame({ Parent = App.GWIcons, Size = UDim2.fromOffset(24, 24), LayoutOrder = i })
			App.TowerIcon(f, x.Name, 24, nil, x.Have == false)
			table.insert(names, x.Name)
			if x.Have == false then table.insert(miss, x.Name) end
		end
		if missing == nil then
			App.GWLoadText.Text = "Needs: " .. table.concat(names, ", ")
			App.GWLoadText.TextColor3 = T.Sub
		elseif #miss > 0 then
			App.GWLoadText.Text = "Not in your loadout: " .. table.concat(miss, ", ")
			App.GWLoadText.TextColor3 = T.Warn
		else
			App.GWLoadText.Text = "Your loadout has every tower it needs"
			App.GWLoadText.TextColor3 = T.Good
		end
		K.Clear(App.GWNowIcon)
		local s = g.Steps[R.I]
		if done then
			App.GWNowWave.Text = "FINISHED"
			App.GWNowText.Text = "Every step is done"
			App.GWNowTip.Text = "Press End to close the guide."
			App.GWNowTip.Visible = true
			U.Avatar(App.GWNowIcon, "✓", T.Good, 40)
			App.GWNext.Text = "End"
		else
			App.GWNowWave.Text = s.Wave and ("WAVE " .. s.Wave) or ("STEP " .. R.I)
			App.GWNowText.Text = GD.Describe(s)
			App.GWNowTip.Text = s.Tip or ""
			App.GWNowTip.Visible = s.Tip ~= nil
			if s.Tower then App.TowerIcon(App.GWNowIcon, s.Tower, 40)
			else U.Avatar(App.GWNowIcon, s.K == "note" and "i" or "!", T.Accent, 40) end
			App.GWNext.Text = "Next"
		end
		App.GWBack.Visible = R.I > 1
		K.Clear(App.GWList)
		local shown = 0
		for i = R.I + 1, math.min(n, R.I + 3) do
			local x = g.Steps[i]
			shown += 1
			local r = U.Frame({ Parent = App.GWList, Size = UDim2.new(1, 0, 0, 20), LayoutOrder = i })
			if x.Tower then App.TowerIcon(r, x.Tower, 18, { Position = UDim2.fromOffset(0, 1) }) end
			U.Text({ Parent = r, Text = (x.Wave and ("W" .. x.Wave .. "  ") or "") .. GD.Describe(x), Font = T.Font, TextSize = 11, TextColor3 = T.Sub, Position = UDim2.fromOffset(24, 0), Size = UDim2.new(1, -24, 1, 0) })
		end
		App.GWNextL.Visible = shown > 0 and not folded
		App.GWList.Visible = shown > 0 and not folded
		if R.MovedAt and os.clock() - R.MovedAt < 1 then
			App.GWNow.BackgroundTransparency = 0.55
			U.Tween(App.GWNow, 0.6, { BackgroundTransparency = 0.88 })
		end
	end
	if not done then
		local text, col = App.GuideState(g.Steps[R.I])
		App.GWNowState.Text = text
		App.GWNowState.TextColor3 = col
		App.GWNowState.Visible = true
	else
		App.GWNowState.Visible = false
	end
end

--// ==========================================================
--// ON YOUR TOWERS: name tags + outlines
--// A tag is a round pill over the tower with a point down to it, like a speech bubble. On its left a disc in the
--// tower's hash colour with its initials; the ring around the disc is its health (green, amber, red). Then its name
--// and level, and its hash under them. The outline traces the tower in its hash colour; the tower you pick or
--// point at in the panel gets a soft fill and a white edge, and its tag gets a ring in its colour.
--// They show while the panel is open, or all the time with the "always" settings.
--// ==========================================================
function App.Adornee(m)
	if m:IsA("BasePart") then return m end
	return m.PrimaryPart or m:FindFirstChildWhichIsA("BasePart", true)
end
function App.TagsOn() return Cfg.Tags and (Cfg.TagsAlways or (App.Visible and App.Open)) end
function App.GlowOn() return Cfg.Glow and (Cfg.GlowAlways or (App.Visible and App.Open)) end
function App.Hot(m) return App.Visible and App.Open and (App.Sel == m or App.Hover == m) end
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
		t.Init = U.Text({ Parent = t.Disc, Font = T.Black, TextSize = 10, TextColor3 = T.White, TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.fromScale(1, 1), TextTruncate = Enum.TextTruncate.None })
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
-- show / hide the tags and outlines after a setting or the panel changed
function App.WorldRefresh()
	Reg.Dirty = true
	pcall(App.Sync)
end

--// ==========================================================
--// SYNC  (the tower list -> the Towers section, tags, outlines)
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
	if Live.Lobby then return end
	App.Frame += 1
	local shown, rows = {}, {}
	local total, mine, hashed = 0, 0, 0
	for _, e in ipairs(Reg.List) do
		if not e.Blocked then
			total += 1
			if e.Mine then   -- only your own towers are listed, tagged and outlined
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
	-- outlines (Roblox draws 31 at most): the picked and pointed-at first, then the nearest
	local camPos = workspace.CurrentCamera and workspace.CurrentCamera.CFrame.Position
	local dist = {}
	for _, e in ipairs(shown) do
		local p = camPos and D.Pivot(e.M)
		dist[e] = p and (p - camPos).Magnitude or math.huge
	end
	local ranked = table.clone(shown)
	local function prio(e) return (e.M == App.Sel and 0) or (e.M == App.Hover and 1) or 2 end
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
	-- the list (pooled rows), only while the Towers section is on screen
	local listShown = App.Visible and App.Open and Cfg.Page == "Towers" and App.PT and not App.TDetail.Visible
	App.RowsStale = not listShown
	if listShown then
		for i, e in ipairs(rows) do
			local r = App.Rows[i]
			if not r then
				r = App.NewRow()
				App.Rows[i] = r
				r.Btn.Parent = App.Rows.List
			end
			r.Btn.Visible = true
			App.FillRow(r, e, i)
		end
		for i = #rows + 1, #App.Rows do
			App.Rows[i].Btn.Visible = false
			App.Rows[i].Model = nil
			App.Rows[i].Entry = nil
		end
		App.TEmpty.Visible = #rows == 0
		if #rows == 0 and mine > 0 then
			App.TEmpty.Text = "No towers match \"" .. App.Search.Text .. "\". Try a name, or a hash like #101."
		elseif #rows == 0 and total > 0 then
			App.TEmpty.Text = "None of the towers on the map are yours yet. Place one and it shows up here."
		elseif #rows == 0 then
			App.TEmpty.Text = "No towers yet. Nothing after placing one? Settings > Find tower list."
		end
	end
	App.SetSub("Towers", string.format("%s placed  ·  %d with a hash", mine, hashed))
	App.NavMark("Towers", mine > 0 and tostring(mine) or nil, T.Sub)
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
			if App.TDetail.Visible then App.RenderInspector(e) end
		end
	end
end

--// ==========================================================
--// CAMERA + PICK
--// ==========================================================
function App.Focus(m)
	local part = m and App.Adornee(m)
	local cam = workspace.CurrentCamera
	if part and cam then
		App.Focused = m
		cam.CameraSubject = part
		App.Flash("Camera on " .. (App.SelEntry and App.SelEntry.Name or m.Name) .. ". Esc brings it back.", T.Accent)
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
-- pick a tower in the world: the drawer gets out of the way meanwhile
function App.BeginPick()
	App.Mode = "pick"
	App.PickClosed = App.Open
	if App.Open then App.SetOpen(false) end
	pcall(App.UpdatePrompt)
end
function App.EndPick()
	App.Mode = nil
	if App.PickClosed then App.SetOpen(true) end
	App.PickClosed = nil
	pcall(App.UpdatePrompt)
end

--// ==========================================================
--// REPORT / VISIBILITY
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
	table.insert(out, string.format("PICTURES  on=%s  can=%s  downloaded=%d  failed=%d", tostring(Cfg.TowerPics), tostring(App.ImgCan()), App.Img.Got, App.Img.Failed))
	table.insert(out, string.format("MACRO  recording=%s  saved=%d  as-guides=%d  place-call=%s  sell-call=%s", tostring(SR.Recording), #SR.Saved, App.MacroGuides(),
		AR.Tpl and "learned" or (AR.DefaultTpl() and "default" or "none"), AR.SellTpl and "learned" or (AR.SellCall() and "default" or "none")))
	if SR.Rec then table.insert(out, string.format("  recording %s: %d steps, %d waiting to match", tostring(SR.Rec.Map), #SR.Rec.Steps, #SR.Pending)) end
	do
		GD.Load()
		local R = GD.Run
		table.insert(out, string.format("GUIDES  saved=%d  following=%s", #GD.List, R and (R.G.Name .. " step " .. R.I .. " of " .. #R.G.Steps) or "-"))
		table.insert(out, string.format("PANEL  dock=%s  open=%s  shown=%s  page=%s  size=%s  tags=%s%s  outline=%s%s", tostring(Cfg.Dock), tostring(App.Open), tostring(App.Visible),
			tostring(Cfg.Page), tostring(Cfg.UIScale), tostring(Cfg.Tags), Cfg.TagsAlways and " (always)" or "", tostring(Cfg.Glow), Cfg.GlowAlways and " (always)" or ""))
		table.insert(out, "ICONS  " .. (App.IconSheet and ("loaded " .. tostring(App.IconSheet)) or (App.IconLoading and "loading") or ("drawn instead: " .. tostring(App.IconWhy or "unknown")))
			.. "  tucked=" .. tostring(App.Tucked))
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
function App.SetVisible(v)
	App.Visible = v and true or false
	App.Root.Enabled = App.Visible
	P.Place(false)
	pcall(App.UpdateGuide)
	pcall(App.UpdatePrompt)
	pcall(App.WorldRefresh)
	if App.Visible and App.Open and App.PageUpdate[Cfg.Page] then U.Safe("page", App.PageUpdate[Cfg.Page]) end
end
function App.ToggleWindow() App.SetVisible(not App.Visible) end
-- after "Reset all settings": apply the defaults to everything that shows
function App.Rebuild()
	T.SetAccent(Cfg.Accent)
	Theme.Apply()
	for key, sets in pairs(App.Switches) do for _, set in ipairs(sets) do pcall(set, Cfg[key]) end end
	for k, b in pairs(App.KeyBtns) do b.Text = Cfg[k] end
	P.Place(false)
	App.Show(Cfg.Page)
	pcall(App.WorldRefresh)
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
		if App.Mode then
			App.EndPick()
			App.Flash("Pick cancelled", T.Sub)
		elseif App.Focused then
			App.Unfocus()
		elseif App.Sel and App.Open and Cfg.Page == "Towers" then
			App.CloseInspector()
		elseif App.Open and not gp then
			App.SetOpen(false)
		end
		return
	end
	if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
		if App.Mode == "pick" then
			if App.OverEleven(Vector2.new(input.Position.X, input.Position.Y)) then return end
			local m = App.RayHit()
			App.PickClosed = nil
			App.EndPick()
			if m then
				if not App.Visible then App.SetVisible(true) end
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
-- the marks over the rail's sections
function App.UpdateMarks()
	if not Live.Lobby then
		App.NavMark("Replace", (Cfg.AutoReplace and #AR.Queue > 0) and tostring(#AR.Queue) or (Cfg.AutoReplace and "●" or nil), (Cfg.AutoReplace and #AR.Queue > 0) and T.Warn or T.Good)
		App.NavMark("Abilities", Cfg.AutoAbility and "●" or nil, T.Good)
		App.NavMark("Queue", #UQ.List > 0 and tostring(#UQ.List) or nil, Cfg.UpgradeQueue and T.AccentHi or T.Muted)
		App.NavMark("Match", tostring(#S.Players:GetPlayers()), T.Sub)
	end
	App.NavMark("Guides", GD.Run and "●" or nil, T.Good)
	App.NavMark("Macro", SR.Recording and "REC" or nil, T.Bad)
end
function App.Tick()
	local now = os.clock()
	local okT, wave, cash, hp, max = pcall(Tele.Read)
	local exact = AR.GameCash()
	if exact then cash = exact end
	App.Data = { Wave = okT and wave or nil, Cash = (okT or exact) and cash or nil, Hp = okT and hp or nil, Max = okT and max or nil }
	if #App.Goals > 0 then U.Safe("cash goals", App.CheckGoals, exact or App.Data.Cash) end
	local okRl, errRl = pcall(App.UpdateRail)
	if not okRl then Con.Log("WARN", "rail: " .. tostring(errRl)) end
	local okAB, errAB = pcall(AB.Step)
	if not okAB then Con.Log("WARN", "auto-ability: " .. tostring(errAB)) end
	-- the section that's open
	if App.Visible and App.Open then
		local fn = App.PageUpdate[Cfg.Page]
		if fn then
			local ok, err = pcall(fn)
			if not ok then Con.Log("WARN", "page " .. tostring(Cfg.Page) .. ": " .. tostring(err)) end
		end
	end
	pcall(App.UpdateMarks)
	pcall(App.UpdatePrompt)
	pcall(SR.MapStep)
	pcall(GD.Step)
	local okG, errG = pcall(App.UpdateGuide)
	if not okG then Con.Log("WARN", "guide card: " .. tostring(errG)) end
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
	-- loadout: rescan now and then (sooner while it hasn't been found)
	if now - AR.LoadoutScanAt > (AR.LoadoutFrom == "not found yet" and 30 or 120) then task.spawn(AR.ScanLoadout) end
	if now - App.T.Prune > 30 then
		App.T.Prune = now
		Theme.Prune()
	end
end
function App.LobbyTick()
	App.Data = {}
	if App.Visible and App.Open then
		local fn = App.PageUpdate[Cfg.Page]
		if fn then
			local ok, err = pcall(fn)
			if not ok then Con.Log("WARN", "page " .. tostring(Cfg.Page) .. ": " .. tostring(err)) end
		end
	end
	pcall(App.UpdateMarks)
	local okG, errG = pcall(App.UpdateGuide)
	if not okG then Con.Log("WARN", "guide card: " .. tostring(errG)) end
	local now = os.clock()
	if now - App.T.Prune > 30 then
		App.T.Prune = now
		Theme.Prune()
	end
end
function App.Beat()
	local now = os.clock()
	if Live.Lobby then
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
		for _, t in pairs(App.Tags) do pcall(function() t.Gui:Destroy() end) end
		for _, g in ipairs({ App.Root, App.ToastGui, App.World }) do pcall(function() g:Destroy() end) end
		print("[Eleven] unloaded")
	end,
	Hash = Hash, Registry = Reg, Containers = D.Containers, Version = VERSION, AR = AR, AB = AB, AA = AA, App = App, Con = Con, Cfg = Cfg, Tele = Tele, D = D, UQ = UQ, SR = SR, VS = VS, RC = RC, GD = GD,
}

App.Root.Parent = App.Host
App.ToastGui.Parent = App.Host
App.World.Parent = App.Host
pcall(App.RenderProfiles)
App.Show(Cfg.Page)
App.Open = (Cfg.PanelOpen and not App.Tucked) and true or false
P.Place(false)
pcall(App.UpdateRail)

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
	pcall(App.LobbyTick)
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
-- the tabs and the bookmark slide in from the screen edge
if not App.Tucked then
	local right = P.Right()
	local slide = { { P.Mark, 0 }, { P.Tabs, 0.06 } }
	for _, f in ipairs(P.Shades.Mark) do table.insert(slide, { f, 0 }) end
	for _, x in ipairs(slide) do
		local g = x[1]
		local final = g.Position
		g.Position = final + UDim2.fromOffset(right and 90 or -90, 0)
		task.delay(x[2], function() U.Tween(g, 0.5, { Position = final }, Enum.EasingStyle.Quint) end)
	end
end
task.delay(0.9, function()
	if not Live.Alive then return end
	local okR, resumed = pcall(GD.Resume)
	if okR and resumed and GD.Run then
		pcall(App.UpdateGuide)
		if not Live.Lobby and GD.Run.I == 1 then App.Flash("Following " .. GD.Run.G.Name .. ". The guide card shows the first step.", T.Good) end
	end
end)
task.delay(0.6, function()
	if Live.Restarted then
		local e = Prof.Get()
		App.Flash("Now using the profile " .. (e and e.Name or "Main") .. ".", T.Good)
	else
		App.Flash("Eleven " .. VERSION .. " is ready. Click 11 to open the panel; " .. Cfg.ToggleKey .. " hides it all.", T.Good)
	end
end)
if not Live.Lobby then
	task.delay(1.5, function() if Live.Alive then Hash.DeepScan(true) end end)
	task.spawn(function() if Live.Alive then AR.ScanLoadout() end end)
	task.spawn(UQ.Loop)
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
