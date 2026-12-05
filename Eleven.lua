--[[
	Eleven   -   hash-aware tower HUD for Tower Defense X  (macOS-style window)

	How the list works (stateless - nothing is "bound" to a model, so nothing can be lost):
	  1. Once, Eleven finds the GAME'S OWN tower list: a GetTowers()-style module function,
	     or (via getgc) the table the client keeps its tower objects in.
	  2. Every refresh it reads that list again from scratch: each tower object gives its
	     hash, its current model, its level and whether it's yours.
	  3. Tower folders found by name / by the list are read the same way as a fallback.
	  4. The result is filtered automatically: only your own towers are shown, plus search.
	An upgrade that swaps a model simply appears as the new model on the next refresh.
	If the game rebuilds its list (new match), Eleven finds it again by itself.

	Remote logging is optional (Settings) and off by default.
	Auto-replace (Settings, off by default): a tower of yours that DIES is placed again on the same
	spot; one you SELL is never replaced. It copies your own last placement call, so place one
	tower by hand after loading Eleven. With "Re-upgrade" on, the new tower is upgraded back to the
	old level along the same paths you used (your upgrade clicks are remembered per tower).

	Controls:  RightShift = hide/show    End = unload    red light (click twice) = unload
	           yellow = minimise    green = zoom    drag the title area to move    Esc = cancel / unfocus
]]

local VERSION = "0.7.0-alpha"   -- bump on every release (major.minor.patch[-alpha|-beta]) and note it in the README changelog
local G = (typeof(getgenv) == "function" and getgenv()) or _G
if G.Eleven and G.Eleven.Unload then pcall(G.Eleven.Unload) end
if G.PrismHolo and G.PrismHolo.Unload then pcall(G.PrismHolo.Unload) end  -- old name

-- started from auto-execute or right after a teleport, the game (and you) may not exist yet: wait.
-- Without this LocalPlayer is nil and everything that asks "is this tower mine?" breaks.
if not game:IsLoaded() then game.Loaded:Wait() end
local S = setmetatable({}, { __index = function(t, k) local s = game:GetService(k) rawset(t, k, s) return s end })
while not S.Players.LocalPlayer do S.Players:GetPropertyChangedSignal("LocalPlayer"):Wait() end
local LP = S.Players.LocalPlayer
local Live = { Conns = {}, Alive = true }
local Con, Hash, D, Reg, Tele, App, AR, AB = {}, {}, {}, {}, {}, {}, {}, {}
local function On(sig, fn) local c = sig:Connect(fn) table.insert(Live.Conns, c) return c end

--// ==========================================================
--// CONFIG
--// ==========================================================
local Cfg = {
	ToggleKey = "RightShift", UnloadKey = "End", Tags = true, Glow = true, SpyLog = false, AutoReplace = false, ReUpgrade = true, ReplaceSold = false, WaveSource = false, PlaceFormat = false, AutoAbility = false, AbilityOff = {}, StatusHud = true, HudPos = false,
	ARSkip = {}, LoadoutExtra = {},
	Pinned = false, WinPos = false, Page = "Towers",
}
local Store = { File = "Eleven.json", OldFile = "PrismHolo.json" }
Store.Can = typeof(writefile) == "function" and typeof(readfile) == "function" and typeof(isfile) == "function"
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
	pcall(function()
		local file = isfile(Store.File) and Store.File or (isfile(Store.OldFile) and Store.OldFile)
		if file then
			for k, v in pairs(S.HttpService:JSONDecode(readfile(file))) do
				if Cfg[k] ~= nil then Cfg[k] = v end
			end
		end
	end)
end
function Store.Save()
	if Store.Can then pcall(function() writefile(Store.File, S.HttpService:JSONEncode(Cfg)) end) end
end
Store.Load()

--// ==========================================================
--// THEME  -  dark holographic glass
--// ==========================================================
local T = {
	Ink = Color3.fromRGB(7, 8, 14),
	Text = Color3.fromRGB(240, 243, 255),
	Dim = Color3.fromRGB(150, 156, 190),
	Faint = Color3.fromRGB(92, 98, 130),
	Good = Color3.fromRGB(110, 245, 175),
	Warn = Color3.fromRGB(255, 205, 95),
	Bad = Color3.fromRGB(255, 95, 125),
	Cyan = Color3.fromRGB(90, 225, 255),
	Violet = Color3.fromRGB(190, 140, 255),
	Font = Enum.Font.GothamMedium,
	Bold = Enum.Font.GothamBold,
	Black = Enum.Font.GothamBlack,
	Mono = Enum.Font.Code,
}
function T.Rainbow(sat, val)
	local k = {}
	for i = 0, 6 do k[#k + 1] = ColorSequenceKeypoint.new(i / 6, Color3.fromHSV((i / 6) % 1, sat or 0.55, val or 1)) end
	return ColorSequence.new(k)
end
-- every hash maps to its own hue (golden-ratio spacing keeps neighbours distinct)
function T.HashColor(h)
	if h == nil then return Color3.fromRGB(120, 126, 160) end
	local n = tonumber(h)
	if not n then
		n = 0
		local s = tostring(h)
		for i = 1, #s do n = (n * 31 + string.byte(s, i)) % 1000003 end
	end
	return Color3.fromHSV((n * 0.61803398875) % 1, 0.58, 1)
end
do -- prefer Roblox's Builder Sans (closest to SF Pro); fall back to Gotham on older clients
	local function pick(name, fallback)
		local ok, f = pcall(function() return Enum.Font[name] end)
		return (ok and f) or fallback
	end
	T.Regular = pick("BuilderSans", Enum.Font.Gotham)
	T.Font = pick("BuilderSansMedium", T.Font)
	T.Bold = pick("BuilderSansBold", T.Bold)
	T.Black = pick("BuilderSansExtraBold", T.Black)
	T.Mono = pick("RobotoMono", T.Mono)
end
function T.Hex(c) return string.format("#%02X%02X%02X", math.floor(c.R * 255), math.floor(c.G * 255), math.floor(c.B * 255)) end

--// ==========================================================
--// UI HELPERS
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
function U.Corner(r) return U.New("UICorner", { CornerRadius = typeof(r) == "UDim" and r or UDim.new(0, r or 12) }) end
function U.Stroke(tr, col, th)
	return U.New("UIStroke", { Color = col or Color3.new(1, 1, 1), Transparency = tr or 0.86, Thickness = th or 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border })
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
	props.Font = props.Font or T.Font
	props.TextColor3 = props.TextColor3 or T.Text
	props.TextSize = props.TextSize or 13
	props.TextXAlignment = props.TextXAlignment or Enum.TextXAlignment.Left
	if props.TextTruncate == nil and not props.TextWrapped and not props.AutomaticSize then props.TextTruncate = Enum.TextTruncate.AtEnd end
	if class == "TextButton" then props.AutoButtonColor = false end
	return U.New(class, props)
end
function U.Tween(o, t, p, style)
	local tw = S.TweenService:Create(o, TweenInfo.new(t, style or Enum.EasingStyle.Quint, Enum.EasingDirection.Out), p)
	tw:Play()
	return tw
end
-- Glass slab: tinted body gradient, sheen fade and a light-catching rim
function U.Glass(props, radius)
	local class = props.Class or "Frame"
	props.Class = nil
	props.BackgroundColor3 = Color3.new(1, 1, 1)
	props.BackgroundTransparency = props.BackgroundTransparency or 0.16
	props.BorderSizePixel = 0
	if class == "TextButton" then props.AutoButtonColor = false props.Text = props.Text or "" end
	local f = U.New(class, props)
	U.Corner(radius or 16).Parent = f
	U.New("UIGradient", {
		Rotation = 105,
		Color = ColorSequence.new(Color3.fromRGB(38, 42, 66), Color3.fromRGB(11, 12, 22)),
		Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0), NumberSequenceKeypoint.new(1, 0.1) }),
		Parent = f,
	})
	local rim = U.Stroke(0, Color3.new(1, 1, 1), 1)
	rim.Parent = f
	U.New("UIGradient", {
		Rotation = 45,
		Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.45), NumberSequenceKeypoint.new(0.45, 0.9), NumberSequenceKeypoint.new(1, 0.7) }),
		Parent = rim,
	})
	return f, rim
end
function U.Btn(parent, text, col, cb, width)
	col = col or T.Cyan
	local b = U.Text({
		Class = "TextButton", Parent = parent, Text = text, Font = T.Bold, TextSize = 12, TextColor3 = col,
		TextXAlignment = Enum.TextXAlignment.Center, BackgroundColor3 = col, BackgroundTransparency = 0.86,
		Size = UDim2.fromOffset(width or (#text * 7 + 26), 26),
	})
	U.Corner(UDim.new(1, 0)).Parent = b
	local st = U.Stroke(0.6, col, 1)
	st.Parent = b
	b.MouseEnter:Connect(function() U.Tween(b, 0.15, { BackgroundTransparency = 0.68 }) U.Tween(st, 0.15, { Transparency = 0.2 }) end)
	b.MouseLeave:Connect(function() U.Tween(b, 0.2, { BackgroundTransparency = 0.86 }) U.Tween(st, 0.2, { Transparency = 0.6 }) end)
	b.MouseButton1Click:Connect(function()
		U.Tween(b, 0.06, { BackgroundTransparency = 0.45 })
		task.delay(0.08, function() U.Tween(b, 0.25, { BackgroundTransparency = 0.86 }) end)
		local ok, err = pcall(cb, b)
		if not ok then Con.Log("WARN", "button '" .. text .. "' failed: " .. tostring(err)) end
	end)
	return b
end
function U.Short(n)
	n = tonumber(n)
	if not n then return "--" end
	local a = math.abs(n)
	if a >= 1e9 then return string.format("%.2fB", n / 1e9) end
	if a >= 1e6 then return string.format("%.2fM", n / 1e6) end
	if a >= 1e4 then return string.format("%.1fk", n / 1e3) end
	return tostring(math.floor(n + 0.5))
end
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
function U.Esc(s) return (string.gsub(tostring(s), "[<>&]", { ["<"] = "&lt;", [">"] = "&gt;", ["&"] = "&amp;" })) end
function U.Copy(s)
	local f = (typeof(setclipboard) == "function" and setclipboard) or (typeof(toclipboard) == "function" and toclipboard)
	if f then
		pcall(f, s)
		App.Flash("Copied to clipboard", T.Good)
	else
		print(s)
		App.Flash("No clipboard - printed to F9", T.Warn)
	end
end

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
Hash.WATCH = { "tower", "sell", "upgrade", "ability", "target", "query", "place" }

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
function Hash.Timed(secs, fn, ...)
	local args = table.pack(...)
	local res
	task.spawn(function() res = table.pack(pcall(fn, table.unpack(args, 1, args.n))) end)
	local t0 = os.clock()
	while not res and os.clock() - t0 < secs do task.wait(0.05) end
	if not res then return false, "timed out" end
	return table.unpack(res, 1, res.n)
end
function Hash.DeepScan(quiet)
	-- a scan that has been running for a minute is stuck: let a new one start
	if Hash.Scanning and os.clock() - Hash.LastDeep < 60 then return end
	Hash.Scanning = true
	Hash.LastDeep = os.clock()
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
				local ok, mod = Hash.Timed(3, require, m)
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
	if #Hash.Sources == 0 and typeof(getgc) == "function" then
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
	pcall(D.Scan)
	Reg.Dirty = true
	if not quiet then
		App.Flash(Hash.HasList() and "Found the game's tower list" or "No tower list found yet - place a tower and try again", Hash.HasList() and T.Good or T.Warn)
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
	G.ElevenSpy = function(remote, method, args, res)
		if not Hash.Watched(remote) then return end
		pcall(AR.OnRemote, remote, method, args)   -- sell / place bookkeeping for auto-replace
		if Cfg.SpyLog then Hash.OnRemote(remote, method, args, res) end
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
			local spy = G.ElevenSpy
			if spy then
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
		Con.Log("WARN", "remote log hook failed: " .. tostring(err))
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
	if not Hash.Scanning and now - Hash.LastDeep > 15 and (typeof(getgc) == "function" or #Hash.Sources == 0) then
		local lost = Hash.HasList() and next(snap) == nil and #list > 0
		local never = not Hash.HasList()
		if lost or never then task.spawn(Hash.DeepScan, true) end
	end
end

--// ==========================================================
--// TELEMETRY (wave / cash / base hp)
--// ==========================================================
Tele.Refs, Tele.LastScan = {}, -math.huge
Tele.VALUE_KEYS = {
	basehp = "Hp", basehealth = "Hp", corehealth = "Hp",
	maxbasehp = "Max", maxbasehealth = "Max", cash = "Cash", money = "Cash", gold = "Cash",
}
function Tele.Scan()
	Tele.LastScan = os.clock()
	local refs = {}
	for _, root in ipairs({ S.ReplicatedStorage, LP }) do
		for _, o in ipairs(root:GetDescendants()) do
			if o:IsA("ValueBase") then
				local k = Tele.VALUE_KEYS[string.lower(o.Name)]
				if k and not refs[k] then refs[k] = o end
			end
		end
	end
	local pg = LP:FindFirstChildOfClass("PlayerGui")
	if pg then
		for _, o in ipairs(pg:GetDescendants()) do
			if o:IsA("TextLabel") and o.Text ~= "" then
				local t = o.Text
				if not refs.CashLabel and string.match(t, "^%$%s*[%d,%.]+[kKmM]?$") then refs.CashLabel = o end
			end
		end
	end
	Tele.Refs = refs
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
		for _, o in ipairs(root:GetDescendants()) do
			if (o:IsA("IntValue") or o:IsA("NumberValue")) and Tele.WAVE_NAMES[string.lower(o.Name)] then
				table.insert(out, { Kind = "value", Inst = o, Label = o:GetFullName(), Get = function() return o.Value end })
			end
		end
	end
	for _, c in ipairs(workspace:GetChildren()) do
		if (c:IsA("IntValue") or c:IsA("NumberValue")) and Tele.WAVE_NAMES[string.lower(c.Name)] then
			table.insert(out, { Kind = "value", Inst = c, Label = c:GetFullName(), Get = function() return c.Value end })
		end
	end
	local pg = LP:FindFirstChildOfClass("PlayerGui")
	if pg then
		for _, o in ipairs(pg:GetDescendants()) do
			if (o:IsA("TextLabel") or o:IsA("TextButton")) and not o:IsDescendantOf(App.Root or o) and Tele.WaveFromText(o) then
				table.insert(out, { Kind = "screen", Inst = o, Label = o:GetFullName(), Get = function() return Tele.WaveFromText(o) end })
			end
		end
	end
	return out
end
function Tele.Wave()
	local now = os.clock()
	if now - Tele.WaveScan > 10 then
		Tele.WaveScan = now
		local ok, list = pcall(Tele.WaveCandidates)
		if ok then Tele.WaveCands = list end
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
function Tele.Read()
	local r = Tele.Refs
	if os.clock() - Tele.LastScan > ((r.Cash or r.CashLabel) and 30 or 6) then pcall(Tele.Scan) end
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
	local hp, max = tonumber(Tele.Val("Hp")), tonumber(Tele.Val("Max"))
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
function AR.Upgrade(h, path)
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
	return pcall(fn, t.Remote, table.unpack(args, 1, args.n))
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
		local ok, mod = Hash.Timed(3, require, m)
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
		local idx, done = 1, 0
		local job = { Name = q.Name, Why = "upgrading" }
		AR.UpJobs[job] = true
		App.Flash("Re-upgrading " .. q.Name, T.Accent)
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
				AR.Upgrade(h, path)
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
					idx += 1
					done += 1
					AR.Stats.Upgrades += 1
					local key = tostring(h)
					AR.Hist[key] = AR.Hist[key] or {}
					table.insert(AR.Hist[key], path)
				elseif can then
					job.Why = "the game didn't take the upgrade - trying again"
					task.wait(2)
				else
					job.Why = "waiting for cash"
					task.wait(3)                -- not enough cash yet: try again in a moment
				end
				end
			end
		end
		AR.UpJobs[job] = nil
		if done > 0 then
			Con.Log("HASH", string.format("re-upgraded %s (%d upgrade%s)", q.Name, done, done == 1 and "" or "s"))
			App.Flash("Re-upgraded " .. q.Name, T.Green)
		end
	end)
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
		end
		return
	end
	if string.find(l, "sell", 1, true) then
		if Hash.Looks(args[1]) then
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
		if first then Con.Log("INFO", "auto-replace learned the placement format from " .. remote.Name) end
		pcall(AR.SaveTpl)
		local raw = copy[posIdx]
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
	if not Cfg.AutoReplace then return end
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
		Since = os.clock(), Next = 0, Tries = 0, Before = k.Before or AR.Snapshot(), Old = k.M,
		Levels = AR.MaxLevels(AR.ParseLevel(k.Level), k.Target), Hist = hist and table.clone(hist) or nil,
	})
	Con.Log("PLACE", k.Name .. " " .. how .. " - queued for replacement")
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
	AR.Stats.Replaced += 1
	Con.Log("HASH", "replaced " .. q.Name .. (how and (" (" .. how .. ")") or ""))
	App.Flash("Replaced " .. q.Name, T.Green)
	AR.Reupgrade(q, e)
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
	return pcall(fn, r, table.unpack(args, 1, args.n))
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
		if not (Live.Alive and Cfg.AutoReplace) then return end
		q.Tries += 1
		local before = AR.Snapshot()
		local answered, okP, res = false, nil, nil
		task.spawn(function()
			okP, res = AR.Place(q)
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
	for _, o in ipairs(S.ReplicatedStorage:GetDescendants()) do
		if o:IsA("Folder") and string.match(string.lower(o.Name), "^towers?$") then
			local kids = o:GetChildren()
			if #kids >= 2 and #kids <= 300 then for _, c in ipairs(kids) do add(c.Name) end end
		end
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
		if b:IsA("GuiButton") and Tele.Visible(b) then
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
	AR.LoadoutBusy = true
	AR.LoadoutScanAt = os.clock()
	local known = AR.KnownNames()
	local names, from
	local okL, slots = pcall(AR.LoadoutFromSlots)
	if okL and slots then names, from = slots, "your loadout slots" end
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
			local aim = false
			for _, k in ipairs(AB.AIM_KEYS) do if rawget(ab, k) then aim = true break end end
			local name = rawget(ab, "DisplayName") or rawget(ab, "Name") or key
			table.insert(out, { Name = tostring(name), Ab = ab, Auto = not aim })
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
					g = { Key = key, Tower = e.Name, Name = a.Name, Auto = a.Auto, Items = {} }
					groups[key] = g
					table.insert(order, g)
				end
				table.insert(g.Items, a.Ab)
			end
		end
	end
	table.sort(order, function(a, b) return a.Key < b.Key end)
	return order
end
-- runs twice a second: fire every ready, affordable, allowed ability that needs no aiming
function AB.Step()
	if not Cfg.AutoAbility then return end
	for _, g in ipairs(AB.Collect()) do
		if g.Auto and AB.Allowed(g.Key) then
			for _, ab in ipairs(g.Items) do
				if not AB.Busy[ab] and AB.Ready(ab) then
					local okA, afford = pcall(function() return ab:CanAfford() end)
					if not okA and not AB.AffordErr then
						AB.AffordErr = true
						Con.Log("WARN", "auto-ability can't check ability cost: " .. tostring(afford))
					end
					if okA and afford then
						AB.Busy[ab] = true
						task.spawn(function()
							local ok, res = pcall(function() return ab:Use() end)
							if ok and res ~= false then
								AB.Used += 1
								Con.Log("INFO", "used " .. g.Name .. " (" .. g.Tower .. ")")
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
-- "ready" / "12s" / "needs aiming" for a group of the same ability
function AB.Status(g)
	if not g.Auto then return "needs aiming - use it yourself" end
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
--// macOS LOOK
--// ==========================================================
T.Win = Color3.fromRGB(29, 29, 31)
T.Side = Color3.fromRGB(40, 40, 44)
T.Pane = Color3.fromRGB(34, 34, 37)
T.Control = Color3.fromRGB(64, 64, 68)
T.ControlHi = Color3.fromRGB(78, 78, 83)
T.Field = Color3.fromRGB(48, 48, 52)
T.Label = Color3.fromRGB(236, 236, 242)
T.Sec = Color3.fromRGB(152, 152, 160)
T.Ter = Color3.fromRGB(102, 102, 108)
T.Accent = Color3.fromRGB(10, 132, 255)
T.Red = Color3.fromRGB(255, 95, 87)
T.Yellow = Color3.fromRGB(254, 188, 46)
T.Green = Color3.fromRGB(40, 200, 64)
T.White = Color3.new(1, 1, 1)

function U.Line(parent, vertical, props)
	props = props or {}
	props.Parent = parent
	props.BorderSizePixel = 0
	props.BackgroundColor3 = T.White
	props.BackgroundTransparency = props.BackgroundTransparency or 0.9
	props.Size = props.Size or (vertical and UDim2.new(0, 1, 1, 0) or UDim2.new(1, 0, 0, 1))
	return U.New("Frame", props)
end
function U.TextWidth(text, size, font)
	local ok, v = pcall(function() return S.TextService:GetTextSize(text, size, font, Vector2.new(1000, 100)).X end)
	return ok and v or #text * size * 0.55
end
function U.Safe(label, cb, ...)
	local ok, err = pcall(cb, ...)
	if not ok then Con.Log("WARN", label .. " failed: " .. tostring(err)) end
end
-- macOS push button: "accent" (blue), "danger" (red text) or default (grey)
function U.Push(parent, text, kind, cb, width)
	local bg = kind == "accent" and T.Accent or T.Control
	local b = U.Text({
		Class = "TextButton", Parent = parent, Text = text, Font = T.Font, TextSize = 13,
		TextColor3 = kind == "danger" and T.Red or T.White, TextXAlignment = Enum.TextXAlignment.Center,
		BackgroundColor3 = bg, BackgroundTransparency = 0, Size = UDim2.fromOffset(width or (U.TextWidth(text, 13, T.Font) + 26), 26),
	})
	U.Corner(6).Parent = b
	U.Stroke(kind == "accent" and 0.75 or 0.88, T.White, 1).Parent = b
	U.New("UIGradient", { Rotation = 90, Transparency = NumberSequence.new(0, 0.12), Parent = b })
	local hi = kind == "accent" and Color3.fromRGB(40, 150, 255) or T.ControlHi
	b.MouseEnter:Connect(function() U.Tween(b, 0.12, { BackgroundColor3 = hi }) end)
	b.MouseLeave:Connect(function() U.Tween(b, 0.18, { BackgroundColor3 = bg }) end)
	b.MouseButton1Down:Connect(function() b.BackgroundColor3 = bg:Lerp(Color3.new(0, 0, 0), 0.25) end)
	b.MouseButton1Up:Connect(function() b.BackgroundColor3 = hi end)
	b.MouseButton1Click:Connect(function() U.Safe("button '" .. text .. "'", cb, b) end)
	return b
end
-- macOS switch
function U.Switch(parent, on, cb)
	local sw = U.Text({ Class = "TextButton", Parent = parent, Text = "", BackgroundColor3 = T.Control, BackgroundTransparency = 0, Size = UDim2.fromOffset(38, 22) })
	U.Corner(UDim.new(1, 0)).Parent = sw
	U.Stroke(0.88, T.White, 1).Parent = sw
	local knob = U.New("Frame", { Parent = sw, BackgroundColor3 = T.White, Size = UDim2.fromOffset(18, 18), Position = UDim2.fromOffset(2, 2) }, { U.Corner(UDim.new(1, 0)) })
	local state = on
	local function paint(anim)
		local t = anim and 0.18 or 0
		U.Tween(sw, t, { BackgroundColor3 = state and T.Accent or T.Control })
		U.Tween(knob, t, { Position = UDim2.fromOffset(state and 18 or 2, 2) })
	end
	paint(false)
	sw.MouseButton1Click:Connect(function()
		state = not state
		paint(true)
		U.Safe("switch", cb, state)
	end)
	return function(v) state = v paint(true) end
end
-- macOS segmented control
function U.Segmented(parent, options, value, cb, width)
	local seg = U.New("Frame", { Parent = parent, BackgroundColor3 = Color3.fromRGB(52, 52, 56), Size = UDim2.fromOffset(width or 140, 26) }, { U.Corner(7), U.Pad(2, 2, 2, 2) })
	U.Stroke(0.9, T.White, 1).Parent = seg
	local list = U.List(Enum.FillDirection.Horizontal, 2)
	list.Parent = seg
	local btns = {}
	local function paint()
		for opt, b in pairs(btns) do
			local sel = opt == value
			b.BackgroundTransparency = sel and 0 or 1
			b.TextColor3 = sel and T.White or T.Sec
		end
	end
	for i, opt in ipairs(options) do
		local b = U.Text({
			Class = "TextButton", Parent = seg, Text = opt, Font = T.Font, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Center,
			BackgroundColor3 = Color3.fromRGB(100, 100, 106), Size = UDim2.new(1 / #options, -2, 1, 0), LayoutOrder = i,
		})
		U.Corner(5).Parent = b
		b.MouseButton1Click:Connect(function()
			value = opt
			paint()
			U.Safe("segment", cb, opt)
		end)
		btns[opt] = b
	end
	paint()
	return seg
end
-- macOS text field
function U.Field(parent, placeholder, width)
	local box = U.New("TextBox", {
		Parent = parent, Text = "", PlaceholderText = placeholder, PlaceholderColor3 = T.Ter, Font = T.Regular, TextSize = 13,
		TextColor3 = T.Label, TextXAlignment = Enum.TextXAlignment.Left, ClearTextOnFocus = false, BackgroundColor3 = T.Field,
		BackgroundTransparency = 0, Size = UDim2.fromOffset(width or 180, 26), ClipsDescendants = true,
	}, { U.Corner(6), U.Pad(0, 9, 0, 9) })
	local st = U.Stroke(0.88, T.White, 1)
	st.Parent = box
	box.Focused:Connect(function() U.Tween(st, 0.15, { Color = T.Accent, Transparency = 0.1, Thickness = 2 }) end)
	box.FocusLost:Connect(function() U.Tween(st, 0.2, { Color = T.White, Transparency = 0.88, Thickness = 1 }) end)
	return box
end
-- inset grouped box (System Settings style)
function U.Group(parent, title, order)
	local wrap = U.New("Frame", { Parent = parent, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = order })
	U.List(Enum.FillDirection.Vertical, 6).Parent = wrap
	if title then
		U.Text({ Parent = wrap, Text = title, Font = T.Bold, TextSize = 12, TextColor3 = T.Sec, Size = UDim2.new(1, 0, 0, 16), LayoutOrder = 1 })
	end
	local box = U.New("Frame", {
		Parent = wrap, BackgroundColor3 = T.White, BackgroundTransparency = 0.955, Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 2,
	}, { U.Corner(9) })
	U.Stroke(0.93, T.White, 1).Parent = box
	U.List(Enum.FillDirection.Vertical, 0).Parent = box
	box:SetAttribute("Rows", 0)
	return box, wrap
end
function U.Row(box, height)
	local n = box:GetAttribute("Rows") + 1
	box:SetAttribute("Rows", n)
	local row = U.New("Frame", { Parent = box, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, height or 38), LayoutOrder = n })
	if n > 1 then U.Line(row, false, { Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -24, 0, 1), BackgroundTransparency = 0.92 }) end
	return row
end
function U.KV(box, key, value, valueColor)
	local row = U.Row(box, 30)
	U.Text({ Parent = row, Text = key, Font = T.Regular, TextSize = 12, TextColor3 = T.Sec, Position = UDim2.fromOffset(12, 0), Size = UDim2.new(0.42, -12, 1, 0) })
	return U.Text({
		Parent = row, Text = value, Font = T.Font, TextSize = 12, TextColor3 = valueColor or T.Label, RichText = true,
		TextXAlignment = Enum.TextXAlignment.Right, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 0), Size = UDim2.new(0.58, -12, 1, 0),
	})
end

--// ==========================================================
--// ROOT
--// ==========================================================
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
App.Host = App.Parent()
for _, old in ipairs(App.Host:GetChildren()) do
	if old.Name == "Eleven" or old.Name == "ElevenHud" or old.Name == "ElevenWorld" or old.Name == "ElevenTag" or old.Name == "PrismHolo" or old.Name == "PrismHoloWorld" or old.Name == "PrismTag" or old.Name == "PrismHUD" then old:Destroy() end
end
App.Root = U.New("ScreenGui", {
	Name = "Eleven", ResetOnSpawn = false, IgnoreGuiInset = true, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 60,
})
App.World = U.New("Folder", { Name = "ElevenWorld" })
App.Tags, App.Lights, App.LightSeen, App.Rows, App.Pages, App.Nav = {}, {}, {}, {}, {}, {}
App.Visible, App.Mode, App.Frame, App.Query = true, nil, 0, ""
App.W, App.H, App.SIDE, App.INSP = 840, 530, 212, 262

--// ----------------------------------------------------------
--// WINDOW SHELL
--// ----------------------------------------------------------
App.Holder = U.New("Frame", {
	Parent = App.Root, BackgroundTransparency = 1, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
	Size = UDim2.fromOffset(App.W, App.H),
})
if type(Cfg.WinPos) == "table" and #Cfg.WinPos == 4 then
	App.Holder.Position = UDim2.new(Cfg.WinPos[1], Cfg.WinPos[2], Cfg.WinPos[3], Cfg.WinPos[4])
end
App.Scale = U.New("UIScale", { Parent = App.Holder })
App.Shadow = U.New("ImageLabel", {
	Parent = App.Holder, BackgroundTransparency = 1, Image = "rbxassetid://6014261993", ImageColor3 = Color3.new(0, 0, 0),
	ImageTransparency = 0.35, ScaleType = Enum.ScaleType.Slice, SliceCenter = Rect.new(49, 49, 450, 450),
	AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.5, 0, 0.5, 8), Size = UDim2.new(1, 70, 1, 70),
})
App.Win = U.New("Frame", { Parent = App.Holder, BackgroundColor3 = T.Win, BackgroundTransparency = 0.03, Size = UDim2.fromScale(1, 1) }, { U.Corner(12) })
U.Stroke(0.86, T.White, 1).Parent = App.Win

-- sidebar (vibrancy-ish: lighter, slightly translucent)
App.Side = U.New("Frame", { Parent = App.Win, BackgroundColor3 = T.Side, BackgroundTransparency = 0.04, Size = UDim2.new(0, App.SIDE, 1, 0) }, { U.Corner(12) })
U.New("Frame", { Parent = App.Side, BorderSizePixel = 0, BackgroundColor3 = T.Side, BackgroundTransparency = 0.04, AnchorPoint = Vector2.new(1, 0), Position = UDim2.fromScale(1, 0), Size = UDim2.new(0, 12, 1, 0) })
U.Line(App.Win, true, { Position = UDim2.fromOffset(App.SIDE, 0), BackgroundTransparency = 0.88 })
App.SideHead = U.Text({ Class = "TextButton", Parent = App.Side, Text = "", Size = UDim2.new(1, 0, 0, 48) })

-- content column
App.Content = U.New("Frame", { Parent = App.Win, BackgroundTransparency = 1, Position = UDim2.fromOffset(App.SIDE + 1, 0), Size = UDim2.new(1, -App.SIDE - 1, 1, 0) })
App.Status = U.New("Frame", { Parent = App.Content, BackgroundTransparency = 1, AnchorPoint = Vector2.new(0, 1), Position = UDim2.fromScale(0, 1), Size = UDim2.new(1, 0, 0, 28) })
U.Line(App.Status, false, { BackgroundTransparency = 0.9 })
App.StatusL = U.Text({ Parent = App.Status, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Sec, RichText = true, Position = UDim2.fromOffset(14, 0), Size = UDim2.new(0.6, -14, 1, 0) })
App.StatusR = U.Text({
	Parent = App.Status, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Sec, RichText = true, TextXAlignment = Enum.TextXAlignment.Right,
	AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -14, 0, 0), Size = UDim2.new(0.4, -14, 1, 0),
})

-- dragging (sidebar header + every page's toolbar)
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

-- fit to small screens
function App.Fit()
	local cam = workspace.CurrentCamera
	if not cam then return end
	local vp = cam.ViewportSize
	local w, h = App.Holder.Size.X.Offset, App.Holder.Size.Y.Offset
	App.BaseScale = math.clamp(math.min((vp.X - 40) / w, (vp.Y - 40) / h), 0.5, 1)
	App.Scale.Scale = App.BaseScale
end
App.Fit()
if workspace.CurrentCamera then On(workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"), App.Fit) end

--// ----------------------------------------------------------
--// TRAFFIC LIGHTS
--// ----------------------------------------------------------
App.TL = {}
App.QuitArmed = 0
for i, spec in ipairs({ { T.Red, "x", Color3.fromRGB(90, 10, 5) }, { T.Yellow, "-", Color3.fromRGB(100, 60, 0) }, { T.Green, "+", Color3.fromRGB(0, 80, 10) } }) do
	local b = U.Text({
		Class = "TextButton", Parent = App.SideHead, Text = "", Font = T.Black, TextSize = 11, TextColor3 = spec[3],
		TextXAlignment = Enum.TextXAlignment.Center, BackgroundColor3 = spec[1], BackgroundTransparency = 0,
		Position = UDim2.fromOffset(16 + (i - 1) * 20, 18), Size = UDim2.fromOffset(12, 12),
	})
	U.Corner(UDim.new(1, 0)).Parent = b
	U.Stroke(0.75, Color3.new(0, 0, 0), 1).Parent = b
	b:SetAttribute("Glyph", spec[2])
	b.MouseEnter:Connect(function() for _, x in ipairs(App.TL) do x.Text = x:GetAttribute("Glyph") end end)
	b.MouseLeave:Connect(function() for _, x in ipairs(App.TL) do x.Text = "" end end)
	App.TL[i] = b
end
App.TL[1].MouseButton1Click:Connect(function()
	if os.clock() - App.QuitArmed < 2.5 then G.Eleven.Unload() return end
	App.QuitArmed = os.clock()
	App.Flash("Click the red button again to quit Eleven  (or press " .. Cfg.UnloadKey .. ")", T.Red)
end)
App.TL[2].MouseButton1Click:Connect(function() App.Minimize() end)
App.TL[3].MouseButton1Click:Connect(function()
	App.Zoomed = not App.Zoomed
	local w, h = App.Zoomed and 1060 or App.W, App.Zoomed and 660 or App.H
	U.Tween(App.Holder, 0.35, { Size = UDim2.fromOffset(w, h) })
	task.delay(0.36, App.Fit)
end)

--// ----------------------------------------------------------
--// SIDEBAR NAV
--// ----------------------------------------------------------
U.Text({ Parent = App.Side, Text = "ELEVEN", Font = T.Bold, TextSize = 11, TextColor3 = T.Ter, Position = UDim2.fromOffset(18, 56), Size = UDim2.fromOffset(120, 14) })
App.NavList = U.New("Frame", { Parent = App.Side, BackgroundTransparency = 1, Position = UDim2.fromOffset(10, 74), Size = UDim2.new(1, -20, 0, 200) })
U.List(Enum.FillDirection.Vertical, 2).Parent = App.NavList
App.NAV = {
	{ "Towers", "#", T.Accent },
	{ "Loadout", "≡", Color3.fromRGB(255, 159, 10) },
	{ "Auto-replace", "↻", Color3.fromRGB(48, 209, 88) },
	{ "Abilities", "A", Color3.fromRGB(255, 69, 58) },
	{ "Match", "W", Color3.fromRGB(191, 90, 242) },
	{ "Players", "P", Color3.fromRGB(90, 200, 250) },
	{ "Settings", "•••", Color3.fromRGB(142, 142, 147) },
	{ "About", "i", Color3.fromRGB(100, 160, 230) },
}
for i, spec in ipairs(App.NAV) do
	local name = spec[1]
	local b = U.Text({ Class = "TextButton", Parent = App.NavList, Text = "", BackgroundColor3 = T.Accent, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = i })
	U.Corner(6).Parent = b
	local tile = U.New("Frame", { Parent = b, BackgroundColor3 = spec[3], Position = UDim2.fromOffset(8, 5), Size = UDim2.fromOffset(20, 20) }, { U.Corner(5) })
	U.New("UIGradient", { Rotation = 90, Transparency = NumberSequence.new(0, 0.2), Parent = tile })
	U.Text({ Parent = tile, Text = spec[2], Font = T.Black, TextSize = 10, TextColor3 = T.White, TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.fromScale(1, 1), TextTruncate = Enum.TextTruncate.None })
	local label = U.Text({ Parent = b, Text = name, Font = T.Font, TextSize = 13, TextColor3 = T.Label, Position = UDim2.fromOffset(36, 0), Size = UDim2.new(1, -80, 1, 0) })
	local badge = U.Text({
		Parent = b, Text = "", Font = T.Font, TextSize = 11, TextColor3 = T.Sec, TextXAlignment = Enum.TextXAlignment.Right,
		AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -10, 0, 0), Size = UDim2.new(0, 40, 1, 0),
	})
	b.MouseEnter:Connect(function() if Cfg.Page ~= name then U.Tween(b, 0.12, { BackgroundTransparency = 0.94 }) end end)
	b.MouseLeave:Connect(function() if Cfg.Page ~= name then U.Tween(b, 0.18, { BackgroundTransparency = 1 }) end end)
	b.MouseButton1Click:Connect(function() App.Go(name) end)
	App.Nav[name] = { Btn = b, Label = label, Badge = badge, Tile = tile }
	b.BackgroundColor3 = T.White
end

-- spy status card at the bottom of the sidebar
App.SpyCard = U.New("Frame", {
	Parent = App.Side, BackgroundColor3 = T.White, BackgroundTransparency = 0.955, AnchorPoint = Vector2.new(0, 1),
	Position = UDim2.new(0, 12, 1, -12), Size = UDim2.new(1, -24, 0, 54),
}, { U.Corner(9) })
U.Stroke(0.93, T.White, 1).Parent = App.SpyCard
U.Text({ Parent = App.SpyCard, Text = "Tower List", Font = T.Bold, TextSize = 12, TextColor3 = T.Label, Position = UDim2.fromOffset(12, 9), Size = UDim2.new(1, -24, 0, 15) })
App.SpyDot = U.New("Frame", { Parent = App.SpyCard, BackgroundColor3 = T.Ter, Position = UDim2.fromOffset(12, 32), Size = UDim2.fromOffset(7, 7) }, { U.Corner(UDim.new(1, 0)) })
App.SpyText = U.Text({ Parent = App.SpyCard, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Sec, Position = UDim2.fromOffset(25, 27), Size = UDim2.new(1, -36, 0, 16) })

--// ----------------------------------------------------------
--// PAGES
--// ----------------------------------------------------------
function App.NewPage(name, title)
	local p = {}
	p.Frame = U.New("Frame", { Parent = App.Content, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 1, -28), Visible = false })
	p.Bar = U.Text({ Class = "TextButton", Parent = p.Frame, Text = "", Size = UDim2.new(1, 0, 0, 52) })
	U.Drag(p.Bar)
	p.Title = U.Text({ Parent = p.Bar, Text = title, Font = T.Bold, TextSize = 15, TextColor3 = T.Label, Position = UDim2.fromOffset(18, 9), Size = UDim2.fromOffset(260, 20) })
	p.Sub = U.Text({ Parent = p.Bar, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Sec, Position = UDim2.fromOffset(18, 29), Size = UDim2.new(0.45, 0, 0, 14) })
	p.Tools = U.New("Frame", {
		Parent = p.Bar, BackgroundTransparency = 1, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -14, 0.5, 0), Size = UDim2.new(0.6, 0, 0, 26),
	})
	U.List(Enum.FillDirection.Horizontal, 8, Enum.HorizontalAlignment.Right, Enum.VerticalAlignment.Center).Parent = p.Tools
	U.Line(p.Frame, false, { Position = UDim2.fromOffset(0, 52) })
	p.Body = U.New("Frame", { Parent = p.Frame, BackgroundTransparency = 1, Position = UDim2.fromOffset(0, 53), Size = UDim2.new(1, 0, 1, -53) })
	App.Pages[name] = p
	return p
end
function U.Scroll(parent, props)
	props = props or {}
	props.Parent = parent
	props.BackgroundTransparency = 1
	props.BorderSizePixel = 0
	props.CanvasSize = UDim2.new()
	props.AutomaticCanvasSize = Enum.AutomaticSize.Y
	props.ScrollBarThickness = 4
	props.ScrollBarImageColor3 = T.Sec
	props.ScrollBarImageTransparency = 0.4
	props.Size = props.Size or UDim2.fromScale(1, 1)
	return U.New("ScrollingFrame", props)
end
function App.Go(name)
	if not App.Pages[name] then name = "Towers" end
	Cfg.Page = name
	Store.Save()
	for n, p in pairs(App.Pages) do p.Frame.Visible = n == name end
	for n, nav in pairs(App.Nav) do
		local sel = n == name
		nav.Btn.BackgroundColor3 = sel and T.Accent or T.White
		nav.Btn.BackgroundTransparency = sel and 0.2 or 1
		nav.Label.TextColor3 = sel and T.White or T.Label
		nav.Badge.TextColor3 = sel and T.White or T.Sec
	end
end

--// ==========================================================
--// PAGE: TOWERS  (table + inspector split view)
--// ==========================================================
App.PT = App.NewPage("Towers", "Towers")
App.Search = U.Field(App.PT.Tools, "Search name or #hash", 190)
App.Search.LayoutOrder = 2
App.Search:GetPropertyChangedSignal("Text"):Connect(function()
	App.Query = string.lower(App.Search.Text)
	Reg.Dirty = true
end)

App.ListArea = U.New("Frame", { Parent = App.PT.Body, BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1) })
App.Header = U.New("Frame", { Parent = App.ListArea, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 26) })
U.Line(App.ListArea, false, { Position = UDim2.fromOffset(0, 26), BackgroundTransparency = 0.92 })
function App.Cell(parent, text, props)
	props = props or {}
	props.Parent = parent
	props.Text = text
	props.Font = props.Font or T.Regular
	props.TextSize = props.TextSize or 13
	props.TextColor3 = props.TextColor3 or T.Label
	props.Size = props.Size or UDim2.new(0, 60, 1, 0)
	return U.Text(props)
end
App.HeadCells = {}
for _, k in ipairs({ "Hash", "Name", "Level", "Owner", "Src" }) do
	App.HeadCells[k] = App.Cell(App.Header, k == "Src" and "Stats" or k, { Font = T.Bold, TextSize = 11, TextColor3 = T.Sec })
end
App.HeadCells.Act = App.Cell(App.Header, "", {})
App.Rows.List = U.Scroll(App.ListArea, { Position = UDim2.fromOffset(0, 27), Size = UDim2.new(1, 0, 1, -27) })
U.List(Enum.FillDirection.Vertical, 0, Enum.HorizontalAlignment.Center).Parent = App.Rows.List
U.Pad(4, 0, 6, 0).Parent = App.Rows.List
App.Empty = U.Text({
	Parent = App.ListArea, TextWrapped = true, Font = T.Regular, TextSize = 13, TextColor3 = T.Sec, TextXAlignment = Enum.TextXAlignment.Center,
	TextYAlignment = Enum.TextYAlignment.Center, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.new(1, -80, 0, 120),
	Text = "No towers yet\n\nPlace a tower - Eleven reads the game's own tower list.\nNothing after placing? Settings > Find Tower List.",
})

-- column layout; compact when the inspector is open
function App.PlaceCols(c, compact)
	c.Hash.Position = UDim2.fromOffset(16, 0)
	c.Hash.Size = UDim2.new(0, 66, 1, 0)
	c.Name.Position = UDim2.fromOffset(88, 0)
	c.Owner.Visible = false
	c.Src.Visible = not compact
	if compact then
		c.Level.Position = UDim2.new(1, -70, 0, 0)
		c.Level.Size = UDim2.new(0, 60, 1, 0)
		c.Name.Size = UDim2.new(1, -88 - 76, 1, 0)
		c.Act.Visible = false
	else
		c.Act.Position = UDim2.new(1, -64, 0, 0)
		c.Act.Size = UDim2.new(0, 54, 1, 0)
		c.Src.Position = UDim2.new(1, -176, 0, 0)
		c.Src.Size = UDim2.new(0, 106, 1, 0)
		c.Level.Position = UDim2.new(1, -246, 0, 0)
		c.Level.Size = UDim2.new(0, 60, 1, 0)
		c.Name.Size = UDim2.new(1, -88 - 252, 1, 0)
		c.Act.Visible = true
	end
end

function App.NewRow()
	local r = {}
	r.Btn = U.Text({ Class = "TextButton", Text = "", BackgroundColor3 = T.White, BackgroundTransparency = 1, Size = UDim2.new(1, -12, 0, 34) })
	U.Corner(6).Parent = r.Btn
	r.Hash = U.New("Frame", { Parent = r.Btn, BackgroundTransparency = 1 })
	r.Dot = U.New("Frame", { Parent = r.Hash, AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 0, 0.5, 0), Size = UDim2.fromOffset(9, 9) }, { U.Corner(UDim.new(1, 0)) })
	r.HashT = U.Text({ Parent = r.Hash, Font = T.Bold, TextSize = 13, Position = UDim2.fromOffset(15, 0), Size = UDim2.new(1, -15, 1, 0) })
	r.Name = App.Cell(r.Btn, "", { Font = T.Font })
	r.Level = App.Cell(r.Btn, "", { TextColor3 = T.Sec })
	r.Owner = App.Cell(r.Btn, "", {})
	r.Src = App.Cell(r.Btn, "", { TextSize = 12, TextColor3 = T.Ter })
	r.Act = U.Text({
		Class = "TextButton", Parent = r.Btn, Text = "View", Font = T.Font, TextSize = 12, TextColor3 = T.Sec,
		TextXAlignment = Enum.TextXAlignment.Center, BackgroundColor3 = T.Control, BackgroundTransparency = 1,
	})
	U.Corner(5).Parent = r.Act
	r.Cells = { Hash = r.Hash, Name = r.Name, Level = r.Level, Owner = r.Owner, Src = r.Src, Act = r.Act }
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
	r.Act.MouseEnter:Connect(function() r.Act.TextColor3 = T.Accent end)
	r.Act.MouseLeave:Connect(function() r.Act.TextColor3 = T.Sec end)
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
		r.Btn.BackgroundTransparency = 0.2
	else
		r.Btn.BackgroundColor3 = T.White
		r.Btn.BackgroundTransparency = hover and 0.93 or (r.Odd and 0.975 or 1)
	end
	r.Act.BackgroundTransparency = hover and 0.3 or 1
	r.Act.TextTransparency = (hover or sel) and 0 or 1
	r.Src.TextColor3 = sel and T.White or T.Ter
	r.Level.TextColor3 = sel and T.White or T.Sec
end
function App.FillRow(r, e, i, compact)
	r.Model, r.Entry, r.Odd = e.M, e, i % 2 == 1
	r.Btn.LayoutOrder = i
	r.Dot.BackgroundColor3 = e.Color
	local hs = e.Hash ~= nil and ("#" .. tostring(e.Hash)) or "—"
	if #hs > 9 then hs = string.sub(hs, 1, 8) .. "…" end
	r.HashT.Text = hs
	r.HashT.TextColor3 = (r.Model == App.Sel) and T.White or (e.Hash ~= nil and e.Color or T.Ter)
	r.Name.Text = e.Name
	r.Level.Text = e.Level and ("Lv " .. e.Level) or "–"
	r.Owner.Text = e.Mine and "You" or (e.Owner and e.Owner.Name or "–")
	r.Owner.TextColor3 = e.Mine and ((r.Model == App.Sel) and T.White or T.Accent) or T.Label
	r.Owner.Font = e.Mine and T.Bold or T.Regular
	r.Src.Text = AB.StatText(e.Obj)
	App.PlaceCols(r.Cells, compact)
	App.PaintRow(r)
end
App.PlaceCols(App.HeadCells, false)

-- inspector pane
App.InspPane = U.New("Frame", {
	Parent = App.PT.Body, BackgroundColor3 = T.Pane, BackgroundTransparency = 0.02, BorderSizePixel = 0, AnchorPoint = Vector2.new(1, 0),
	Position = UDim2.fromScale(1, 0), Size = UDim2.new(0, App.INSP, 1, 0), Visible = false,
})
U.Line(App.InspPane, true, { BackgroundTransparency = 0.88 })
App.InspScroll = U.Scroll(App.InspPane, { Position = UDim2.fromOffset(1, 0), Size = UDim2.new(1, -1, 1, 0) })
U.Pad(14, 14, 16, 14).Parent = App.InspScroll
U.List(Enum.FillDirection.Vertical, 12).Parent = App.InspScroll
App.InspX = U.Text({
	Class = "TextButton", Parent = App.InspPane, Text = "x", Font = T.Bold, TextSize = 13, TextColor3 = T.Sec, TextXAlignment = Enum.TextXAlignment.Center,
	BackgroundColor3 = T.Control, BackgroundTransparency = 0.4, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -10, 0, 10), Size = UDim2.fromOffset(20, 20), ZIndex = 3,
})
U.Corner(UDim.new(1, 0)).Parent = App.InspX
App.InspX.MouseButton1Click:Connect(function() App.CloseInspector() end)

function App.SetSplit(open)
	App.InspPane.Visible = open
	App.ListArea.Size = open and UDim2.new(1, -App.INSP, 1, 0) or UDim2.fromScale(1, 1)
	App.PlaceCols(App.HeadCells, open)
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
	local sig = table.concat({ tostring(e.Hash), e.Name, tostring(e.Level), tostring(e.Mine), e.Src, tostring(e.Blocked) }, "|")
	if sig == App.SelSig then return end
	App.SelSig = sig
	local m = e.M
	for _, c in ipairs(App.InspScroll:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
	-- header
	local head = U.New("Frame", { Parent = App.InspScroll, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 84), LayoutOrder = 1 })
	local tile = U.New("Frame", { Parent = head, BackgroundColor3 = e.Color, Size = UDim2.fromOffset(44, 44) }, { U.Corner(11) })
	U.New("UIGradient", { Rotation = 120, Transparency = NumberSequence.new(0, 0.3), Parent = tile })
	U.Text({ Parent = tile, Text = e.Hash ~= nil and "#" or "?", Font = T.Black, TextSize = 20, TextColor3 = T.Ink, TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.fromScale(1, 1) })
	U.Text({
		Parent = head, Text = e.Hash ~= nil and ("#" .. tostring(e.Hash)) or "No hash", Font = T.Black, TextSize = 24,
		TextColor3 = e.Hash ~= nil and e.Color or T.Sec, Position = UDim2.fromOffset(56, 0), Size = UDim2.new(1, -86, 0, 28),
	})
	U.Text({ Parent = head, Text = e.Name, Font = T.Bold, TextSize = 14, TextColor3 = T.Label, Position = UDim2.fromOffset(56, 27), Size = UDim2.new(1, -60, 0, 18) })
	U.Text({
		Parent = head, Text = (e.Level and ("Level " .. e.Level) or "Level unknown") .. "  ·  " .. (e.Mine and "Yours" or (e.Owner and e.Owner.Name or "Owner unknown")),
		Font = T.Regular, TextSize = 12, TextColor3 = T.Sec, Position = UDim2.fromOffset(0, 58), Size = UDim2.new(1, 0, 0, 16),
	})
	-- info
	-- live stats (updated twice a second by App.UpdateInspStats)
	local st = U.Group(App.InspScroll, "Stats", 2)
	App.InspDmg = U.KV(st, "Damage dealt", "")
	App.InspCash = U.KV(st, "Cash earned", "")
	App.InspHeal = U.KV(st, "Healing done", "")
	App.InspAbil = {}
	for _, a in ipairs(AB.List(e.Obj)) do
		table.insert(App.InspAbil, { Label = U.KV(st, a.Name, ""), Ab = a.Ab, Auto = a.Auto })
	end
	App.UpdateInspStats(e)
	local info = U.Group(App.InspScroll, "Info", 3)
	U.KV(info, "Hash", e.Hash ~= nil and tostring(e.Hash) or "–")
	U.KV(info, "Found by", e.Src)
	U.KV(info, "Level", e.Level or "–")
	U.KV(info, "Owner", e.Mine and "You" or (e.Owner and e.Owner.Name or "–"), e.Mine and T.Accent or nil)
	U.KV(info, "Folder", m.Parent and m.Parent.Name or "–")
	-- actions
	local acts = U.New("Frame", { Parent = App.InspScroll, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 4 })
	U.New("UIGridLayout", { CellSize = UDim2.new(0.5, -4, 0, 26), CellPadding = UDim2.fromOffset(8, 8), SortOrder = Enum.SortOrder.LayoutOrder, Parent = acts })
	U.Push(acts, "Focus", "accent", function()
		if App.Focused and App.Focused == App.Sel then App.Unfocus() else App.Focus(App.Sel) end
	end)
	U.Push(acts, "Copy Hash", nil, function()
		if App.SelEntry and App.SelEntry.Hash ~= nil then U.Copy(tostring(App.SelEntry.Hash)) else App.Flash("This tower has no hash yet", T.Yellow) end
	end)
	U.Push(acts, "Copy Path", nil, function() if App.Sel then U.Copy(App.Sel:GetFullName()) end end)
	U.Push(acts, "Track Folder", nil, function() App.TrackFolder(App.Sel) end)
	-- attributes / values / client object
	local attrs = U.Group(App.InspScroll, "Attributes", 5)
	local any = false
	for k, v in pairs(m:GetAttributes()) do
		any = true
		U.KV(attrs, k, U.Esc(U.Fmt(v)), Hash.KeyLike(k) and T.Accent or nil)
	end
	for _, c in ipairs(m:GetChildren()) do
		if c:IsA("ValueBase") then
			any = true
			local ok, v = pcall(function() return c.Value end)
			U.KV(attrs, c.Name, U.Esc(ok and U.Fmt(v) or "?"), Hash.KeyLike(c.Name) and T.Accent or nil)
		end
	end
	if not any then U.KV(attrs, "None", "") end
	local obj = e.Obj
	if obj then
		local og = U.Group(App.InspScroll, "Client object", 6)
		local n = 0
		for k, v in next, obj do
			n += 1
			if n > 24 then U.KV(og, "…", "") break end
			U.KV(og, U.Esc(tostring(k)), U.Esc(U.Fmt(v)))
		end
	end
	local path = U.Group(App.InspScroll, "Path", 7)
	local row = U.Row(path, 0)
	row.AutomaticSize = Enum.AutomaticSize.Y
	U.Pad(8, 12, 8, 12).Parent = row
	U.Text({
		Parent = row, Text = m:GetFullName(), Font = T.Mono, TextSize = 11, TextColor3 = T.Sec, TextWrapped = true,
		AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, 0, 0, 14),
	})
end
function App.UpdateInspStats(e)
	if not (e and App.InspDmg and App.InspDmg.Parent) then return end
	local d, c, h = AB.Num(e.Obj, "DamageDealt"), AB.Num(e.Obj, "CashEarned"), AB.Num(e.Obj, "HealingDealt")
	App.InspDmg.Text = d and U.Short(d) or "–"
	App.InspCash.Text = c and ("$" .. U.Short(c)) or "–"
	App.InspHeal.Text = h and U.Short(h) or "–"
	for _, x in ipairs(App.InspAbil or {}) do
		if not x.Auto then
			x.Label.Text = "needs aiming"
		elseif AB.Ready(x.Ab) then
			x.Label.Text = "ready"
		else
			local cd = AB.Cooldown(x.Ab)
			x.Label.Text = cd > 0 and ("ready in " .. math.ceil(cd) .. "s") or "not usable right now"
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
	if c == workspace then App.Flash("That tower sits directly in Workspace - nothing to pin", T.Yellow) return end
	Cfg.Pinned = D.PathArray(c)
	Store.Save()
	D.Containers[c] = "pinned"
	Con.Log("SCAN", "pinned tower folder: " .. c:GetFullName())
	App.Flash("Now tracking folder \"" .. c.Name .. "\"", T.Green)
	Reg.Dirty = true
end

--// ==========================================================
--// PAGE: SETTINGS
--// ==========================================================
function App.ScrollPage(name, sub)
	local p = App.NewPage(name, name)
	p.Sub.Text = sub
	p.Scroll = U.Scroll(p.Body)
	U.Pad(16, 18, 18, 18).Parent = p.Scroll
	U.List(Enum.FillDirection.Vertical, 18).Parent = p.Scroll
	return p
end
App.PL = App.ScrollPage("Loadout", "Your towers. Switch off the ones auto-replace should leave alone.")
App.PA = App.ScrollPage("Auto-replace", "Puts your towers back when they're gone. Saved automatically.")
App.PB = App.ScrollPage("Abilities", "Fires your towers' abilities the moment they're ready. Saved automatically.")
App.PM = App.ScrollPage("Match", "What Eleven reads from the game right now.")
App.PP = App.ScrollPage("Players", "Everyone in this server and the towers they brought.")
App.PS = App.ScrollPage("Settings", "Saved automatically.")
App.PAb = App.ScrollPage("About", "")
App.Switches, App.SwitchAfter = {}, {}
function App.SwitchRow(box, title, desc, key, after)
	local r = U.Row(box, 50)
	U.Text({ Parent = r, Text = title, Font = T.Font, TextSize = 13, TextColor3 = T.Label, Position = UDim2.fromOffset(12, 8), Size = UDim2.new(1, -80, 0, 17) })
	U.Text({ Parent = r, Text = desc, Font = T.Regular, TextSize = 11, TextColor3 = T.Sec, Position = UDim2.fromOffset(12, 26), Size = UDim2.new(1, -80, 0, 14) })
	local holder = U.New("Frame", { Parent = r, BackgroundTransparency = 1, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(38, 22) })
	App.SwitchAfter[key] = after
	App.Switches[key] = U.Switch(holder, Cfg[key], function(v) App.SetOption(key, v, true) end)
end
-- change a saved on/off option from anywhere (a switch, the status HUD) and keep its switch in step
function App.SetOption(key, v, fromSwitch)
	Cfg[key] = v
	Store.Save()
	Reg.Dirty = true
	if not fromSwitch and App.Switches[key] then App.Switches[key](v) end
	local after = App.SwitchAfter[key]
	if after then U.Safe("option " .. key, after, v) end
end
-- a keyboard shortcut you can change: click, then press the new key
App.KeyBtns = {}
function App.KeyRow(box, title, key)
	local r = U.Row(box, 40)
	U.Text({ Parent = r, Text = title, Font = T.Regular, TextSize = 12, TextColor3 = T.Sec, Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -150, 1, 0) })
	local b = U.Push(r, Cfg[key], nil, function(btn)
		App.Binding = { Key = key, Btn = btn }
		btn.Text = "Press a key..."
	end, 120)
	b.AnchorPoint = Vector2.new(1, 0.5)
	b.Position = UDim2.new(1, -12, 0.5, 0)
	App.KeyBtns[key] = b
end
--// ==========================================================
--// PAGE: PLAYERS  (everyone in the server and their loadouts)
--// ==========================================================
App.PlayersBox = U.Group(App.PP.Scroll, "In this server", 1)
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
function App.Chip(parent, text, bright, order)
	local c = U.Text({
		Parent = parent, Text = text, RichText = true, Font = T.Font, TextSize = 12, TextColor3 = bright and T.Label or T.Sec,
		BackgroundColor3 = T.White, BackgroundTransparency = bright and 0.9 or 0.95, AutomaticSize = Enum.AutomaticSize.X,
		TextTruncate = Enum.TextTruncate.None, Size = UDim2.fromOffset(0, 22), LayoutOrder = order,
	})
	U.Corner(6).Parent = c
	U.Pad(0, 9, 0, 9).Parent = c
	return c
end
function App.RenderPlayers(list)
	for _, r in ipairs(App.PlayerRows) do r:Destroy() end
	App.PlayerRows = {}
	local dim = '<font color="' .. T.Hex(T.Sec) .. '">'
	for _, x in ipairs(list) do
		local p = x.P
		local r = U.Row(App.PlayersBox, 0)
		r.AutomaticSize = Enum.AutomaticSize.Y
		local inner = U.New("Frame", { Parent = r, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y })
		U.Pad(10, 12, 12, 12).Parent = inner
		U.List(Enum.FillDirection.Vertical, 7).Parent = inner
		local head = "<b>" .. U.Esc(p.DisplayName) .. "</b>"
		if p.Name ~= p.DisplayName then head = head .. "  " .. dim .. "@" .. U.Esc(p.Name) .. "</font>" end
		if p == LP then head = head .. '  <font color="' .. T.Hex(T.Accent) .. '">You</font>' end
		U.Text({ Parent = inner, Text = head, RichText = true, Font = T.Font, TextSize = 13, TextColor3 = T.Label, Size = UDim2.new(1, 0, 0, 17), LayoutOrder = 1 })
		local pl = x.Placed
		local sub
		if x.Loadout then
			sub = pl.N > 0 and (pl.N .. (pl.N == 1 and " tower" or " towers") .. " on the map") or "No towers on the map"
		elseif pl.N > 0 then
			sub = "Loadout not visible - showing the towers they've placed"
		else
			sub = "Loadout not visible yet"
		end
		U.Text({ Parent = inner, Text = sub, Font = T.Regular, TextSize = 11, TextColor3 = T.Sec, Size = UDim2.new(1, 0, 0, 14), LayoutOrder = 2 })
		local names = x.Loadout or pl.Names
		if #names > 0 then
			local chips = U.New("Frame", { Parent = inner, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 3 })
			local lay = U.List(Enum.FillDirection.Horizontal, 6)
			pcall(function() lay.Wraps = true end)
			lay.Parent = chips
			for i, name in ipairs(names) do
				local n = pl.ByKey[AR.Key(name)] or 0
				App.Chip(chips, U.Esc(name) .. (n > 0 and ("  " .. dim .. "×" .. n .. "</font>") or ""), n > 0 or x.Loadout == nil, i)
			end
		end
		table.insert(App.PlayerRows, r)
	end
end
function App.UpdatePlayers()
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
U.Safe("players page", App.UpdatePlayers)

do
	local det = U.Group(App.PS.Scroll, "Troubleshooting  ·  if towers are missing", 3)
	local actRow = U.Row(det, 46)
	local acts = U.New("Frame", { Parent = actRow, BackgroundTransparency = 1, Position = UDim2.fromOffset(12, 10), Size = UDim2.new(1, -24, 0, 26) })
	U.List(Enum.FillDirection.Horizontal, 8).Parent = acts
	U.Push(acts, "Pick Tower", "accent", function() App.BeginPick() end)
	U.Push(acts, "Find Tower List", nil, function() task.spawn(Hash.DeepScan) end)
	U.Push(acts, "Rescan Folders", nil, function() D.Scan() Reg.Dirty = true App.Flash("Folders rescanned", T.Sec) end)

	local arg = U.Group(App.PA.Scroll, "Replacing", 1)
	App.SwitchRow(arg, "Replace towers that die", "Places the same tower on the same spot again.", "AutoReplace", function(v)
		if v then
			if not Hash.InstallSpy() then App.Flash("No remote hook on this executor - only towers seen at low health get replaced", T.Yellow) end
			App.Flash(AR.Tpl and "Auto-replace on" or "Auto-replace on. Place one tower by hand so it learns how.", T.Green)
		else
			AR.Queue = {}
		end
	end)
	App.ARFormat = U.KV(arg, "Placement format", "")
	App.ARSell = U.KV(arg, "Sell detection", "")
	App.SwitchRow(arg, "Replace towers I sell", "Off: a tower you sell stays gone. On: it is placed again too, unless you put another tower on that spot.", "ReplaceSold")
	App.SwitchRow(arg, "Re-upgrade to its old level", "Follows the upgrade path you took on the old tower. Waits for cash as long as it takes.", "ReUpgrade")
	App.ARCount = U.KV(arg, "This session", "")
	App.ARWait = U.KV(arg, "Waiting", "")
	local qRow = U.Row(arg, 46)
	local qActs = U.New("Frame", { Parent = qRow, BackgroundTransparency = 1, Position = UDim2.fromOffset(12, 10), Size = UDim2.new(1, -24, 0, 26) })
	U.List(Enum.FillDirection.Horizontal, 8).Parent = qActs
	U.Push(qActs, "Retry now", nil, function()
		for _, q in ipairs(AR.Queue) do q.Next = 0 end
		App.Flash(#AR.Queue > 0 and ("Retrying " .. #AR.Queue .. " waiting tower" .. (#AR.Queue == 1 and "" or "s")) or "Nothing is waiting", T.Sec)
	end)
	U.Push(qActs, "Clear waiting list", "danger", function()
		local n = #AR.Queue
		AR.Queue = {}
		App.Flash(n > 0 and ("Cleared " .. n .. " waiting tower" .. (n == 1 and "" or "s")) or "Nothing is waiting", T.Sec)
	end)

	-- loadout: which towers auto-replace may re-place
	local lg = U.Group(App.PL.Scroll, "Auto-replace these towers", 1)
	App.LoadoutFrom = U.KV(lg, "Found from", "")
	local lr = U.Row(lg, 46)
	local lacts = U.New("Frame", { Parent = lr, BackgroundTransparency = 1, Position = UDim2.fromOffset(12, 10), Size = UDim2.new(1, -24, 0, 26) })
	U.List(Enum.FillDirection.Horizontal, 8).Parent = lacts
	U.Push(lacts, "Refresh", "accent", function()
		AR.LoadoutSig, AR.MemAt = nil, nil
		task.spawn(function()
			AR.ScanLoadout()
			App.Flash(#AR.Loadout > 0 and ("Loadout: " .. #AR.Loadout .. " towers") or "Couldn't find your loadout - add towers by name", #AR.Loadout > 0 and T.Green or T.Yellow)
		end)
	end)
	U.Push(lacts, "All On", nil, function()
		for _, n in ipairs(AR.Loadout) do AR.SetAllowed(n, true) end
		App.RenderLoadout()
	end)
	U.Push(lacts, "All Off", nil, function()
		for _, n in ipairs(AR.Loadout) do AR.SetAllowed(n, false) end
		App.RenderLoadout()
	end)
	local addRow = U.Row(lg, 44)
	local field = U.Field(addRow, "Missing one? Type its name", 200)
	field.AnchorPoint = Vector2.new(0, 0.5)
	field.Position = UDim2.new(0, 12, 0.5, 0)
	field.Size = UDim2.new(1, -96, 0, 26)
	local function addName()
		local name = string.gsub(field.Text, "^%s*(.-)%s*$", "%1")
		if name == "" then return end
		field.Text = ""
		for _, n in ipairs(Cfg.LoadoutExtra) do if AR.Key(n) == AR.Key(name) then return end end
		table.insert(Cfg.LoadoutExtra, name)
		Store.Save()
		AR.LoadoutSig = nil
		task.spawn(AR.ScanLoadout)
	end
	local addB = U.Push(addRow, "Add", nil, addName, 64)
	addB.AnchorPoint = Vector2.new(1, 0.5)
	addB.Position = UDim2.new(1, -12, 0.5, 0)
	field.FocusLost:Connect(function(enter) if enter then U.Safe("loadout add", addName) end end)
	App.LoadoutRows = {}
	function App.RenderLoadout()
		for _, r in ipairs(App.LoadoutRows) do r:Destroy() end
		App.LoadoutRows = {}
		if #AR.Loadout == 0 then
			local r = U.Row(lg, 34)
			U.Text({ Parent = r, Text = "No towers yet - press Refresh in a match, or add them by name", Font = T.Regular, TextSize = 12, TextColor3 = T.Ter, Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -24, 1, 0) })
			table.insert(App.LoadoutRows, r)
			return
		end
		for i, name in ipairs(AR.Loadout) do
			local placed = 0
			for _, e in ipairs(Reg.List) do if e.Mine and AR.Key(e.Name) == AR.Key(name) then placed += 1 end end
			local r = U.Row(lg, 42)
			local chip = U.New("Frame", { Parent = r, BackgroundColor3 = T.HashColor(i * 7), Size = UDim2.fromOffset(8, 8), AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 14, 0.5, 0) }, { U.Corner(UDim.new(1, 0)) })
			chip.Name = "Chip"
			U.Text({ Parent = r, Text = name, Font = T.Font, TextSize = 13, TextColor3 = T.Label, Position = UDim2.fromOffset(30, 6), Size = UDim2.new(1, -110, 0, 17) })
			local custom = false
			for _, n in ipairs(Cfg.LoadoutExtra) do if AR.Key(n) == AR.Key(name) then custom = true end end
			U.Text({
				Parent = r, Text = (placed > 0 and (placed .. " placed") or "none placed") .. (custom and "  ·  added by you" or ""),
				Font = T.Regular, TextSize = 11, TextColor3 = T.Sec, Position = UDim2.fromOffset(30, 23), Size = UDim2.new(1, -110, 0, 13),
			})
			local holder = U.New("Frame", { Parent = r, BackgroundTransparency = 1, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(38, 22) })
			U.Switch(holder, AR.Allowed(name), function(v)
				AR.SetAllowed(name, v)
				App.Flash(name .. (v and " will be auto-replaced" or " won't be auto-replaced"), v and T.Green or T.Sec)
			end)
			if custom then
				local x = U.Push(r, "Remove", "danger", function()
					for j = #Cfg.LoadoutExtra, 1, -1 do if AR.Key(Cfg.LoadoutExtra[j]) == AR.Key(name) then table.remove(Cfg.LoadoutExtra, j) end end
					Store.Save()
					AR.LoadoutSig = nil
					task.spawn(AR.ScanLoadout)
				end, 64)
				x.AnchorPoint = Vector2.new(1, 0.5)
				x.Position = UDim2.new(1, -60, 0.5, 0)
			end
			table.insert(App.LoadoutRows, r)
		end
	end
	App.RenderLoadout()
	-- abilities
	local abG = U.Group(App.PB.Scroll, "Auto-ability", 1)
	App.SwitchRow(abG, "Use abilities automatically", "Uses each ability as soon as it's off cooldown and you can afford it.", "AutoAbility")
	App.ABCount = U.KV(abG, "Used this session", "")
	local abList = U.Group(App.PB.Scroll, "Your towers' abilities", 2)
	App.ABRows, App.ABSig = {}, nil
	function App.RenderAbilities(groups)
		for _, x in ipairs(App.ABRows) do x.Row:Destroy() end
		App.ABRows = {}
		if #groups == 0 then
			local r = U.Row(abList, 34)
			U.Text({ Parent = r, Text = "None of your towers have an ability yet", Font = T.Regular, TextSize = 12, TextColor3 = T.Ter, Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -24, 1, 0) })
			table.insert(App.ABRows, { Row = r })
			return
		end
		for _, g in ipairs(groups) do
			local r = U.Row(abList, 46)
			U.Text({ Parent = r, Text = g.Name, Font = T.Font, TextSize = 13, TextColor3 = g.Auto and T.Label or T.Sec, Position = UDim2.fromOffset(12, 7), Size = UDim2.new(1, -80, 0, 17) })
			local sub = U.Text({ Parent = r, Text = "", Font = T.Regular, TextSize = 11, TextColor3 = T.Sec, Position = UDim2.fromOffset(12, 25), Size = UDim2.new(1, -80, 0, 14) })
			if g.Auto then
				local holder = U.New("Frame", { Parent = r, BackgroundTransparency = 1, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(38, 22) })
				local key = g.Key
				U.Switch(holder, AB.Allowed(key), function(v)
					AB.SetAllowed(key, v)
					App.Flash(g.Name .. (v and " will be used automatically" or " won't be used automatically"), v and T.Green or T.Sec)
				end)
			end
			table.insert(App.ABRows, { Row = r, Sub = sub, Key = g.Key, Tower = g.Tower })
		end
	end
	function App.UpdateAbilities()
		local groups = AB.Collect()
		local keys = {}
		for _, g in ipairs(groups) do table.insert(keys, g.Key .. (g.Auto and "+" or "-")) end
		local sig = table.concat(keys, "|")
		if sig ~= App.ABSig then
			App.ABSig = sig
			App.RenderAbilities(groups)
		end
		local byKey = {}
		for _, g in ipairs(groups) do byKey[g.Key] = g end
		for _, x in ipairs(App.ABRows) do
			local g = x.Key and byKey[x.Key]
			if g and x.Sub then x.Sub.Text = g.Tower .. "  ·  " .. AB.Status(g) end
		end
		App.ABCount.Text = tostring(AB.Used)
	end
	App.UpdateAbilities()

	local nowG = U.Group(App.PM.Scroll, "Right now", 1)
	App.WaveNow = U.KV(nowG, "Wave", "")
	App.CashNow = U.KV(nowG, "Cash", "")
	App.BaseNow = U.KV(nowG, "Base health", "")
	local wg = U.Group(App.PM.Scroll, "Wave source  ·  if the wave number is wrong", 2)
	App.WaveFrom = U.KV(wg, "Read from", "")
	local wr = U.Row(wg, 46)
	local wacts = U.New("Frame", { Parent = wr, BackgroundTransparency = 1, Position = UDim2.fromOffset(12, 10), Size = UDim2.new(1, -24, 0, 26) })
	U.List(Enum.FillDirection.Horizontal, 8).Parent = wacts
	App.WaveRows = {}
	U.Push(wacts, "Choose Source", "accent", function()
		for _, r in ipairs(App.WaveRows) do r:Destroy() end
		App.WaveRows = {}
		Tele.WaveScan = -math.huge
		Tele.Wave()
		if #Tele.WaveCands == 0 then
			local r = U.Row(wg, 32)
			U.Text({ Parent = r, Text = "No wave sources found on screen or in the game data", Font = T.Regular, TextSize = 12, TextColor3 = T.Ter, Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -24, 1, 0) })
			table.insert(App.WaveRows, r)
		end
		for i, c in ipairs(Tele.WaveCands) do
			if i > 12 then break end
			local ok, v = pcall(c.Get)
			local r = U.Row(wg, 40)
			local hidden = c.Kind == "screen" and not Tele.Visible(c.Inst)
			U.Text({ Parent = r, Text = tostring(ok and v or "?"), Font = T.Bold, TextSize = 15, TextColor3 = hidden and T.Ter or T.Label, Position = UDim2.fromOffset(12, 0), Size = UDim2.new(0, 56, 1, 0) })
			U.Text({
				Parent = r, Text = (c.Kind == "screen" and (hidden and "hidden text  ·  " or "on screen  ·  ") or (c.Kind .. "  ·  ")) .. c.Label,
				Font = T.Mono, TextSize = 10, TextColor3 = T.Sec, Position = UDim2.fromOffset(70, 0), Size = UDim2.new(1, -150, 1, 0),
			})
			local use = U.Push(r, Cfg.WaveSource == c.Label and "In use" or "Use", Cfg.WaveSource == c.Label and "accent" or nil, function()
				Cfg.WaveSource = c.Label
				Store.Save()
				App.Flash("Wave now read from " .. c.Inst.Name, T.Green)
				for _, x in ipairs(App.WaveRows) do x:Destroy() end
				App.WaveRows = {}
			end, 64)
			use.AnchorPoint = Vector2.new(1, 0.5)
			use.Position = UDim2.new(1, -12, 0.5, 0)
			table.insert(App.WaveRows, r)
		end
	end)
	U.Push(wacts, "Automatic", nil, function()
		Cfg.WaveSource = false
		Store.Save()
		for _, r in ipairs(App.WaveRows) do r:Destroy() end
		App.WaveRows = {}
		App.Flash("Wave detection back to automatic", T.Sec)
	end)
	local world = U.Group(App.PS.Scroll, "In the world", 1)
	App.SwitchRow(world, "Floating tags", "Hash and name above each of your towers", "Tags", function() App.Layout() end)
	App.SwitchRow(world, "Glow", "Colour each of your towers by its hash", "Glow")
	App.SwitchRow(world, "Status HUD", "Small status card while the window is hidden or minimised", "StatusHud", function() pcall(App.UpdateHud) end)

	local keys = U.Group(App.PS.Scroll, "Keyboard", 2)
	App.KeyRow(keys, "Show / hide", "ToggleKey")
	App.KeyRow(keys, "Quit Eleven", "UnloadKey")
	U.KV(keys, "Cancel pick · unfocus · close inspector", "Esc")

	local about = U.Group(App.PAb.Scroll, "Eleven", 1)
	U.KV(about, "Version", VERSION)
	U.KV(about, "What it is", "Tower HUD and auto-replace for TDX")
	App.AboutExec = U.KV(about, "Executor", "")
	local help = U.Group(App.PAb.Scroll, "Something not working?", 2)
	local hr = U.Row(help, 66)
	U.Text({ Parent = hr, Text = "Copy a report of everything Eleven sees and send it in.", Font = T.Regular, TextSize = 12, TextColor3 = T.Sec, Position = UDim2.fromOffset(12, 8), Size = UDim2.new(1, -24, 0, 16) })
	local rb = U.Push(hr, "Copy Report", "accent", function() App.Report() end)
	rb.Position = UDim2.fromOffset(12, 32)
end

--// ==========================================================
--// NOTIFICATION (macOS-style banner, top-right)
--// ==========================================================
App.Note = U.New("Frame", {
	Parent = App.Root, BackgroundColor3 = Color3.fromRGB(44, 44, 48), BackgroundTransparency = 0.04, AnchorPoint = Vector2.new(1, 0),
	Position = UDim2.new(1, 360, 0, 14), Size = UDim2.fromOffset(330, 62), ZIndex = 20,
}, { U.Corner(14) })
U.Stroke(0.86, T.White, 1).Parent = App.Note
App.NoteIcon = U.New("Frame", { Parent = App.Note, BackgroundColor3 = T.White, Position = UDim2.fromOffset(12, 13), Size = UDim2.fromOffset(36, 36), ZIndex = 21 }, { U.Corner(9) })
U.New("UIGradient", { Rotation = 135, Color = T.Rainbow(0.65, 1), Parent = App.NoteIcon })
U.Text({ Parent = App.NoteIcon, Text = "11", Font = T.Black, TextSize = 16, TextColor3 = T.White, TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.fromScale(1, 1), ZIndex = 22 })
App.NoteTitle = U.Text({ Parent = App.Note, Text = "Eleven", Font = T.Bold, TextSize = 13, TextColor3 = T.Label, Position = UDim2.fromOffset(58, 11), Size = UDim2.new(1, -110, 0, 16), ZIndex = 21 })
U.Text({ Parent = App.Note, Text = "now", Font = T.Regular, TextSize = 11, TextColor3 = T.Sec, TextXAlignment = Enum.TextXAlignment.Right, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 12), Size = UDim2.fromOffset(40, 14), ZIndex = 21 })
App.NoteDot = U.New("Frame", { Parent = App.Note, BackgroundColor3 = T.Accent, Position = UDim2.fromOffset(104, 16), Size = UDim2.fromOffset(7, 7), ZIndex = 21 }, { U.Corner(UDim.new(1, 0)) })
App.NoteBody = U.Text({ Parent = App.Note, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Label, TextWrapped = true, TextYAlignment = Enum.TextYAlignment.Top, Position = UDim2.fromOffset(58, 29), Size = UDim2.new(1, -70, 0, 30), ZIndex = 21 })
App.NoteToken = 0
function App.Flash(text, col)
	if not App.Note or not App.Note.Parent then return end
	App.NoteToken += 1
	local tok = App.NoteToken
	App.NoteBody.Text = text
	App.NoteDot.BackgroundColor3 = col or T.Accent
	U.Tween(App.Note, 0.45, { Position = UDim2.new(1, -14, 0, 14) }, Enum.EasingStyle.Quint)
	task.delay(3.2, function()
		if tok ~= App.NoteToken or not Live.Alive then return end
		U.Tween(App.Note, 0.4, { Position = UDim2.new(1, 360, 0, 14) }, Enum.EasingStyle.Quint)
	end)
end

--// ==========================================================
--// MINIMISE (yellow) -> small dock pill
--// ==========================================================
App.Mini = U.Text({
	Class = "TextButton", Parent = App.Root, Text = "", BackgroundColor3 = T.Side, BackgroundTransparency = 0.04,
	AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 10), Size = UDim2.fromOffset(190, 34), Visible = false,
})
U.Corner(UDim.new(1, 0)).Parent = App.Mini
U.Stroke(0.86, T.White, 1).Parent = App.Mini
do
	local icon = U.New("Frame", { Parent = App.Mini, BackgroundColor3 = T.White, Position = UDim2.fromOffset(6, 5), Size = UDim2.fromOffset(24, 24) }, { U.Corner(UDim.new(1, 0)) })
	U.New("UIGradient", { Rotation = 135, Color = T.Rainbow(0.65, 1), Parent = icon })
	U.Text({ Parent = icon, Text = "11", Font = T.Black, TextSize = 11, TextColor3 = T.White, TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.fromScale(1, 1) })
end
App.MiniText = U.Text({ Parent = App.Mini, Text = "Eleven", Font = T.Font, TextSize = 13, TextColor3 = T.Label, Position = UDim2.fromOffset(38, 0), Size = UDim2.new(1, -48, 1, 0) })
function App.Minimize()
	App.Minimized = true
	U.Tween(App.Scale, 0.22, { Scale = (App.BaseScale or 1) * 0.86 })
	task.delay(0.2, function()
		if App.Minimized then
			App.Holder.Visible = false
			App.Mini.Visible = true
			pcall(App.UpdateHud)
			App.Mini.Size = UDim2.fromOffset(34, 34)
			U.Tween(App.Mini, 0.35, { Size = UDim2.fromOffset(190, 34) }, Enum.EasingStyle.Back)
		end
	end)
end
function App.Restore()
	App.Minimized = false
	pcall(App.UpdateHud)
	App.Mini.Visible = false
	App.Holder.Visible = true
	App.Scale.Scale = (App.BaseScale or 1) * 0.9
	U.Tween(App.Scale, 0.3, { Scale = App.BaseScale or 1 }, Enum.EasingStyle.Back)
end
App.Mini.MouseButton1Click:Connect(function() App.Restore() end)

--// ==========================================================
--// STATUS HUD  (small card, top-left, only while the window is hidden or minimised)
--// ==========================================================
App.Hud = U.New("ScreenGui", {
	Name = "ElevenHud", ResetOnSpawn = false, IgnoreGuiInset = true, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 59, Enabled = false,
})
App.HudCard = U.New("Frame", {
	Parent = App.Hud, BackgroundColor3 = T.Side, BackgroundTransparency = 0.1, Position = UDim2.fromOffset(14, 72),
	Size = UDim2.fromOffset(240, 0), AutomaticSize = Enum.AutomaticSize.Y,
}, { U.Corner(12), U.Pad(10, 12, 11, 12) })
U.Stroke(0.86, T.White, 1).Parent = App.HudCard
U.List(Enum.FillDirection.Vertical, 7).Parent = App.HudCard
do
	local head = U.New("Frame", { Parent = App.HudCard, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 20), LayoutOrder = 0 })
	local icon = U.New("Frame", { Parent = head, BackgroundColor3 = T.White, Size = UDim2.fromOffset(20, 20) }, { U.Corner(UDim.new(1, 0)) })
	U.New("UIGradient", { Rotation = 135, Color = T.Rainbow(0.65, 1), Parent = icon })
	U.Text({ Parent = icon, Text = "11", Font = T.Black, TextSize = 9, TextColor3 = T.White, TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.fromScale(1, 1) })
	U.Text({ Parent = head, Text = "Eleven", Font = T.Bold, TextSize = 13, TextColor3 = T.Label, Position = UDim2.fromOffset(28, 0), Size = UDim2.new(1, -28, 1, 0) })
	App.HudKey = U.Text({
		Parent = head, Text = "", Font = T.Regular, TextSize = 10, TextColor3 = T.Ter, TextXAlignment = Enum.TextXAlignment.Right,
		AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, 0), Size = UDim2.new(0, 110, 1, 0),
	})
end
function App.HudRow(order, title)
	local row = U.New("Frame", { Parent = App.HudCard, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = order })
	local dot = U.New("Frame", { Parent = row, BackgroundColor3 = T.Ter, Position = UDim2.fromOffset(0, 4), Size = UDim2.fromOffset(7, 7) }, { U.Corner(UDim.new(1, 0)) })
	U.Text({ Parent = row, Text = title, Font = T.Bold, TextSize = 11, TextColor3 = T.Sec, Position = UDim2.fromOffset(14, 0), Size = UDim2.new(1, -14, 0, 14) })
	local value = U.Text({
		Parent = row, Text = "", Font = T.Regular, TextSize = 12, TextColor3 = T.Label, TextWrapped = true,
		Position = UDim2.fromOffset(14, 15), Size = UDim2.new(1, -14, 0, 15), AutomaticSize = Enum.AutomaticSize.Y,
	})
	return { Row = row, Dot = dot, Value = value }
end
App.HudMatch = App.HudRow(1, "Match")
App.HudAR = App.HudRow(2, "Auto-replace")
App.HudAB = App.HudRow(3, "Abilities")
U.Text({
	Parent = App.HudCard, Text = "Click a row to turn it on / off  ·  drag to move", Font = T.Regular, TextSize = 10, TextColor3 = T.Ter,
	Size = UDim2.new(1, 0, 0, 12), LayoutOrder = 9,
})
if type(Cfg.HudPos) == "table" and type(Cfg.HudPos[1]) == "number" and type(Cfg.HudPos[2]) == "number" then
	local vp = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize or Vector2.new(1920, 1080)
	App.HudCard.Position = UDim2.fromOffset(math.clamp(Cfg.HudPos[1], 0, math.max(0, vp.X - 120)), math.clamp(Cfg.HudPos[2], 0, math.max(0, vp.Y - 60)))
end
-- the pointer in full-screen coordinates (the HUD ignores the top bar inset)
function App.Pointer(input)
	if input.UserInputType == Enum.UserInputType.Touch then
		return Vector2.new(input.Position.X, input.Position.Y) + S.GuiService:GetGuiInset()
	end
	return S.UserInputService:GetMouseLocation()
end
function App.Inside(gui, p)
	local a, sz = gui.AbsolutePosition, gui.AbsoluteSize
	return p.X >= a.X and p.X <= a.X + sz.X and p.Y >= a.Y and p.Y <= a.Y + sz.Y
end
On(S.UserInputService.InputBegan, function(input)
	if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then return end
	if not App.Hud.Enabled then return end
	local p = App.Pointer(input)
	if App.Inside(App.HudCard, p) then App.HudDrag = { From = p, Pos = App.HudCard.Position, Moved = false } end
end)
On(S.UserInputService.InputChanged, function(input)
	local d = App.HudDrag
	if d and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
		local delta = App.Pointer(input) - d.From
		if delta.Magnitude > 5 then d.Moved = true end
		if d.Moved then App.HudCard.Position = UDim2.fromOffset(d.Pos.X.Offset + delta.X, d.Pos.Y.Offset + delta.Y) end
	end
end)
On(S.UserInputService.InputEnded, function(input)
	local d = App.HudDrag
	if not d or (input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch) then return end
	App.HudDrag = nil
	if d.Moved then
		local pos = App.HudCard.Position
		Cfg.HudPos = { pos.X.Offset, pos.Y.Offset }
		Store.Save()
		return
	end
	-- a click (no drag) on a row switches that feature
	for _, x in ipairs({ { App.HudAR, "AutoReplace", "Auto-replace" }, { App.HudAB, "AutoAbility", "Auto-ability" } }) do
		if App.Inside(x[1].Row, d.From) then
			App.SetOption(x[2], not Cfg[x[2]])
			App.Flash(x[3] .. (Cfg[x[2]] and " on" or " off"), Cfg[x[2]] and T.Green or T.Sec)
			pcall(App.UpdateHud)
			return
		end
	end
end)
function App.UpdateHud(wave, cash)
	if wave ~= nil then App.HudWave = wave end
	if cash ~= nil then App.HudCash = cash end
	local show = Cfg.StatusHud and Live.Alive and (not App.Visible or App.Minimized) and true or false
	App.Hud.Enabled = show
	if not show then return end
	App.HudKey.Text = App.Minimized and "click the pill to open" or (Cfg.ToggleKey .. " to open")
	local mine = 0
	for _, e in ipairs(Reg.List) do if e.Mine and not e.Blocked then mine += 1 end end
	App.HudMatch.Value.Text = (App.HudWave ~= nil and ("Wave " .. tostring(App.HudWave)) or "Wave –")
		.. "  ·  " .. (App.HudCash ~= nil and ("$" .. U.Short(App.HudCash)) or "$–") .. "  ·  " .. mine .. (mine == 1 and " tower" or " towers")
	App.HudMatch.Dot.BackgroundColor3 = T.Accent
	-- auto-replace: what it's working on right now
	if not Cfg.AutoReplace then
		App.HudAR.Value.Text = "Off"
		App.HudAR.Dot.BackgroundColor3 = T.Ter
	else
		local work = {}
		for _, q in ipairs(AR.Queue) do table.insert(work, (q == AR.Placing and "placing " or "to place: ") .. q.Name .. (q ~= AR.Placing and q.Why and (" (" .. q.Why .. ")") or "")) end
		for job in pairs(AR.UpJobs) do table.insert(work, "upgrading " .. job.Name .. (job.Why ~= "upgrading" and (" (" .. job.Why .. ")") or "")) end
		if #work > 0 then
			-- at most 4 lines, so a long queue can't cover the screen
			local extra = #work - 4
			if extra > 0 then
				for _ = 1, extra do table.remove(work) end
				table.insert(work, "+" .. extra .. " more")
			end
			App.HudAR.Value.Text = table.concat(work, "\n")
			App.HudAR.Dot.BackgroundColor3 = T.Yellow
		else
			App.HudAR.Value.Text = string.format("On  ·  %d replaced  ·  %d upgrades", AR.Stats.Replaced, AR.Stats.Upgrades)
			App.HudAR.Dot.BackgroundColor3 = T.Green
		end
	end
	-- abilities: how many fired, and when the next one is ready
	if not Cfg.AutoAbility then
		App.HudAB.Value.Text = "Off"
		App.HudAB.Dot.BackgroundColor3 = T.Ter
	else
		local soon, any = math.huge, false
		for _, g in ipairs(AB.Collect()) do
			if g.Auto and AB.Allowed(g.Key) then
				any = true
				for _, ab in ipairs(g.Items) do
					if not AB.Ready(ab) then soon = math.min(soon, AB.Cooldown(ab)) end
				end
			end
		end
		local nextTxt = (any and soon < math.huge and soon > 0) and ("  ·  next in " .. math.ceil(soon) .. "s") or ""
		App.HudAB.Value.Text = any and ("On  ·  " .. AB.Used .. " used" .. nextTxt) or "On  ·  no abilities on your towers"
		App.HudAB.Dot.BackgroundColor3 = any and T.Green or T.Ter
	end
end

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
		if ok and cf and size then top = (cf.Position.Y + size.Y / 2) - part.Position.Y + 1.4 end
		t = {}
		t.Gui = U.New("BillboardGui", {
			Name = "ElevenTag", Adornee = part, AlwaysOnTop = true, LightInfluence = 0, MaxDistance = 260,
			Size = UDim2.fromOffset(220, 30), StudsOffsetWorldSpace = Vector3.new(0, top, 0), ResetOnSpawn = false,
		})
		t.Pill = U.New("Frame", {
			Parent = t.Gui, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(0, 24),
			AutomaticSize = Enum.AutomaticSize.X, BackgroundColor3 = Color3.fromRGB(36, 36, 40), BackgroundTransparency = 0.12,
		}, { U.Corner(7), U.Pad(0, 10, 0, 8), U.List(Enum.FillDirection.Horizontal, 6, nil, Enum.VerticalAlignment.Center) })
		t.Stroke = U.Stroke(0.85, T.White, 1)
		t.Stroke.Parent = t.Pill
		t.Chip = U.New("Frame", { Parent = t.Pill, Size = UDim2.fromOffset(8, 8), LayoutOrder = 1 }, { U.Corner(UDim.new(1, 0)) })
		t.Label = U.Text({ Parent = t.Pill, RichText = true, Font = T.Font, TextSize = 12, TextColor3 = T.Label, AutomaticSize = Enum.AutomaticSize.X, Size = UDim2.fromOffset(0, 20), LayoutOrder = 2 })
		t.Gui.Parent = App.Host
		App.Tags[e.M] = t
	end
	t.Seen = App.Frame
	t.Gui.Enabled = Cfg.Tags and App.Visible
	t.Chip.BackgroundColor3 = e.Color
	local txt = '<font color="' .. T.Hex(e.Color) .. '"><b>' .. (e.Hash ~= nil and ("#" .. U.Esc(tostring(e.Hash))) or "?") .. "</b></font>  " .. U.Esc(e.Name)
	if e.Level then txt = txt .. '  <font color="' .. T.Hex(T.Sec) .. '">Lv ' .. U.Esc(e.Level) .. "</font>" end
	if e.Mine then txt = txt .. '  <font color="' .. T.Hex(T.Accent) .. '">You</font>' end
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
--// SYNC (registry -> table, tags, glow, counters)
--// ==========================================================
function App.Sync()
	App.Frame += 1
	local shown, rows = {}, {}
	local total, mine, hidden, hashed = 0, 0, 0, 0
	for _, e in ipairs(Reg.List) do
		if e.Blocked then
			hidden += 1
		else
			total += 1
			if e.Mine then mine += 1 end
			if e.Mine and e.Hash ~= nil then hashed += 1 end
			if e.Mine then   -- only your own towers are listed, tagged and glowed
				table.insert(shown, e)
				local q = App.Query
				if q == "" or string.find(string.lower(e.Name), q, 1, true) or string.find("#" .. string.lower(tostring(e.Hash)), q, 1, true) then
					table.insert(rows, e)
				end
			end
		end
	end
	-- glow (max 31): selected, hovered, yours, the rest
	local ranked = table.clone(shown)
	local function prio(e) return (e.M == App.Sel and 0) or (e.M == App.Hover and 1) or (e.Mine and 2) or 3 end
	table.sort(ranked, function(a, b) return prio(a) < prio(b) end)
	for i, e in ipairs(ranked) do App.Light(e, i) end
	for m, h in pairs(App.Lights) do
		if App.LightSeen[m] ~= App.Frame then h:Destroy() App.Lights[m] = nil App.LightSeen[m] = nil end
	end
	for _, e in ipairs(shown) do App.Tag(e) end
	for m, t in pairs(App.Tags) do
		if t.Seen ~= App.Frame then t.Gui:Destroy() App.Tags[m] = nil end
	end
	-- table rows (pooled)
	local compact = App.InspPane.Visible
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
	App.Empty.Visible = #rows == 0
	if #rows == 0 and total > 0 then
		App.Empty.Text = (App.Query ~= "" and "No towers match \"" .. App.Search.Text .. "\"") or "None of the towers on the map are yours yet"
	elseif #rows == 0 then
		App.Empty.Text = "No towers yet\n\nPlace a tower - Eleven reads the game's own tower list.\nNothing after placing? Settings > Find Tower List."
	end
	App.PT.Sub.Text = string.format("%d placed  ·  %d with a hash", mine, hashed)
	App.Nav.Towers.Badge.Text = tostring(mine)
	App.MiniText.Text = "Eleven  ·  " .. mine .. " towers"
	-- inspector follows the selected tower (level changes, upgrades)
	if App.Sel then
		local e = App.FindEntry(App.Sel)
		if not e then
			-- the model was replaced (e.g. upgrade): follow the same tower by hash, then by position
			for _, x in ipairs(Reg.List) do
				if App.SelHash ~= nil and Hash.Same(x.Hash, App.SelHash) then e = x break end
			end
			if not e and App.SelPos then
				local bd = 6
				for _, x in ipairs(Reg.List) do
					local p = D.Pivot(x.M)
					if p and (p - App.SelPos).Magnitude < bd then e, bd = x, (p - App.SelPos).Magnitude end
				end
			end
			if e then
				local wasFocused = App.Focused == App.Sel
				App.Sel = e.M
				if wasFocused then App.Focused = nil App.Focus(e.M) end
			elseif not App.Sel.Parent then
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
		App.Flash("Camera on " .. (App.SelEntry and App.SelEntry.Name or m.Name) .. ". Press Esc to return.", T.Accent)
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
	App.Flash("Click any tower in the world. Esc cancels.", T.Yellow)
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
	table.insert(out, string.format("list: modules=%d tables=%d metas=%s swept=%d live=%d gc-objects=%d  |  remote log=%s calls=%d",
		#Hash.Sources, #Hash.Registries, tostring(next(Hash.Metas) ~= nil), #Hash.Swept, Hash.Stats.Live, Hash.Stats.Gc, Hash.Stats.Spy, Hash.Stats.Calls))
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
	table.insert(out, "WAVE SOURCES" .. (Cfg.WaveSource and ("  (pinned: " .. Cfg.WaveSource .. ")") or ""))
	for _, c in ipairs(Tele.WaveCands) do
		local ok, v = pcall(c.Get)
		table.insert(out, string.format("  %s  %-6s %s%s", tostring(ok and v or "?"), c.Kind, c.Label,
			(c.Kind == "screen" and not Tele.Visible(c.Inst)) and "  (hidden)" or ""))
	end
	table.insert(out, "")
	table.insert(out, "CONSOLE")
	for _, l in ipairs(Con.Lines) do table.insert(out, "  " .. l[3] .. " " .. l[1] .. " " .. l[2]) end
	local s = table.concat(out, "\n")
	print(s)
	U.Copy(s)
end
function App.Layout()
	for _, t in pairs(App.Tags) do t.Gui.Enabled = Cfg.Tags and App.Visible end
end
function App.SetVisible(v)
	App.Visible = v
	App.Root.Enabled = v
	pcall(App.UpdateHud)
	for _, t in pairs(App.Tags) do t.Gui.Enabled = Cfg.Tags and v end
	for _, h in pairs(App.Lights) do h.Enabled = Cfg.Glow and v end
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
			App.Flash("Key unchanged", T.Sec)
		elseif name == Cfg[other] then
			App.Flash(name .. " is already the key to " .. (other == "ToggleKey" and "show / hide" or "quit"), T.Yellow)
		else
			Cfg[bind.Key] = name
			Store.Save()
			App.Flash((bind.Key == "ToggleKey" and "Show / hide" or "Quit") .. " is now " .. name, T.Green)
		end
		pcall(function() bind.Btn.Text = Cfg[bind.Key] end)
		return
	end
	if input.KeyCode.Name == Cfg.UnloadKey and not gp then
		G.Eleven.Unload()
		return
	end
	if input.KeyCode.Name == Cfg.ToggleKey and not gp then
		App.SetVisible(not App.Visible)
		return
	end
	if input.KeyCode == Enum.KeyCode.Escape then
		if App.Mode then
			App.EndPick()
			App.Flash("Pick cancelled", T.Sec)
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
				App.Flash(h ~= nil and ("Picked #" .. tostring(h)) or "Picked. This tower has no hash in the game's data.", h ~= nil and T.Green or T.Yellow)
			else
				App.Flash("Nothing pickable there", T.Red)
			end
			return
		end
	end
end)

-- refresh sooner when models come and go (the rebuild itself is throttled)
-- (no workspace-wide DescendantAdded here: a match adds ~170 parts a second - enemies, shots, effects -
-- and each one used to force a full rebuild. The list refreshes twice a second instead, sooner when
-- Eleven itself changes something)

--// ==========================================================
--// LOOP
--// ==========================================================
App.T = { Stats = 0, Scan = 0, Sweep = 0, AR = 0 }
On(S.RunService.Heartbeat, function()
	if not Live.Alive then return end
	local now = os.clock()
	if now - App.T.Sweep > 3 then
		App.T.Sweep = now
		task.spawn(function() pcall(Hash.Sweep) end)
	end
	if now - App.T.Stats > 0.5 then
		App.T.Stats = now
		local okT, wave, cash, hp, max = pcall(Tele.Read)
		local exact = AR.GameCash()
		if exact then okT, cash = true, exact end
		local okH, errH = pcall(App.UpdateHud, okT and wave or nil, okT and cash or nil)
		if not okH then Con.Log("WARN", "status hud: " .. tostring(errH)) end
		local bits = {}
		if okT then
			if wave ~= nil then table.insert(bits, "Wave <b>" .. tostring(wave) .. "</b>") end
			if cash ~= nil then table.insert(bits, "Cash <b>$" .. U.Short(cash) .. "</b>") end
			if hp then table.insert(bits, "Base <b>" .. ((max and max > 0) and (math.floor(hp / max * 100) .. "%") or U.Short(hp)) .. "</b>") end
		end
		local nC = 0
		for _ in pairs(D.Containers) do nC += 1 end
		table.insert(bits, nC .. (nC == 1 and " folder" or " folders"))
		App.StatusL.Text = table.concat(bits, "   ·   ")
		App.StatusR.Text = (Cfg.AutoReplace and ("Auto-replace on" .. (#AR.Queue > 0 and (" · " .. #AR.Queue .. " waiting") or "") .. "   ·   ") or "")
			.. Cfg.ToggleKey .. " hide   ·   " .. Cfg.UnloadKey .. " quit"
		local okAB, errAB = pcall(AB.Step)
		if not okAB then Con.Log("WARN", "auto-ability: " .. tostring(errAB)) end
		if Cfg.Page == "Abilities" then pcall(App.UpdateAbilities) end
		if Cfg.Page == "Players" then pcall(App.UpdatePlayers) end
		App.Nav.Players.Badge.Text = tostring(#S.Players:GetPlayers())
		if App.SelEntry then pcall(App.UpdateInspStats, App.SelEntry) end
		if App.LoadoutFrom then
			App.LoadoutFrom.Text = AR.LoadoutBusy and "Scanning..." or AR.LoadoutFrom
			-- keep the "N placed" counts current
			local counts = {}
			for _, e in ipairs(Reg.List) do if e.Mine and e.Name then counts[AR.Key(e.Name)] = (counts[AR.Key(e.Name)] or 0) + 1 end end
			local parts = {}
			for _, n in ipairs(AR.Loadout) do table.insert(parts, tostring(counts[AR.Key(n)] or 0)) end
			local sig = table.concat(parts, ",")
			if sig ~= App.LoadoutCountSig then
				App.LoadoutCountSig = sig
				if App.RenderLoadout then pcall(App.RenderLoadout) end
			end
		end
		if now - AR.LoadoutScanAt > (AR.LoadoutFrom == "not found yet" and 10 or 45) then
			task.spawn(AR.ScanLoadout)
		end
		if App.WaveNow then
			App.WaveNow.Text = wave ~= nil and tostring(wave) or "–"
			App.CashNow.Text = cash ~= nil and ("$" .. U.Short(cash)) or "–"
			App.BaseNow.Text = hp and ((max and max > 0) and (math.floor(hp / max * 100) .. "%") or U.Short(hp)) or "–"
			local u = Tele.WaveUsed
			App.WaveFrom.Text = u and ((Cfg.WaveSource and "pinned  ·  " or "") .. (u.Kind == "screen" and "screen text " or (u.Kind .. " ")) .. u.Inst.Name) or "nothing found"
		end
		if App.ARFormat then
			App.ARFormat.Text = AR.Tpl and (AR.TplSaved and "Remembered from last time" or "Learned") or "Place one tower by hand"
			App.ARFormat.TextColor3 = AR.Tpl and T.Green or T.Yellow
			App.ARSell.Text = AR.Hooked() and "Watching sell calls" or "Unavailable - low-health only"
			App.ARSell.TextColor3 = AR.Hooked() and T.Green or T.Yellow
			local parts = {}
			for _, q in ipairs(AR.Queue) do table.insert(parts, q.Name .. (q.Why and (" (" .. q.Why .. ")") or "")) end
			for job in pairs(AR.UpJobs) do table.insert(parts, job.Name .. " (" .. job.Why .. ")") end
			App.ARWait.Text = #parts > 0 and table.concat(parts, ",  ") or "nothing"
			App.ARCount.Text = string.format("%d replaced  ·  %d upgrades  ·  %d died  ·  %d sold", AR.Stats.Replaced, AR.Stats.Upgrades, AR.Stats.Died, AR.Stats.Sold)
		end
		local hasList = Hash.HasList()
		App.SpyDot.BackgroundColor3 = (hasList and Hash.Stats.Live > 0) and T.Green or (nC > 0 and T.Yellow or T.Red)
		App.SpyText.Text = Hash.Scanning and "Searching..." or (hasList and ("Game list  ·  " .. Hash.Stats.Live .. " live") or (nC > 0 and "Folders only" or "Not found yet"))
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
	end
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
		pcall(App.Unfocus)
		for _, t in pairs(App.Tags) do pcall(function() t.Gui:Destroy() end) end
		pcall(function() App.Root:Destroy() end)
		pcall(function() App.World:Destroy() end)
		pcall(function() App.Hud:Destroy() end)
		print("[Eleven] unloaded")
	end,
	Hash = Hash, Registry = Reg, Containers = D.Containers, Version = VERSION, AR = AR, App = App,
}

App.Root.Parent = App.Host
App.Hud.Parent = App.Host
App.World.Parent = App.Host
App.Go(Cfg.Page)

Con.Log("INFO", "Eleven " .. VERSION .. " loaded  ·  " .. Cfg.ToggleKey .. " hides  ·  " .. Cfg.UnloadKey .. " quits")
local execInfo = string.format("hook %s  ·  gc %s  ·  clipboard %s",
	typeof(hookmetamethod) == "function" and "yes" or "no", typeof(getgc) == "function" and "yes" or "no",
	(typeof(setclipboard) == "function" or typeof(toclipboard) == "function") and "yes" or "no")
Con.Log("INFO", "executor: " .. execInfo)
if Store.Renamed then Con.Log("INFO", "renamed your old settings file " .. Store.OldFile .. " to " .. Store.File) end
App.AboutExec.Text = execInfo
-- always watch the tower remotes (cheap: only place / upgrade / sell calls are looked at), so the
-- placement format, sells and upgrade paths are learned before auto-replace is ever switched on.
-- The Console only shows those calls when "Log tower remotes" is on.
if Cfg.PlaceFormat then
	local okT, loaded = pcall(AR.LoadTpl)
	Con.Log("INFO", (okT and loaded) and "auto-replace remembered the placement format from last time" or "the saved placement format no longer fits - place one tower by hand")
end
if not Hash.InstallSpy() then Con.Log("INFO", "no remote hook on this executor (" .. Hash.Stats.Spy .. ") - auto-replace can only replace towers seen at low health") end
Con.Log("INFO", "the tower list is rebuilt from the game's own data every refresh - no remote capture needed")
do
	local rem = S.ReplicatedStorage:FindFirstChild("Remotes")
	if rem then
		local names = {}
		for _, r in ipairs(rem:GetChildren()) do if Hash.Watched(r) then table.insert(names, r.Name) end end
		if #names > 0 then Con.Log("INFO", "tower remotes: " .. table.concat(names, ", ")) end
	end
end
pcall(D.Scan)
pcall(Reg.Rebuild)
pcall(App.Sync)
App.Scale.Scale = (App.BaseScale or 1) * 0.92
U.Tween(App.Scale, 0.45, { Scale = App.BaseScale or 1 }, Enum.EasingStyle.Back)
task.delay(0.6, function() App.Flash("Ready. Looking for the game's tower list...", T.Green) end)
task.delay(1.5, function() if Live.Alive then Hash.DeepScan(true) end end)
task.spawn(function() if Live.Alive then AR.ScanLoadout() end end)
-- the game fills in / changes the loadout slots on you: pick that up straight away
On(LP.AttributeChanged, function(attr)
	if string.match(attr, "^Loadout") then
		AR.LoadoutScanAt = -math.huge
		task.defer(AR.ScanLoadout)
	end
end)
