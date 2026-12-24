-- Auto Server Hop UI - Delta X (429 Fix + External API Auto-Filter + Horizontal Log)
if not game:IsLoaded() then
	game.Loaded:Wait()
end

local Players = game:GetService("Players")
local TeleportService = game:GetService("TeleportService")
local HttpService = game:GetService("HttpService")
local UserInputService = game:GetService("UserInputService")
local CoreGui = game:GetService("CoreGui")

local player = Players.LocalPlayer
local SAVE_FILE = "bf_auto_hop_config.json"
local SEA_JOBS_FILE = "bf_sea_jobs.json"
local VISITED_FILE = "bf_visited_servers.json"
local HIDDEN_FILE = "bf_hidden_servers.json"
local SERVERS_CACHE_FILE = "bf_servers_cache.json"
local API_SOURCES_FILE = "bf_api_sources.json"
local SCRIPT_FILE = "bf_hop_script.lua"

local SEA_PLACE_IDS = {
	[1] = 2753915549, -- Sea 1
	[2] = 4442272183, -- Sea 2
	[3] = 7449423635, -- Sea 3
}

local DEFAULT_API_SOURCES = {
	{
		name = "roblox_public",
		url = "https://games.roblox.com/v1/games/{placeId}/servers/Public?sortOrder={sortOrder}&limit=100{cursor}",
		enabled = true,
		score = 100,
		fails = 0,
		cooldownUntil = 0
	}
}

local function detectCurrentSea()
	if game.PlaceId == SEA_PLACE_IDS[1] then return 1 end
	if game.PlaceId == SEA_PLACE_IDS[2] then return 2 end
	if game.PlaceId == SEA_PLACE_IDS[3] then return 3 end
	return 1
end

local currentSea = detectCurrentSea()
local selectedSea = currentSea

local config = {
	minutes = 15,
	enabled = false,
	minimized = false,
	hideAllServers = false,
	lastJobId = "",
	cacheTtlSec = 45
}

local seaJobIds = { ["1"] = "", ["2"] = "", ["3"] = "" }
local visitedServers = {}
local failedServers = {}
local hiddenServers = {}
local fetchedServers = {}
local lastFetchClock = 0
local jobQueue = {}
local fallbackJobs = {}
local apiSources = {}

local sortToggle = false
local hopping = false
local fetchingApi = false
local retryConn = nil

local function getNowString()
	local ok, t = pcall(function() return os.date("%H:%M:%S") end)
	if ok and type(t) == "string" then return t end
	local sec = math.floor(workspace.DistributedGameTime)
	return string.format("%02d:%02d:%02d", math.floor(sec / 3600) % 24, math.floor(sec / 60) % 60, sec % 60)
end

local function hasFileApi()
	return typeof(isfile) == "function" and typeof(readfile) == "function" and typeof(writefile) == "function"
end

local function safeReadJson(path)
	if not hasFileApi() then return nil end
	local ok, raw = pcall(function()
		if isfile(path) then return readfile(path) end
		return nil
	end)
	if ok and type(raw) == "string" and raw ~= "" then
		local okDec, decoded = pcall(function() return HttpService:JSONDecode(raw) end)
		if okDec and type(decoded) == "table" then return decoded end
	end
	return nil
end

local function safeWriteJson(path, tbl)
	if typeof(writefile) ~= "function" then return end
	pcall(function()
		writefile(path, HttpService:JSONEncode(tbl))
	end)
end

local function normalizeApiSources(rawList)
	local out = {}
	local seenUrl = {}

	if type(rawList) == "table" then
		for i, item in ipairs(rawList) do
			if type(item) == "table" and type(item.url) == "string" and item.url ~= "" and not seenUrl[item.url] then
				seenUrl[item.url] = true
				table.insert(out, {
					name = tostring(item.name or ("api_" .. i)),
					url = item.url,
					enabled = item.enabled ~= false,
					score = tonumber(item.score) or 100,
					fails = tonumber(item.fails) or 0,
					cooldownUntil = tonumber(item.cooldownUntil) or 0
				})
			end
		end
	end

	if #out == 0 then
		for _, d in ipairs(DEFAULT_API_SOURCES) do
			table.insert(out, {
				name = d.name,
				url = d.url,
				enabled = d.enabled,
				score = d.score,
				fails = d.fails,
				cooldownUntil = d.cooldownUntil
			})
		end
	end

	return out
end

local function saveApiSources()
	safeWriteJson(API_SOURCES_FILE, apiSources)
end

local function loadAllData()
	local saved = safeReadJson(SAVE_FILE)
	if saved then
		local m = tonumber(saved.minutes)
		if m and m > 0 then config.minutes = m end
		config.enabled = saved.enabled == true
		config.minimized = saved.minimized == true
		config.hideAllServers = saved.hideAllServers == true
		if type(saved.lastJobId) == "string" then config.lastJobId = saved.lastJobId end
		if tonumber(saved.cacheTtlSec) then config.cacheTtlSec = math.clamp(tonumber(saved.cacheTtlSec), 10, 300) end
	end

	local jobs = safeReadJson(SEA_JOBS_FILE)
	if jobs then
		for k = 1, 3 do
			local sk = tostring(k)
			if type(jobs[sk]) == "string" then seaJobIds[sk] = jobs[sk] end
		end
	end
	if game.JobId ~= "" then seaJobIds[tostring(currentSea)] = game.JobId end

	local visited = safeReadJson(VISITED_FILE)
	if visited then visitedServers = visited end
	if game.JobId ~= "" then visitedServers[game.JobId] = os.time() end

	local hidden = safeReadJson(HIDDEN_FILE)
	if hidden then hiddenServers = hidden end

	local cached = safeReadJson(SERVERS_CACHE_FILE)
	if type(cached) == "table" then
		if type(cached.servers) == "table" then
			fetchedServers = cached.servers
		else
			fetchedServers = cached
		end
	end

	local loadedApis = safeReadJson(API_SOURCES_FILE)
	apiSources = normalizeApiSources(loadedApis)
	if not loadedApis and typeof(writefile) == "function" then
		saveApiSources()
	end
end

local function saveAllData()
	safeWriteJson(SAVE_FILE, {
		minutes = config.minutes,
		enabled = config.enabled,
		minimized = config.minimized,
		hideAllServers = config.hideAllServers,
		lastJobId = config.lastJobId,
		cacheTtlSec = config.cacheTtlSec
	})
	safeWriteJson(SEA_JOBS_FILE, seaJobIds)
	safeWriteJson(VISITED_FILE, visitedServers)
	safeWriteJson(HIDDEN_FILE, hiddenServers)
	safeWriteJson(SERVERS_CACHE_FILE, {
		savedAt = os.time(),
		sea = selectedSea,
		servers = fetchedServers
	})
	saveApiSources()
end

loadAllData()

local function getDeltaGuiParent()
	if typeof(gethui) == "function" then
		local okH, ui = pcall(gethui)
		if okH and typeof(ui) == "Instance" then return ui end
	end
	local okCore = pcall(function()
		local f = Instance.new("Folder")
		f.Parent = CoreGui
		f:Destroy()
	end)
	if okCore then return CoreGui end
	return player:WaitForChild("PlayerGui")
end

local guiParent = getDeltaGuiParent()
pcall(function()
	local old = guiParent:FindFirstChild("BFAutoHopUI")
	if old then old:Destroy() end
end)

local screenGui = Instance.new("ScreenGui")
screenGui.Name = "BFAutoHopUI"
screenGui.ResetOnSpawn = false
screenGui.IgnoreGuiInset = true
screenGui.DisplayOrder = 100
screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
screenGui.Parent = guiParent

local function addCorner(inst, r)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, r)
	c.Parent = inst
end

local function addStroke(inst, color, thickness)
	local s = Instance.new("UIStroke")
	s.Color = color
	s.Thickness = thickness or 1
	s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	s.Parent = inst
end

local function makeDraggable(frame, handle)
	handle = handle or frame
	local dragging = false
	local dragStart, startPos

	handle.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = true
			dragStart = input.Position
			startPos = frame.Position
		end
	end)

	UserInputService.InputChanged:Connect(function(input)
		if not dragging then return end
		if input.UserInputType ~= Enum.UserInputType.Touch and input.UserInputType ~= Enum.UserInputType.MouseMovement then return end
		local delta = input.Position - dragStart
		local vp = (workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize) or Vector2.new(1280, 720)
		local sz = frame.AbsoluteSize
		local x = math.clamp(startPos.X.Offset + delta.X, 4, math.max(4, vp.X - sz.X - 4))
		local y = math.clamp(startPos.Y.Offset + delta.Y, 4, math.max(4, vp.Y - sz.Y - 4))
		frame.Position = UDim2.new(0, x, 0, y)
	end)

	UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = false
		end
	end)
end

-- HUD giữa cạnh trên
local hud = Instance.new("Frame")
hud.Size = UDim2.new(0, 232, 0, 32)
hud.Position = UDim2.new(0.5, -116, 0, 8)
hud.BackgroundColor3 = Color3.fromRGB(22, 26, 38)
hud.BorderSizePixel = 0
hud.Parent = screenGui
addCorner(hud, 9)
addStroke(hud, Color3.fromRGB(0, 229, 255), 1.3)

local hudLabel = Instance.new("TextLabel")
hudLabel.Size = UDim2.new(1, -10, 1, 0)
hudLabel.Position = UDim2.new(0, 5, 0, 0)
hudLabel.BackgroundTransparency = 1
hudLabel.Font = Enum.Font.GothamBold
hudLabel.TextSize = 12
hudLabel.TextColor3 = Color3.fromRGB(240, 248, 255)
hudLabel.Text = "S" .. currentSea .. " | OFF | 00:00"
hudLabel.Parent = hud
makeDraggable(hud, hud)

-- Menu ngang (2 cột: Controls trái, Log phải)
local PANEL_W, PANEL_H = 580, 244
local panel = Instance.new("Frame")
panel.Size = UDim2.new(0, PANEL_W, 0, PANEL_H)
panel.Position = UDim2.new(0.5, -math.floor(PANEL_W / 2), 0, 46)
panel.BackgroundColor3 = Color3.fromRGB(18, 22, 34)
panel.BorderSizePixel = 0
panel.Parent = screenGui
addCorner(panel, 12)
addStroke(panel, Color3.fromRGB(0, 229, 255), 1.2)

local header = Instance.new("Frame")
header.Size = UDim2.new(1, 0, 0, 32)
header.BackgroundColor3 = Color3.fromRGB(30, 36, 54)
header.BorderSizePixel = 0
header.Parent = panel
addCorner(header, 12)

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, -262, 1, 0)
title.Position = UDim2.new(0, 10, 0, 0)
title.BackgroundTransparency = 1
title.TextXAlignment = Enum.TextXAlignment.Left
title.Font = Enum.Font.GothamBold
title.TextSize = 11
title.TextColor3 = Color3.fromRGB(0, 229, 255)
title.Text = "BF HOP NGANG - SEA " .. currentSea
title.Parent = header

local reloadApiBtn = Instance.new("TextButton")
reloadApiBtn.Size = UDim2.new(0, 66, 0, 22)
reloadApiBtn.Position = UDim2.new(1, -246, 0.5, -11)
reloadApiBtn.BackgroundColor3 = Color3.fromRGB(64, 52, 108)
reloadApiBtn.TextColor3 = Color3.fromRGB(235, 225, 255)
reloadApiBtn.Font = Enum.Font.GothamBold
reloadApiBtn.TextSize = 10
reloadApiBtn.Text = "API FILE"
reloadApiBtn.Parent = header
addCorner(reloadApiBtn, 6)

local clockBtn = Instance.new("TextButton")
clockBtn.Size = UDim2.new(0, 72, 0, 22)
clockBtn.Position = UDim2.new(1, -174, 0.5, -11)
clockBtn.BackgroundColor3 = Color3.fromRGB(28, 52, 74)
clockBtn.TextColor3 = Color3.fromRGB(160, 245, 255)
clockBtn.Font = Enum.Font.Code
clockBtn.TextSize = 10
clockBtn.Text = getNowString()
clockBtn.Parent = header
addCorner(clockBtn, 6)

local clearLogBtn = Instance.new("TextButton")
clearLogBtn.Size = UDim2.new(0, 62, 0, 22)
clearLogBtn.Position = UDim2.new(1, -98, 0.5, -11)
clearLogBtn.BackgroundColor3 = Color3.fromRGB(52, 60, 84)
clearLogBtn.TextColor3 = Color3.fromRGB(235, 245, 255)
clearLogBtn.Font = Enum.Font.GothamBold
clearLogBtn.TextSize = 10
clearLogBtn.Text = "XÓA LOG"
clearLogBtn.Parent = header
addCorner(clearLogBtn, 6)

local miniBtn = Instance.new("TextButton")
miniBtn.Size = UDim2.new(0, 28, 0, 22)
miniBtn.Position = UDim2.new(1, -32, 0.5, -11)
miniBtn.BackgroundColor3 = Color3.fromRGB(0, 150, 195)
miniBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
miniBtn.Font = Enum.Font.GothamBold
miniBtn.TextSize = 14
miniBtn.Text = "-"
miniBtn.Parent = header
addCorner(miniBtn, 6)
makeDraggable(panel, header)

local body = Instance.new("Frame")
body.Size = UDim2.new(1, 0, 1, -32)
body.Position = UDim2.new(0, 0, 0, 32)
body.BackgroundTransparency = 1
body.Parent = panel

-- Cột trái
local leftCol = Instance.new("Frame")
leftCol.Size = UDim2.new(0, 336, 1, -12)
leftCol.Position = UDim2.new(0, 8, 0, 6)
leftCol.BackgroundTransparency = 1
leftCol.Parent = body

local seaButtons = {}
for s = 1, 3 do
	local btn = Instance.new("TextButton")
	btn.Size = UDim2.new(0, 106, 0, 24)
	btn.Position = UDim2.new(0, (s - 1) * 115, 0, 0)
	btn.Font = Enum.Font.GothamBold
	btn.TextSize = 11
	btn.TextColor3 = Color3.fromRGB(255, 255, 255)
	btn.Text = "SEA " .. s
	btn.Parent = leftCol
	addCorner(btn, 6)
	seaButtons[s] = btn
end

local seaJobLabel = Instance.new("TextLabel")
seaJobLabel.Size = UDim2.new(1, -68, 0, 24)
seaJobLabel.Position = UDim2.new(0, 0, 0, 29)
seaJobLabel.BackgroundColor3 = Color3.fromRGB(30, 36, 52)
seaJobLabel.TextXAlignment = Enum.TextXAlignment.Left
seaJobLabel.Font = Enum.Font.Code
seaJobLabel.TextSize = 10
seaJobLabel.TextColor3 = Color3.fromRGB(160, 245, 255)
seaJobLabel.Parent = leftCol
addCorner(seaJobLabel, 6)

local copyJobBtn = Instance.new("TextButton")
copyJobBtn.Size = UDim2.new(0, 62, 0, 24)
copyJobBtn.Position = UDim2.new(1, -62, 0, 29)
copyJobBtn.BackgroundColor3 = Color3.fromRGB(40, 96, 140)
copyJobBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
copyJobBtn.Font = Enum.Font.GothamBold
copyJobBtn.TextSize = 10
copyJobBtn.Text = "COPY ID"
copyJobBtn.Parent = leftCol
addCorner(copyJobBtn, 6)

local jobInput = Instance.new("TextBox")
jobInput.Size = UDim2.new(1, -76, 0, 26)
jobInput.Position = UDim2.new(0, 0, 0, 58)
jobInput.BackgroundColor3 = Color3.fromRGB(38, 45, 64)
jobInput.TextColor3 = Color3.fromRGB(255, 255, 255)
jobInput.PlaceholderText = "Nhập JobId..."
jobInput.PlaceholderColor3 = Color3.fromRGB(145, 160, 185)
jobInput.Font = Enum.Font.Code
jobInput.TextSize = 11
jobInput.ClearTextOnFocus = false
jobInput.Text = config.lastJobId
jobInput.Parent = leftCol
addCorner(jobInput, 6)

local joinJobBtn = Instance.new("TextButton")
joinJobBtn.Size = UDim2.new(0, 70, 0, 26)
joinJobBtn.Position = UDim2.new(1, -70, 0, 58)
joinJobBtn.BackgroundColor3 = Color3.fromRGB(24, 128, 175)
joinJobBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
joinJobBtn.Font = Enum.Font.GothamBold
joinJobBtn.TextSize = 11
joinJobBtn.Text = "JOIN ID"
joinJobBtn.Parent = leftCol
addCorner(joinJobBtn, 6)

local timeLabel = Instance.new("TextLabel")
timeLabel.Size = UDim2.new(0, 96, 0, 28)
timeLabel.Position = UDim2.new(0, 0, 0, 90)
timeLabel.BackgroundTransparency = 1
timeLabel.TextXAlignment = Enum.TextXAlignment.Left
timeLabel.Font = Enum.Font.Gotham
timeLabel.TextSize = 12
timeLabel.TextColor3 = Color3.fromRGB(220, 230, 245)
timeLabel.Text = "Thời gian (phút):"
timeLabel.Parent = leftCol

local timeBox = Instance.new("TextBox")
timeBox.Size = UDim2.new(0, 58, 0, 28)
timeBox.Position = UDim2.new(0, 100, 0, 90)
timeBox.BackgroundColor3 = Color3.fromRGB(38, 45, 64)
timeBox.TextColor3 = Color3.fromRGB(255, 255, 255)
timeBox.Font = Enum.Font.GothamBold
timeBox.TextSize = 12
timeBox.ClearTextOnFocus = false
timeBox.Text = tostring(config.minutes)
timeBox.Parent = leftCol
addCorner(timeBox, 6)

local switchBtn = Instance.new("TextButton")
switchBtn.Size = UDim2.new(0, 170, 0, 28)
switchBtn.Position = UDim2.new(1, -170, 0, 90)
switchBtn.Font = Enum.Font.GothamBold
switchBtn.TextSize = 11
switchBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
switchBtn.Parent = leftCol
addCorner(switchBtn, 6)

local hopNowBtn = Instance.new("TextButton")
hopNowBtn.Size = UDim2.new(1, 0, 0, 32)
hopNowBtn.Position = UDim2.new(0, 0, 0, 124)
hopNowBtn.BackgroundColor3 = Color3.fromRGB(36, 98, 148)
hopNowBtn.TextColor3 = Color3.fromRGB(225, 250, 255)
hopNowBtn.Font = Enum.Font.GothamBold
hopNowBtn.TextSize = 12
hopNowBtn.Text = "TỰ LẤY JOBID & VÀO NGAY"
hopNowBtn.Parent = leftCol
addCorner(hopNowBtn, 7)

local fetchServersBtn = Instance.new("TextButton")
fetchServersBtn.Size = UDim2.new(0, 80, 0, 28)
fetchServersBtn.Position = UDim2.new(0, 0, 0, 162)
fetchServersBtn.BackgroundColor3 = Color3.fromRGB(48, 86, 132)
fetchServersBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
fetchServersBtn.Font = Enum.Font.GothamBold
fetchServersBtn.TextSize = 10
fetchServersBtn.Text = "LẤY SV"
fetchServersBtn.Parent = leftCol
addCorner(fetchServersBtn, 6)

local hideAllBtn = Instance.new("TextButton")
hideAllBtn.Size = UDim2.new(0, 86, 0, 28)
hideAllBtn.Position = UDim2.new(0, 85, 0, 162)
hideAllBtn.BackgroundColor3 = Color3.fromRGB(130, 56, 70)
hideAllBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
hideAllBtn.Font = Enum.Font.GothamBold
hideAllBtn.TextSize = 10
hideAllBtn.Text = "ẨN HẾT SV"
hideAllBtn.Parent = leftCol
addCorner(hideAllBtn, 6)

local showAllBtn = Instance.new("TextButton")
showAllBtn.Size = UDim2.new(0, 84, 0, 28)
showAllBtn.Position = UDim2.new(0, 176, 0, 162)
showAllBtn.BackgroundColor3 = Color3.fromRGB(46, 102, 82)
showAllBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
showAllBtn.Font = Enum.Font.GothamBold
showAllBtn.TextSize = 10
showAllBtn.Text = "HIỆN LẠI"
showAllBtn.Parent = leftCol
addCorner(showAllBtn, 6)

local clearCacheBtn = Instance.new("TextButton")
clearCacheBtn.Size = UDim2.new(0, 66, 0, 28)
clearCacheBtn.Position = UDim2.new(1, -66, 0, 162)
clearCacheBtn.BackgroundColor3 = Color3.fromRGB(60, 70, 98)
clearCacheBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
clearCacheBtn.Font = Enum.Font.GothamBold
clearCacheBtn.TextSize = 10
clearCacheBtn.Text = "CLR"
clearCacheBtn.Parent = leftCol
addCorner(clearCacheBtn, 6)

-- Cột phải: Log
local rightCol = Instance.new("Frame")
rightCol.Size = UDim2.new(0, 222, 1, -12)
rightCol.Position = UDim2.new(0, 350, 0, 6)
rightCol.BackgroundColor3 = Color3.fromRGB(12, 15, 24)
rightCol.BorderSizePixel = 0
rightCol.Parent = body
addCorner(rightCol, 8)
addStroke(rightCol, Color3.fromRGB(45, 58, 88), 1)

local logTitle = Instance.new("TextLabel")
logTitle.Size = UDim2.new(1, -12, 0, 22)
logTitle.Position = UDim2.new(0, 6, 0, 2)
logTitle.BackgroundTransparency = 1
logTitle.TextXAlignment = Enum.TextXAlignment.Left
logTitle.Font = Enum.Font.GothamBold
logTitle.TextSize = 10
logTitle.TextColor3 = Color3.fromRGB(120, 220, 255)
logTitle.Text = "LOG HOẠT ĐỘNG"
logTitle.Parent = rightCol

local logScroll = Instance.new("ScrollingFrame")
logScroll.Size = UDim2.new(1, -10, 1, -28)
logScroll.Position = UDim2.new(0, 5, 0, 24)
logScroll.BackgroundTransparency = 1
logScroll.BorderSizePixel = 0
logScroll.ScrollBarThickness = 4
logScroll.CanvasSize = UDim2.new(0, 0, 0, 0)
logScroll.Parent = rightCol

local logLayout = Instance.new("UIListLayout")
logLayout.Padding = UDim.new(0, 3)
logLayout.SortOrder = Enum.SortOrder.LayoutOrder
logLayout.Parent = logScroll

local logOrder = 0
local function addLog(msg, color)
	logOrder += 1
	local line = Instance.new("TextLabel")
	line.LayoutOrder = logOrder
	line.Size = UDim2.new(1, -6, 0, 0)
	line.AutomaticSize = Enum.AutomaticSize.Y
	line.BackgroundTransparency = 1
	line.TextXAlignment = Enum.TextXAlignment.Left
	line.TextWrapped = true
	line.Font = Enum.Font.Code
	line.TextSize = 10
	line.TextColor3 = color or Color3.fromRGB(205, 220, 240)
	line.Text = string.format("[%s] %s", getNowString(), tostring(msg))
	line.Parent = logScroll

	task.defer(function()
		logScroll.CanvasSize = UDim2.new(0, 0, 0, logLayout.AbsoluteContentSize.Y + 8)
		logScroll.CanvasPosition = Vector2.new(0, math.max(0, logLayout.AbsoluteContentSize.Y - logScroll.AbsoluteSize.Y + 8))
	end)
end

local function refreshSeaUI()
	for s = 1, 3 do
		seaButtons[s].BackgroundColor3 = (s == selectedSea)
			and Color3.fromRGB(0, 145, 190)
			or Color3.fromRGB(36, 42, 60)
	end
	local id = seaJobIds[tostring(selectedSea)]
	if not id or id == "" then id = "Chưa có" end
	seaJobLabel.Text = string.format(" S%d: %s", selectedSea, id)
	title.Text = "BF HOP NGANG - SEA " .. selectedSea
end

for s = 1, 3 do
	seaButtons[s].MouseButton1Click:Connect(function()
		selectedSea = s
		refreshSeaUI()
		addLog("Xem Sea " .. s)
	end)
end

local function setClipboardSafe(text)
	local clip = setclipboard or toclipboard or (delta and delta.setclipboard)
	if typeof(clip) == "function" then
		pcall(clip, text)
		return true
	end
	return false
end

local function sanitizeJobId(raw)
	local s = tostring(raw or "")
	return string.gsub(s, "[\r\n%s\"']", "")
end

local function isValidJobIdFormat(id)
	return type(id) == "string"
		and string.match(id, "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$") ~= nil
end

local function getTargetPlaceId()
	return SEA_PLACE_IDS[selectedSea] or game.PlaceId
end

local function precheckServerEntry(srv, maxPing)
	maxPing = maxPing or 500
	if type(srv) ~= "table" then return false, "rỗng" end
	local id = sanitizeJobId(srv.id)
	if not isValidJobIdFormat(id) then return false, "sai UUID" end
	if id == game.JobId then return false, "SV hiện tại" end
	if config.hideAllServers or hiddenServers[id] then return false, "đang ẩn" end
	if failedServers[id] and (os.time() - failedServers[id]) < 600 then return false, "lỗi gần đây" end

	local playing = tonumber(srv.playing) or 0
	local maxPlayers = tonumber(srv.maxPlayers) or 12
	local ping = tonumber(srv.ping) or 999
	if playing <= 0 then return false, "0 người" end
	if playing >= maxPlayers then return false, "đầy" end
	if ping > maxPing then return false, "ping cao" end
	return true, string.format("OK %d/%d", playing, maxPlayers)
end

local function checkJobIdBeforeJoin(rawId)
	local id = sanitizeJobId(rawId)
	if not isValidJobIdFormat(id) then
		addLog("Check ID: sai UUID.", Color3.fromRGB(255, 190, 90))
		return false
	end
	if id == game.JobId then
		addLog("Check ID: đang ở SV này.", Color3.fromRGB(255, 210, 110))
		return false
	end
	for _, srv in ipairs(fetchedServers) do
		if sanitizeJobId(srv.id) == id then
			local ok, reason = precheckServerEntry(srv, 9999)
			addLog("Check ID: " .. reason, ok and Color3.fromRGB(130, 255, 170) or Color3.fromRGB(255, 180, 110))
			return ok
		end
	end
	return true
end

local function queueSelfAfterTeleport()
	if not (typeof(isfile) == "function" and isfile(SCRIPT_FILE)) then return end
	local queueFn = queue_on_teleport or (delta and delta.queue_on_teleport)
	if typeof(queueFn) == "function" then
		pcall(function()
			queueFn([[
				if not game:IsLoaded() then game.Loaded:Wait() end
				task.wait(3)
				if isfile and readfile and isfile("bf_hop_script.lua") then
					loadstring(readfile("bf_hop_script.lua"))()
				end
			]])
		end)
	end
end

local function teleportToJobId(targetJobId, reason)
	targetJobId = sanitizeJobId(targetJobId)
	if targetJobId == "" then
		addLog("JobId rỗng.", Color3.fromRGB(255, 190, 90))
		return false
	end

	local primaryPlaceId = getTargetPlaceId()
	local fallbackPlaceId = game.PlaceId

	config.lastJobId = targetJobId
	seaJobIds[tostring(selectedSea)] = targetJobId
	saveAllData()
	refreshSeaUI()
	queueSelfAfterTeleport()

	local triedFallback = false
	local conn
	conn = TeleportService.TeleportInitFailed:Connect(function(plr, result, errorMessage)
		if plr ~= player then return end
		failedServers[targetJobId] = os.time()
		addLog(string.format("TP lỗi: %s (%s)", tostring(result), tostring(errorMessage or "")), Color3.fromRGB(255, 110, 120))

		if not triedFallback and fallbackPlaceId ~= primaryPlaceId then
			triedFallback = true
			task.wait(0.8)
			addLog("Thử PlaceId hiện tại: " .. tostring(fallbackPlaceId), Color3.fromRGB(255, 210, 110))
			pcall(function()
				TeleportService:TeleportToPlaceInstance(fallbackPlaceId, targetJobId, player)
			end)
		else
			if conn then conn:Disconnect() conn = nil end
		end
	end)

	task.delay(12, function()
		if conn then conn:Disconnect() conn = nil end
	end)

	addLog(string.format("%s -> P:%d | %s", reason or "Join ID", primaryPlaceId, string.sub(targetJobId, 1, 14)), Color3.fromRGB(120, 240, 255))
	local ok, err = pcall(function()
		TeleportService:TeleportToPlaceInstance(primaryPlaceId, targetJobId, player)
	end)
	if not ok then
		addLog("Lỗi gọi TP: " .. tostring(err), Color3.fromRGB(255, 100, 110))
		if conn then conn:Disconnect() conn = nil end
		return false
	end
	return true
end

-- Lọc & chọn API tốt nhất từ file bf_api_sources.json
local function pickBestApiSources()
	local now = os.time()
	local candidates = {}

	for _, src in ipairs(apiSources) do
		if src.enabled ~= false then
			local cd = tonumber(src.cooldownUntil) or 0
			if now >= cd then
				table.insert(candidates, src)
			end
		end
	end

	table.sort(candidates, function(a, b)
		if (a.score or 0) == (b.score or 0) then
			return (a.fails or 0) < (b.fails or 0)
		end
		return (a.score or 0) > (b.score or 0)
	end)

	return candidates
end

local function buildApiUrl(templateUrl, placeId, sortOrder, cursor)
	local cursorParam = cursor and ("&cursor=" .. HttpService:UrlEncode(cursor)) or ""
	local url = tostring(templateUrl)
	url = string.gsub(url, "{placeId}", tostring(placeId))
	url = string.gsub(url, "{sortOrder}", tostring(sortOrder))
	url = string.gsub(url, "{cursor}", cursorParam)
	return url
end

local function rawRequestJson(url)
	local reqFn = (delta and delta.request) or http_request or request or (syn and syn.request)
	local t0 = os.clock()

	if typeof(reqFn) == "function" then
		local ok, res = pcall(function()
			return reqFn({
				Url = url,
				Method = "GET",
				Headers = {
					["User-Agent"] = "Mozilla/5.0 (Linux; Android 13)",
					["Accept"] = "application/json"
				}
			})
		end)
		local ms = math.floor((os.clock() - t0) * 1000)
		if ok and type(res) == "table" then
			local code = tonumber(res.StatusCode) or 200
			if code == 429 then
				return nil, "429", ms
			end
			if code >= 200 and code < 300 and type(res.Body) == "string" and res.Body ~= "" then
				local okD, data = pcall(function() return HttpService:JSONDecode(res.Body) end)
				if okD and type(data) == "table" and type(data.data) == "table" then
					return data, nil, ms
				end
				return nil, "JSON", ms
			end
			return nil, "HTTP " .. tostring(code), ms
		end
	end

	local okG, raw = pcall(function() return game:HttpGet(url) end)
	local ms = math.floor((os.clock() - t0) * 1000)
	if okG and type(raw) == "string" and raw ~= "" then
		if string.find(raw, "429", 1, true) then
			return nil, "429", ms
		end
		local okD, data = pcall(function() return HttpService:JSONDecode(raw) end)
		if okD and type(data) == "table" and type(data.data) == "table" then
			return data, nil, ms
		end
		return nil, "JSON", ms
	end

	return nil, "BLOCKED", ms
end

local function rebuildQueuesFromFetched()
	jobQueue = {}
	fallbackJobs = {}
	local seenQ, seenF = {}, {}

	for _, srv in ipairs(fetchedServers) do
		local id = sanitizeJobId(srv.id)
		local playing = tonumber(srv.playing) or 0
		local maxPlayers = tonumber(srv.maxPlayers) or 12

		if isValidJobIdFormat(id) and playing < maxPlayers then
			if not seenF[id] then
				seenF[id] = true
				table.insert(fallbackJobs, { id = id, playing = playing, maxPlayers = maxPlayers })
			end
			local okPre = precheckServerEntry(srv, 600)
			if okPre and not seenQ[id] then
				seenQ[id] = true
				table.insert(jobQueue, { id = id, playing = playing, maxPlayers = maxPlayers })
			end
		end
	end

	for i = #jobQueue, 2, -1 do
		local j = math.random(1, i)
		jobQueue[i], jobQueue[j] = jobQueue[j], jobQueue[i]
	end
end

local function fetchServersDirect(force)
	if fetchingApi then return end
	if not force and #fetchedServers > 0 and (os.clock() - lastFetchClock) < config.cacheTtlSec then
		rebuildQueuesFromFetched()
		addLog(string.format("Dùng cache (%d SV)", #fetchedServers), Color3.fromRGB(140, 225, 255))
		return
	end

	fetchingApi = true
	local placeId = getTargetPlaceId()
	sortToggle = not sortToggle
	local sortOrder = sortToggle and "Desc" or "Asc"
	local sources = pickBestApiSources()

	if #sources == 0 then
		addLog("Tất cả API đang cooldown 429, dùng cache.", Color3.fromRGB(255, 190, 90))
		rebuildQueuesFromFetched()
		fetchingApi = false
		return
	end

	local collected = {}
	local seen = {}
	local usedSource = nil

	for _, src in ipairs(sources) do
		local cursor = nil
		local pageCollected = 0
		local hitError = nil

		for pageNum = 1, 2 do
			local url = buildApiUrl(src.url, placeId, sortOrder, cursor)
			local page, err, ms = rawRequestJson(url)
			if not page then
				hitError = err
				addLog(string.format("API %s lỗi %s (%dms)", src.name, tostring(err), ms), Color3.fromRGB(255, 130, 110))
				break
			end

			for _, srv in ipairs(page.data) do
				local id = sanitizeJobId(srv.id)
				if isValidJobIdFormat(id) and not seen[id] then
					seen[id] = true
					table.insert(collected, {
						id = id,
						playing = tonumber(srv.playing) or 0,
						maxPlayers = tonumber(srv.maxPlayers) or 12,
						ping = tonumber(srv.ping) or 999
					})
					pageCollected += 1
				end
			end

			cursor = page.nextPageCursor
			if not cursor or #collected >= 150 then break end
			task.wait(1.0)
		end

		if hitError then
			src.fails = (tonumber(src.fails) or 0) + 1
			src.score = math.max(10, (tonumber(src.score) or 100) - (hitError == "429" and 35 or 20))
			local backoff = (hitError == "429") and math.min(180, 20 * (2 ^ math.min(3, src.fails - 1))) or 15
			src.cooldownUntil = os.time() + backoff
		elseif pageCollected > 0 then
			src.fails = 0
			src.score = math.min(150, (tonumber(src.score) or 100) + 10)
			src.cooldownUntil = 0
			usedSource = src.name
			break
		end
	end

	lastFetchClock = os.clock()

	if #collected > 0 then
		fetchedServers = collected
		saveAllData()
		rebuildQueuesFromFetched()
		addLog(string.format("OK [%s]: %d SV | Q:%d", usedSource or "api", #fetchedServers, #jobQueue), Color3.fromRGB(130, 255, 170))
	else
		saveApiSources()
		rebuildQueuesFromFetched()
		addLog(string.format("Fallback cache: %d SV", #fetchedServers), Color3.fromRGB(255, 210, 110))
	end

	fetchingApi = false
end

local countdownEndClock = os.clock() + math.max(1, math.floor(config.minutes * 60))

local function resetCountdown()
	countdownEndClock = os.clock() + math.max(1, math.floor(config.minutes * 60))
end

local function hopByJobId()
	if hopping then return end
	hopping = true

	local placeId = getTargetPlaceId()
	if #jobQueue == 0 then
		fetchServersDirect(false)
	end

	if retryConn then retryConn:Disconnect() retryConn = nil end

	local currentTarget = nil
	local fallbackIdx = 0

	local function tryNext()
		while #jobQueue > 0 do
			local entry = table.remove(jobQueue, 1)
			if entry and entry.id and not failedServers[entry.id] then
				currentTarget = entry.id
				visitedServers[currentTarget] = os.time()
				hudLabel.Text = string.format("S%d | %d/%d", selectedSea, entry.playing, entry.maxPlayers)
				teleportToJobId(currentTarget, string.format("Vào %d/%d", entry.playing, entry.maxPlayers))
				return true
			end
		end
		return false
	end

	local function tryFallback()
		if #fallbackJobs > 0 then
			fallbackIdx = (fallbackIdx % #fallbackJobs) + 1
			local fb = fallbackJobs[fallbackIdx]
			currentTarget = fb.id
			teleportToJobId(fb.id, string.format("Vòng lại #%d/%d", fallbackIdx, #fallbackJobs))
			return
		end
		addLog("Hết list -> Teleport thường.", Color3.fromRGB(255, 200, 90))
		queueSelfAfterTeleport()
		pcall(function()
			TeleportService:Teleport(placeId, player)
		end)
	end

	retryConn = TeleportService.TeleportInitFailed:Connect(function(_, result)
		if currentTarget then failedServers[currentTarget] = os.time() end
		addLog("Lỗi TP: " .. tostring(result), Color3.fromRGB(255, 110, 120))
		task.wait(1.5)
		if not tryNext() then tryFallback() end
	end)

	if not tryNext() then tryFallback() end

	task.wait(10)
	if retryConn then retryConn:Disconnect() retryConn = nil end
	hopping = false
end

local function refreshMenuState()
	body.Visible = not config.minimized
	miniBtn.Text = config.minimized and "+" or "-"
	panel.Size = config.minimized and UDim2.new(0, PANEL_W, 0, 32) or UDim2.new(0, PANEL_W, 0, PANEL_H)

	hideAllBtn.BackgroundColor3 = config.hideAllServers
		and Color3.fromRGB(190, 60, 75)
		or Color3.fromRGB(130, 56, 70)

	if config.enabled then
		switchBtn.Text = "ĐANG BẬT (TẮT)"
		switchBtn.BackgroundColor3 = Color3.fromRGB(24, 145, 96)
		hudStroke.Color = Color3.fromRGB(40, 235, 140)
	else
		switchBtn.Text = "ĐANG TẮT (BẬT)"
		switchBtn.BackgroundColor3 = Color3.fromRGB(160, 48, 62)
		hudStroke.Color = Color3.fromRGB(235, 85, 105)
	end
end

local function applyTimeInput()
	local num = tonumber(timeBox.Text)
	if num and num > 0 then
		config.minutes = num
		resetCountdown()
		saveAllData()
		addLog("Lưu: " .. tostring(config.minutes) .. " phút")
	else
		timeBox.Text = tostring(config.minutes)
	end
end

reloadApiBtn.MouseButton1Click:Connect(function()
	local loadedApis = safeReadJson(API_SOURCES_FILE)
	apiSources = normalizeApiSources(loadedApis)
	local activeCount = #pickBestApiSources()
	addLog(string.format("Nạp %d API (%d khả dụng)", #apiSources, activeCount), Color3.fromRGB(200, 180, 255))
end)

clockBtn.MouseButton1Click:Connect(function()
	local now = getNowString()
	clockBtn.Text = now
	addLog("Giờ: " .. now, Color3.fromRGB(140, 225, 255))
end)

clearLogBtn.MouseButton1Click:Connect(function()
	for _, child in ipairs(logScroll:GetChildren()) do
		if child:IsA("TextLabel") then child:Destroy() end
	end
	logOrder = 0
	logScroll.CanvasSize = UDim2.new(0, 0, 0, 0)
	addLog("Đã xóa log.")
end)

copyJobBtn.MouseButton1Click:Connect(function()
	local id = seaJobIds[tostring(selectedSea)]
	if not id or id == "" then id = game.JobId end
	if id and id ~= "" and setClipboardSafe(id) then
		addLog("Copy JobId S" .. selectedSea, Color3.fromRGB(130, 255, 170))
	else
		addLog("Clipboard lỗi.", Color3.fromRGB(255, 170, 90))
	end
end)

joinJobBtn.MouseButton1Click:Connect(function()
	checkJobIdBeforeJoin(jobInput.Text)
	teleportToJobId(jobInput.Text, "Join ID")
end)

jobInput.FocusLost:Connect(function()
	local cleaned = sanitizeJobId(jobInput.Text)
	if cleaned ~= "" then
		config.lastJobId = cleaned
		saveAllData()
	end
end)

fetchServersBtn.MouseButton1Click:Connect(function()
	task.spawn(function() fetchServersDirect(true) end)
end)

hideAllBtn.MouseButton1Click:Connect(function()
	config.hideAllServers = true
	for _, srv in ipairs(fetchedServers) do
		if srv.id then hiddenServers[srv.id] = os.time() end
	end
	jobQueue = {}
	saveAllData()
	refreshMenuState()
	addLog("Đã ẩn " .. #fetchedServers .. " SV.", Color3.fromRGB(255, 180, 110))
end)

showAllBtn.MouseButton1Click:Connect(function()
	config.hideAllServers = false
	hiddenServers = {}
	failedServers = {}
	saveAllData()
	rebuildQueuesFromFetched()
	refreshMenuState()
	addLog("Đã hiện lại SV.", Color3.fromRGB(130, 255, 170))
end)

timeBox.FocusLost:Connect(applyTimeInput)

switchBtn.MouseButton1Click:Connect(function()
	applyTimeInput()
	config.enabled = not config.enabled
	if config.enabled then resetCountdown() end
	saveAllData()
	refreshMenuState()
	addLog("Auto: " .. (config.enabled and "BẬT" or "TẮT"))
end)

hopNowBtn.MouseButton1Click:Connect(function()
	applyTimeInput()
	resetCountdown()
	saveAllData()
	task.spawn(hopByJobId)
end)

clearCacheBtn.MouseButton1Click:Connect(function()
	visitedServers = { [game.JobId] = os.time() }
	failedServers = {}
	hiddenServers = {}
	config.hideAllServers = false
	jobQueue = {}
	fallbackJobs = {}
	for _, src in ipairs(apiSources) do
		src.cooldownUntil = 0
		src.fails = 0
	end
	saveAllData()
	refreshMenuState()
	addLog("Đã xóa cache & reset API.", Color3.fromRGB(255, 210, 110))
end)

miniBtn.MouseButton1Click:Connect(function()
	config.minimized = not config.minimized
	saveAllData()
	refreshMenuState()
end)

rebuildQueuesFromFetched()
refreshSeaUI()
refreshMenuState()
addLog(string.format("Sẵn sàng S%d | API:%d | Cache:%d", currentSea, #apiSources, #fetchedServers))

task.spawn(function()
	while true do
		task.wait(0.5)
		clockBtn.Text = getNowString()

		local rem = math.max(0, math.ceil(countdownEndClock - os.clock()))
		local mins = math.floor(rem / 60)
		local secs = rem % 60
		local clock = string.format("%02d:%02d", mins, secs)

		if config.enabled then
			hudLabel.Text = string.format("S%d | ON | %s", selectedSea, clock)
			if rem <= 0 and not hopping then
				resetCountdown()
				task.spawn(hopByJobId)
			end
		else
			countdownEndClock = os.clock() + math.max(1, math.floor(config.minutes * 60))
			hudLabel.Text = string.format("S%d | OFF | %s", selectedSea, clock)
		end
	end
end)
