return function(ctx)
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local function safeRequire(path)
	local ok, result = pcall(require, path)
	if ok then
		return result
	end
	return nil
end

local shared = ReplicatedStorage:FindFirstChild("Shared")
local configs = shared and shared:FindFirstChild("Configs")
local data = shared and shared:FindFirstChild("Data")
local modules = shared and shared:FindFirstChild("Modules")
local receiver = modules and modules:FindFirstChild("DataReceiver")
local CharacterConfig = safeRequire(configs and configs:FindFirstChild("CharacterConfig"))
local ItemConfig = safeRequire(configs and configs:FindFirstChild("ItemConfig"))
local DungeonRewards = safeRequire(configs and configs:FindFirstChild("DungeonRewards"))
local PacksConfig = safeRequire(configs and configs:FindFirstChild("PacksConfig"))
local TowerConfig = safeRequire(configs and configs:FindFirstChild("TowerConfig"))
local PlayerData = safeRequire(receiver and receiver:FindFirstChild("PlayerData"))

local LocalPlayer = Players.LocalPlayer
if not LocalPlayer then
	return
end

local rarityRanks = nil

local function buildRarityRanks()
	if rarityRanks then
		return rarityRanks
	end

	-- Primary source: PacksConfig.RarityRank (rarity name -> rank)
	if PacksConfig and type(PacksConfig.RarityRank) == "table" then
		rarityRanks = PacksConfig.RarityRank
		return rarityRanks
	end

	-- Secondary source: DungeonRewards.RarityOrder (ordered rarity list)
	if DungeonRewards and type(DungeonRewards.RarityOrder) == "table" then
		rarityRanks = {}
		for index, rarity in DungeonRewards.RarityOrder do
			if type(rarity) == "string" then
				rarityRanks[rarity] = index
			end
		end
		return rarityRanks
	end

	-- Last-resort fallback if no config is available
	rarityRanks = {}
	return rarityRanks
end

local function getRarityRank(rarity)
	return buildRarityRanks()[rarity] or 0
end

local EXCLUDED_LOOT = {
	["speed"] = true,
	["cash"] = true,
	["dungeon experience"] = true,
}

local pityStoreName = nil
if TowerConfig and type(TowerConfig.Dungeon) == "table" and type(TowerConfig.Dungeon.PityStore) == "string" then
	pityStoreName = string.lower(TowerConfig.Dungeon.PityStore)
end

local function isExcludedLoot(key)
	if EXCLUDED_LOOT[key] then
		return true
	end
	if pityStoreName and key == pityStoreName then
		return true
	end

	return string.find(key, "pity", 1, true) ~= nil
end

local itemById = {}
if ItemConfig and type(ItemConfig.Items) == "table" then
	for _, item in ItemConfig.Items do
		if type(item) == "table" and item.Id then
			itemById[item.Id] = item
		end
	end
end

local dungeonPacks = {}
if DungeonRewards and type(DungeonRewards.Drops) == "table" then
	for _, drop in DungeonRewards.Drops do
		if type(drop) == "table" and drop.Pack then
			dungeonPacks[drop.Pack] = {
				DisplayName = drop.DisplayName or drop.Name,
				Rarity = drop.Rarity,
			}
		end
	end
end

-- RayHub controls and inline loot feed
local tab = ctx.addTab(2, "Tower")
local card = ctx.makeCard(tab.left, "dungeon", "Auto Dungeon")
ctx.makeDivider(card, 2, "LOOT")
local panel = ctx.create("Frame", {
	LayoutOrder = 3, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
	BackgroundTransparency = 1, Visible = false, Parent = card,
}, {ctx.vlist(4)})
local list = ctx.create("ScrollingFrame", {
	LayoutOrder = 1, Size = UDim2.new(1, 0, 0, 0), BackgroundTransparency = 1,
	BorderSizePixel = 0, ScrollBarThickness = 3, CanvasSize = UDim2.new(),
	AutomaticCanvasSize = Enum.AutomaticSize.None, Parent = panel,
})
local entriesLabel = ctx.create("TextLabel", {
	Size = UDim2.new(1, -6, 0, 0),
	BackgroundTransparency = 1, Font = Enum.Font.GothamBold, TextSize = 11,
	TextColor3 = ctx.THEME.text, TextXAlignment = Enum.TextXAlignment.Left,
	TextYAlignment = Enum.TextYAlignment.Top, RichText = false, TextWrapped = true,
	Text = "", Parent = list,
})
local textService = game:GetService("TextService")
local lastListWidth
local function resizeLootList()
	local width = list.AbsoluteSize.X
	if width <= 6 then return end
	lastListWidth = width
	local bounds = textService:GetTextSize(entriesLabel.Text, entriesLabel.TextSize, entriesLabel.Font, Vector2.new(width - 6, 10000))
	local contentHeight = math.ceil(bounds.Y)
	entriesLabel.Size = UDim2.new(1, -6, 0, contentHeight)
	list.CanvasSize = UDim2.fromOffset(0, contentHeight)
	list.Size = UDim2.new(1, 0, 0, math.min(220, contentHeight))
end
table.insert(ctx.connections, entriesLabel:GetPropertyChangedSignal("Text"):Connect(resizeLootList))
table.insert(ctx.connections, list:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
	if list.AbsoluteSize.X ~= lastListWidth then resizeLootList() end
end))
resizeLootList()

local function trackConnection(signal, callback)
	local connection = signal:Connect(function(...)
		if ctx.Alive then callback(...) end
	end)
	table.insert(ctx.connections, connection)
end

local subscriptionId = 0
local function subscribePlayerData(key, callback)
	local subscription = PlayerData.Subscribe(key, function(...)
		if ctx.Alive then callback(...) end
	end)
	if typeof(subscription) == "RBXScriptConnection" then
		table.insert(ctx.connections, subscription)
	elseif type(subscription) == "function" then
		subscriptionId += 1
		ctx.CleanupHandlers["towerLoot:" .. tostring(subscriptionId)] = subscription
	end
end

local MAX_ENTRIES = 50
local entriesByKey = {}
local entrySeq = 0
local totalEntries = 0
local webhookInterval = 30 * 60
local webhookLoopGeneration = 0

local function normalizeKey(name)
	local key = tostring(name)
	key = string.gsub(key, "^%s+", "")
	key = string.gsub(key, "%s+$", "")
	key = string.gsub(key, "%s+", " ")
	return string.lower(key)
end

local function findEntry(rawName)
	local key = normalizeKey(rawName)
	local existing = entriesByKey[key]
	if existing then
		return key, existing
	end
	local singular = string.gsub(key, "s$", "")
	if singular ~= key then
		existing = entriesByKey[singular]
		if existing then
			return singular, existing
		end
	end
	existing = entriesByKey[key .. "s"]
	if existing then
		return key .. "s", existing
	end
	return key, nil
end

local function formatEntryText(name, count, rarity)
	local countText = if count % 1 == 0 then tostring(count) else string.format("%.2g", count)
	-- Render using the RayHub text theme.
	return string.format("%s x%s", name, countText)
end

local function rebuildText()
	if totalEntries == 0 then
		entriesLabel.Text = ""
		panel.Visible = false
		return
	end

	local ordered = {}
	for _, entry in entriesByKey do
		table.insert(ordered, entry)
	end
	table.sort(ordered, function(a, b)
		if a.Rank ~= b.Rank then
			return a.Rank > b.Rank
		end
		return a.Seq > b.Seq
	end)

	local lines = {}
	for _, entry in ordered do
		table.insert(lines, formatEntryText(entry.Name, entry.Count, entry.Rarity))
	end
	entriesLabel.Text = table.concat(lines, "\n")
	panel.Visible = true
end

local function sendFeedSnapshot()
	if totalEntries == 0 or type(ctx.SendWebhookMessage) ~= "function" then return end
	local ordered = {}
	for _, entry in entriesByKey do
		table.insert(ordered, entry)
	end
	table.sort(ordered, function(a, b)
		if a.Rank ~= b.Rank then
			return a.Rank > b.Rank
		end
		return a.Seq > b.Seq
	end)
	local lines = {}
	for _, entry in ordered do
		table.insert(lines, formatEntryText(entry.Name, entry.Count, entry.Rarity))
	end

	local gameName = game.Name
	local gameIconUrl
	local universeId = tonumber(game.GameId)
	if universeId and universeId > 0 then
		local httpService = game:GetService("HttpService")
		local detailsOk, detailsBody = pcall(function()
			return game:HttpGet(string.format("https://games.roblox.com/v1/games?universeIds=%d", universeId))
		end)
		if detailsOk then
			local decodedOk, details = pcall(function() return httpService:JSONDecode(detailsBody) end)
			local experience = if decodedOk and type(details) == "table" and type(details.data) == "table" then details.data[1] else nil
			if type(experience) == "table" and type(experience.name) == "string" and experience.name ~= "" then
				gameName = experience.name
			end
		end

		local iconOk, iconBody = pcall(function()
			return game:HttpGet(string.format(
				"https://thumbnails.roblox.com/v1/games/icons?universeIds=%d&size=150x150&format=Png&isCircular=false",
				universeId
			))
		end)
		if iconOk then
			local decodedOk, icons = pcall(function() return httpService:JSONDecode(iconBody) end)
			local icon = if decodedOk and type(icons) == "table" and type(icons.data) == "table" then icons.data[1] else nil
			if type(icon) == "table" and type(icon.imageUrl) == "string" and icon.imageUrl ~= "" then
				gameIconUrl = icon.imageUrl
			end
		end
	end

	local playerIconUrl
	local avatarOk, avatarBody = pcall(function()
		return game:HttpGet(string.format(
			"https://thumbnails.roblox.com/v1/users/avatar-headshot?userIds=%d&size=150x150&format=Png&isCircular=false",
			LocalPlayer.UserId
		))
	end)
	if avatarOk then
		local decodedOk, avatars = pcall(function()
			return game:GetService("HttpService"):JSONDecode(avatarBody)
		end)
		local avatar = if decodedOk and type(avatars) == "table" and type(avatars.data) == "table" then avatars.data[1] else nil
		if type(avatar) == "table" and type(avatar.imageUrl) == "string" and avatar.imageUrl ~= "" then
			playerIconUrl = avatar.imageUrl
		end
	end
	local sessionSeconds = math.max(0, math.floor(os.clock() - (ctx.SessionStartedAt or os.clock())))
	local sessionTime = string.format(
		"%02d:%02d:%02d",
		math.floor(sessionSeconds / 3600),
		math.floor(sessionSeconds / 60) % 60,
		sessionSeconds % 60
	)
	local embed = {
		title = gameName,
		description = "━━━━━━━━━━━━━━━━━━\n" .. table.concat(lines, "\n") .. "\n━━━━━━━━━━━━━━━━━━",
		footer = {
			text = string.format("%s • %s", LocalPlayer.Name, sessionTime),
			icon_url = playerIconUrl,
		},
		color = 5793266,
	}
	if gameIconUrl then embed.thumbnail = {url = gameIconUrl} end
	ctx.SendWebhookMessage({
		embeds = {embed},
	})
end

local webhookLootFeature = "WebhookLootEnabled"
if ctx.State.Features[webhookLootFeature] == nil then
	ctx.State.Features[webhookLootFeature] = false
end
ctx.FeatureHandlers[webhookLootFeature] = function(enabled)
	webhookLoopGeneration += 1
	if not enabled then return end
	local generation = webhookLoopGeneration
	task.spawn(function()
		while ctx.Alive and ctx.GetFeature(webhookLootFeature) == true and generation == webhookLoopGeneration do
			task.wait(webhookInterval)
			if not ctx.Alive or ctx.GetFeature(webhookLootFeature) ~= true or generation ~= webhookLoopGeneration then
				break
			end
			sendFeedSnapshot()
		end
	end)
end
ctx.makeToggle(card, 4, "Webhook Loot", webhookLootFeature)

local function addEntry(info)
	local key, existing = findEntry(info.Name)

	if isExcludedLoot(key) then
		return
	end

	if existing then
		existing.Count += info.Amount or 1
		rebuildText()
		return
	end

	entrySeq += 1
	totalEntries += 1
	entriesByKey[key] = {
		Name = tostring(info.Name),
		Count = info.Amount or 1,
		Rarity = info.Rarity,
		Rank = getRarityRank(info.Rarity),
		Seq = entrySeq,
	}

	while totalEntries > MAX_ENTRIES do
		local oldestKey, oldest = nil, nil
		for k, v in entriesByKey do
			if not oldest or v.Seq < oldest.Seq then
				oldestKey, oldest = k, v
			end
		end
		if not oldest then
			break
		end
		entriesByKey[oldestKey] = nil
		totalEntries -= 1
	end

	rebuildText()
end

local function clearFeed()
	table.clear(entriesByKey)
	totalEntries = 0
	entriesLabel.Text = ""
	panel.Visible = false
end

local knownIds = {} 
local baselineTaken = false

local function collectRecords()
	local records = {}
	if PlayerData and type(PlayerData.Get) == "function" then
		local Inventory = PlayerData.Get("Inventory")
		if type(Inventory) == "table" and type(Inventory.Packs) == "table" then
			for _, sectionName in {"Backpack", "Placed"} do
				local section = Inventory.Packs[sectionName]
				if type(section) == "table" then
					for _, record in section do
						if type(record) == "table" and type(record.Id) == "string" then
							table.insert(records, record)
						end
					end
				end
			end
		end
	end
	return records
end

local function takeBaseline()
	local dungeonSince = tonumber(LocalPlayer:GetAttribute("DungeonSince"))
	table.clear(knownIds)
	for _, record in collectRecords() do
		if not dungeonSince or not record.ClaimedAt or not (dungeonSince <= record.ClaimedAt) then
			knownIds[record.Id] = true
		end
	end
	baselineTaken = true
end

local function resolveRecord(record)
	if record.Kind == "Pack" and record.PackName then
		local config = dungeonPacks[record.PackName]
		if not config and PacksConfig and type(PacksConfig.Packs) == "table" then
			config = PacksConfig.Packs[record.PackName]
		end
		return {
			Name = (config and config.DisplayName) or record.PackName,
			Rarity = (config and config.Dungeon and config.Rarity) or record.Rarity or (config and config.Rarity),
			Amount = 1,
		}
	end

	if record.CharacterName then
		local config = nil
		if CharacterConfig and type(CharacterConfig.Get) == "function" then
			local ok, result = pcall(CharacterConfig.Get, record.CharacterName)
			if ok and type(result) == "table" then
				config = result
			end
		end
		local name = record.DisplayName or (config and (config.DisplayName or config.Name)) or record.CharacterName
		return {
			Name = name,
			Rarity = record.Rarity or (config and config.Rarity),
			Amount = 1,
		}
	end

	return nil
end

local function scanInventory()
	if not baselineTaken then
		takeBaseline()
		return
	end

	local dungeonSince = tonumber(LocalPlayer:GetAttribute("DungeonSince"))

	for _, record in collectRecords() do
		if not knownIds[record.Id] then
			knownIds[record.Id] = true
			-- Only show records claimed during the current dungeon run
			if dungeonSince and record.ClaimedAt and dungeonSince <= record.ClaimedAt then
				local info = resolveRecord(record)
				if info then
					addEntry(info)
				end
			end
		end
	end
end

local attributeBaselines = {}
local dataBaselines = {}

local function prettifyName(raw)
	local name = string.gsub(tostring(raw), "Count$", "")
	name = string.gsub(name, "(%l)(%u)", "%1 %2")
	return name
end

local function isBookkeepingField(key)
	local k = tostring(key)
	return k:match("Last") ~= nil
		or k:match("At$") ~= nil
		or k:match("Time") ~= nil
		or k:match("Seen") ~= nil
		or k:match("Version") ~= nil
		or k:match("Initialized") ~= nil
end

local function isRunActive()
	return tonumber(LocalPlayer:GetAttribute("DungeonSince")) ~= nil
end

local function snapshotAttributes()
	for name, value in LocalPlayer:GetAttributes() do
		attributeBaselines[name] = value
	end
end

local function snapshotData()
	table.clear(dataBaselines)
	if PlayerData and type(PlayerData.Get) == "function" then
		local ok, data = pcall(PlayerData.Get)
		if ok and type(data) == "table" then
			for key, value in data do
				if type(value) == "number" then
					dataBaselines[key] = value
				end
			end
		end
	end
end

local function resolveMeta(rawKey)
	local pretty = prettifyName(rawKey)
	local bare = string.gsub(tostring(rawKey), "Count$", "")
	local item = itemById[pretty] or itemById[rawKey] or itemById[bare]
	return pretty, item and item.Rarity, item ~= nil
end

trackConnection(LocalPlayer.AttributeChanged, function(attr)
	local value = LocalPlayer:GetAttribute(attr)
	local baseline = attributeBaselines[attr]
	attributeBaselines[attr] = value

	if attr == "DungeonSince" or isBookkeepingField(attr) or not isRunActive() then
		return
	end

	local nowNum = tonumber(value)
	local baseNum = tonumber(baseline) or 0
	if nowNum and nowNum > baseNum then
		local name, rarity, isItem = resolveMeta(attr)
		if isItem then
			addEntry({Name = name, Rarity = rarity, Amount = nowNum - baseNum})
		end
	end
end)

if PlayerData and type(PlayerData.Subscribe) == "function" then
	subscribePlayerData("Inventory", function()
		scanInventory()
	end)

	if type(PlayerData.Request) == "function" then
		pcall(PlayerData.Request, "Inventory")
	end
end

if PlayerData and type(PlayerData.Subscribe) == "function" then
	subscribePlayerData(nil, function(data)
		if type(data) ~= "table" then
			return
		end
		local runActive = isRunActive()
		for key, value in data do
			if type(value) == "number" then
				local baseline = dataBaselines[key]
				dataBaselines[key] = value
				local baseNum = tonumber(baseline) or 0
				if runActive and not isBookkeepingField(key) and value > baseNum then
					local name, rarity, isItem = resolveMeta(key)
					if isItem then
						addEntry({Name = name, Rarity = rarity, Amount = value - baseNum})
					end
				end
			end
		end
	end)
end

trackConnection(LocalPlayer:GetAttributeChangedSignal("DungeonSince"), function()
	clearFeed()
	takeBaseline()
	snapshotAttributes()
	snapshotData()
end)

-- Initial baselines
snapshotAttributes()
snapshotData()

do
local player = Players.LocalPlayer

if not game:IsLoaded() then
	game.Loaded:Wait()
end

local isDungeonPlace =
	workspace:FindFirstChild("DungeonRoom") ~= nil
	and workspace:FindFirstChild("DungeonFighters") ~= nil

local towerConfig = require(ReplicatedStorage.Shared.Configs.TowerConfig)
local selectedDungeon
local autoDungeon = false
local lastStartedDungeon

local gui = ctx.gui
local startChosenDungeon
local status

local controls = ctx.create("Frame", {
	LayoutOrder = 1, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
	BackgroundTransparency = 1, Parent = card,
}, {ctx.vlist(4)})

local waveLine = ctx.makeLine(controls, 5, 12, ctx.THEME.text, Enum.Font.GothamBold)
waveLine.Visible = isDungeonPlace

local dropdown = ctx.makeDropdown(controls, 2, {
	placeholder = "Choose a dungeon",
	emptyText = "No dungeons available",
	onSelect = function(name)
		selectedDungeon = name
		lastStartedDungeon = nil
		status.Text = "Selected: " .. name
		startChosenDungeon()
	end,
})

ctx.State.Features.AutoDungeon = false
ctx.State.Features.AutoUlt = false
ctx.makeToggle(controls, 3, "Auto Dungeon", "AutoDungeon")
ctx.makeToggle(controls, 4, "Auto Ult", "AutoUlt")

local ultLine = ctx.makeLine(controls, 6, 11, ctx.THEME.subtext)
ultLine.Text = "Auto Ult: unavailable"
ultLine.Visible = false

-- Hidden, as in the original script.
status = ctx.makeLine(controls, 7, 11, ctx.THEME.subtext)
status.Text = "Choose a dungeon"
status.Visible = false

if isDungeonPlace then
	waveLine.Text = "Wave …"
	task.spawn(function()
		local playerGui = player:WaitForChild("PlayerGui")
		local waveLabel = playerGui:WaitForChild("DungeonHud")
			:WaitForChild("TopBar"):WaitForChild("Banner"):WaitForChild("wAVE")
		local function updateWave()
			waveLine.Text = waveLabel.Text
		end
		waveLabel:GetPropertyChangedSignal("Text"):Connect(updateWave)
		updateWave()
	end)
end

local UserInputService = game:GetService("UserInputService")
local VirtualInputManager = game:GetService("VirtualInputManager")
local keys = {Enum.KeyCode.One, Enum.KeyCode.Two, Enum.KeyCode.Three, Enum.KeyCode.Four}
local keyDelay = 0.2
local autoUltEnabled = false
local ultRun = 0

ctx.FeatureHandlers.AutoUlt = function(enabled)
	autoUltEnabled = enabled
	ultRun += 1
	if not autoUltEnabled then
		return
	end
	ultLine.Visible = false

	local myRun = ultRun
	task.spawn(function()
		while autoUltEnabled and myRun == ultRun and gui.Parent do
			for _, key in ipairs(keys) do
				if not autoUltEnabled or myRun ~= ultRun or not gui.Parent then
					return
				end
				local isDungeonPlace =
					workspace:FindFirstChild("DungeonRoom") ~= nil
					and workspace:FindFirstChild("DungeonFighters") ~= nil

				if not isDungeonPlace then
					task.wait(keyDelay)
					continue
				end

				if not UserInputService:GetFocusedTextBox() then
					local pressed, err = pcall(function()
						VirtualInputManager:SendKeyEvent(true, key, false, game)
					end)
					if not pressed then
						if myRun == ultRun then
							autoUltEnabled = false
							ultRun += 1
							ctx.State.Features.AutoUlt = false
							ctx.notify()
							ultLine.Visible = true
						end
						warn("[AutoDungeonPicker] Synthetic key input unavailable: " .. tostring(err))
						return
					end
					task.wait(0.05)
					pcall(function()
						VirtualInputManager:SendKeyEvent(false, key, false, game)
					end)
				end
				task.wait(keyDelay)
			end
		end
	end)
end

local function isRaid(name, info)
	local lowerName = string.lower(name)
	local lowerType = string.lower(tostring(info.Type or info.Mode or ""))
	return string.find(lowerName, "raid", 1, true) ~= nil
		or lowerType == "raid"
		or info.Raid == true
end

local requestInProgress = false
local nextAttemptAt = 0

function startChosenDungeon()
	if workspace:FindFirstChild("DungeonRoom") ~= nil
		and workspace:FindFirstChild("DungeonFighters") ~= nil then
		return
	end

	if requestInProgress or not autoDungeon or not selectedDungeon or lastStartedDungeon == selectedDungeon then
		return
	end

	if os.clock() < nextAttemptAt then
		status.Text = "Please wait before starting again"
		return
	end

	local dungeonName = selectedDungeon
	local moduleOk, dungeonModule = pcall(require, ReplicatedStorage.UI.Modules.Dungeons)
	local partyConfig = towerConfig.Party
	local remoteConfig = partyConfig and partyConfig.Remote
	local remoteFolder = remoteConfig and ReplicatedStorage.Remotes:FindFirstChild(remoteConfig.Namespace)
	if not moduleOk or type(dungeonModule) ~= "table" or type(dungeonModule.SavedTeam) ~= "function"
		or not remoteFolder then
		status.Text = "Dungeon system is not ready yet"
		return
	end

	local setTeamRemote = remoteFolder:FindFirstChild(remoteConfig.SetTeam)
	local openRemote = remoteFolder:FindFirstChild(remoteConfig.Open)
	local startRemote = remoteFolder:FindFirstChild(remoteConfig.Start)
	if not (setTeamRemote and openRemote and startRemote)
		or not setTeamRemote:IsA("RemoteFunction")
		or not openRemote:IsA("RemoteFunction")
		or not startRemote:IsA("RemoteFunction") then
		status.Text = "Dungeon remotes are unavailable"
		return
	end

	requestInProgress = true
	lastStartedDungeon = dungeonName
	status.Text = "Selecting team for " .. dungeonName .. "..."
	task.spawn(function()
		local ok, result = pcall(function()
			-- Match the built-in Continue path: submit the team before opening the party.
			local team = dungeonModule.SavedTeam()
			if type(team) ~= "table" or #team == 0 then
				team = {}
				local unitKit = dungeonModule.UnitKit
				local units = type(unitKit) == "table" and type(unitKit.List) == "function"
					and unitKit.List() or {}
				local teamLimit = type(dungeonModule._TeamCap) == "function"
					and dungeonModule._TeamCap() or tonumber(towerConfig.TeamSize) or 5
				for _, unit in ipairs(units) do
					local record = type(unit) == "table" and unit.Record
					if type(record) == "table" and record.Id ~= nil then
						table.insert(team, record.Id)
						if #team >= teamLimit then
							break
						end
					end
				end
			end
			if #team == 0 then
				return {Success = false, Message = "No eligible dungeon units found"}
			end

			local configured = setTeamRemote:InvokeServer(team)
			if type(configured) ~= "table" or not configured.Success then
				return {Success = false, Message = type(configured) == "table" and configured.Message or nil}
			end

			task.wait(0.6)
			if not autoDungeon or selectedDungeon ~= dungeonName then
				return {Success = false, Message = "Start canceled"}
			end
			local opened = openRemote:InvokeServer(dungeonName)
			if type(opened) ~= "table" or not opened.Success then
				return {Success = false, Message = type(opened) == "table" and opened.Message or nil}
			end

			task.wait(0.6)
			if not autoDungeon or selectedDungeon ~= dungeonName then
				return {Success = false, Message = "Start canceled"}
			end
			return startRemote:InvokeServer()
		end)

		requestInProgress = false
		nextAttemptAt = os.clock() + 1
		if type(result) == "table" and type(result.Message) == "string"
			and string.find(string.lower(result.Message), "slow down", 1, true) then
			nextAttemptAt = os.clock() + 5
		end
		if not autoDungeon then
			lastStartedDungeon = nil
			return
		end
		if not ok or type(result) ~= "table" or not result.Success then
			lastStartedDungeon = nil
			status.Text = (type(result) == "table" and type(result.Message) == "string" and result.Message)
				or "Could not start dungeon"
			return
		end
		status.Text = "Starting " .. dungeonName .. " with your best available team"
	end)
end

local function refreshDungeons()
	local priorSelection = selectedDungeon

	local names = {}
	for name, info in pairs(towerConfig.Dungeons or {}) do
		if type(name) == "string" and type(info) == "table" and not isRaid(name, info) then
			table.insert(names, name)
		end
	end
	table.sort(names, function(a, b)
		local left = string.lower(a)
		local right = string.lower(b)
		return left == right and a < b or left < right
	end)

	local foundSelection = table.find(names, priorSelection) ~= nil
	dropdown.SetOptions(names)

	if not foundSelection then
		selectedDungeon = names[1]
		lastStartedDungeon = nil
		if selectedDungeon then
			status.Text = "Selected: " .. selectedDungeon
		else
			status.Text = "No dungeons available"
		end
	end
	dropdown.SetValue(selectedDungeon)
end

ctx.FeatureHandlers.AutoDungeon = function(enabled)
	autoDungeon = enabled
	if autoDungeon then
		lastStartedDungeon = nil
		startChosenDungeon()
	else
		status.Text = selectedDungeon and ("Selected: " .. selectedDungeon) or "Choose a dungeon"
	end
end

-- Saved configs keep the chosen dungeon alongside the toggles.
ctx.ConfigAdapters.autoDungeon = {
	get = function()
		return {dungeon = selectedDungeon}
	end,
	set = function(data)
		if type(data) ~= "table" or not (towerConfig.Dungeons or {})[data.dungeon] then return end
		selectedDungeon = data.dungeon
		lastStartedDungeon = nil
		dropdown.SetValue(selectedDungeon)
		status.Text = "Selected: " .. selectedDungeon
		startChosenDungeon()
	end,
}

refreshDungeons()

task.spawn(function()
	while gui.Parent do
		task.wait(10)
		refreshDungeons()
	end
end)
end

local raidOk, raidError = pcall(function()
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local TowerConfig = require(ReplicatedStorage.Shared.Configs.TowerConfig)
local RunService = game:GetService("RunService")

local RaidMenuConfig: any = nil
do
	local raidModule = ReplicatedStorage.Shared.Configs:FindFirstChild("RaidMenuConfig")
	if raidModule then
		local ok, result = pcall(require, raidModule)
		if ok and type(result) == "table" and type(result.Raids) == "table"
			and type(result.Get) == "function" and type(result.LockText) == "function" then
			RaidMenuConfig = result
		end
	end
end
local Remotes = require(ReplicatedStorage.Shared.Modules.Remotes)
local PlayerData = require(ReplicatedStorage.Shared.Modules.DataReceiver.PlayerData)

local LocalPlayer = Players.LocalPlayer

local statusLabel: TextLabel? = nil
local function setStatus(message: string, _duration: number?)
	if statusLabel then
		statusLabel.Text = message
	end
end

local Party: any = (TowerConfig :: any).Party or {}
local PartyRemote: any = Party.Remote
local canStartRaid = RaidMenuConfig ~= nil
	and type(PartyRemote) == "table"
	and type(PartyRemote.Namespace) == "string"
	and type(PartyRemote.Open) == "string"
	and type(PartyRemote.SetTeam) == "string"
	and type(PartyRemote.Start) == "string"
local RaidModes = require(ReplicatedStorage.Shared.Configs.RaidModes)
local Texts = Party.Texts or {}

local PacksConfig = require(ReplicatedStorage.Shared.Configs.PacksConfig)
local CharacterConfig = require(ReplicatedStorage.Shared.Configs.CharacterConfig)
local TowerUtil = require(ReplicatedStorage.Shared.Utilities.TowerUtil)

local Workspace = game:GetService("Workspace")

local function getRaidNames(): {string}
	local names = {}
	if RaidMenuConfig and type(RaidMenuConfig.Raids) == "table" then
		for _, raid in ipairs(RaidMenuConfig.Raids) do
			if type(raid.Name) == "string" then
				table.insert(names, raid.Name)
			end
		end
	end
	table.sort(names)
	return names
end

local DATA_TIMEOUT_SECONDS = 10

local function fetchData(key: string): any
	local data = PlayerData.Get(key)
	if data ~= nil then
		return data
	end

	local result: any = nil
	local done = false
	task.spawn(function()
		result = (PlayerData :: any).Fetch(key)
		done = true
	end)

	local deadline = os.clock() + DATA_TIMEOUT_SECONDS
	while not done and os.clock() < deadline do
		task.wait(0.1)
	end

	return result
end

local STAGE_EXCLUDED = {
	Dungeons = true,
	DungeonPack = true,
	InfinityCastle = true,
	ValleyOfTheEnd = true,
	InfiniteTrain = true,
	KrampusRaid = true,
	GhoulsPlayground = true,
}

local function getPlayableUnits(): ({any}, string)
	local Inventory: any = fetchData("Inventory")
	if type(Inventory) ~= "table" or type((Inventory :: any).Packs) ~= "table" then
		return {}, "inventory"
	end
	local Packs: any = (Inventory :: any).Packs

	local RarityRank: any = (PacksConfig :: any).RarityRank
	if type(RarityRank) ~= "table" then
		RarityRank = {}
	end

	local function isPlayable(record: any): boolean
		local character = (CharacterConfig :: any).Get(record.CharacterName)
		if character == nil then
			return false
		end

		if STAGE_EXCLUDED[tostring((character :: any).Stage)] then
			return false
		end

		local NeverPlayable = (TowerUtil :: any).NeverPlayable
		if NeverPlayable and NeverPlayable[record.CharacterName] then
			return false
		end

		local rarity = record.Rarity or (character :: any).Rarity
		local rank = RarityRank[rarity]
		if rank == nil then
			return false
		end

		return (RarityRank.Cosmic or 7) <= rank
	end

	local items = {}
	local totalRecords = 0
	local characterRecords = 0
	for _, category in ipairs({"Backpack", "Placed"}) do
		local records = if type(Packs[category]) == "table" then Packs[category] else {}
		for _, record in pairs(records) do
			if type(record) == "table" then
				totalRecords += 1
				if (PacksConfig :: any).IsCharacter(record) then
					characterRecords += 1
				end
				if (PacksConfig :: any).IsCharacter(record)
					and record.OpeningCommittedAt == nil
					and type(record.CharacterName) == "string"
					and isPlayable(record) then
					table.insert(items, {Record = record, Stats = (TowerUtil :: any).GetStats(record)})
				end
			end
		end
	end

	if #items == 0 then
		if totalRecords == 0 then
			return {}, "inventory-empty"
		elseif characterRecords == 0 then
			return {}, "no-characters"
		else
			return {}, "no-eligible"
		end
	end

	table.sort(items, function(left, right)
		return right.Stats.Damage < left.Stats.Damage
	end)

	return items, ""
end

local function getTeamToUse(): ({any}, string)
	local units, reason = getPlayableUnits()

	local data = fetchData(TowerConfig.DataName)
	local cap = (TowerUtil :: any).GetTeamSize(data)

	local result = {}
	for i = 1, math.min(cap, #units) do
		table.insert(result, units[i].Record.Id)
	end

	if #result == 0 and reason == "" then
		reason = "no-eligible"
	end

	return result, reason
end

local TELEPORT_GRACE_SECONDS = 20
local raidStartPending = false

local delayedStartToken: any = nil

local ArenaAttribute = if type(TowerConfig.Dungeon) == "table"
	then (TowerConfig.Dungeon :: any).ArenaAttribute or "DungeonArena"
	else "DungeonArena"

local function isInDungeon(): boolean
	for _, descendant in Workspace:GetDescendants() do
		if descendant:GetAttribute(ArenaAttribute) ~= nil then
			return true
		end
	end
	return false
end

local function invokeRemote(remoteName: string, ...): (boolean, any)
	if not canStartRaid or not PartyRemote[remoteName] then
		setStatus("Raid configuration is unavailable in this place.", 3.5)
		return false, nil
	end
	local args = { ... }
	local success, result = pcall(function()
		return Remotes.Get(PartyRemote.Namespace, PartyRemote[remoteName]):Invoke(table.unpack(args))
	end)

	print("[QuickStart]", remoteName, "-> success:", success, "result:", result)

	if success and type(result) == "table" and result.Success then
		return true, result
	end

	local message = "Something went wrong, try again!"
	if success and type(result) == "table" and type(result.Message) == "string" then
		message = result.Message
	end
	setStatus(message, 2.5)
	return false, nil
end

local START_DELAY_SECONDS = 3

local function getModeLock(raidName: string, modeName: string, data: any): any
	if RunService:IsStudio() and workspace:GetAttribute("RaidModesOpen") then
		return nil
	end
	return RaidModes.Locked(data, modeName)
end

local function startRaid(raidName: string, modeName: string)
	if not canStartRaid then
		setStatus("Raid configuration is unavailable in this place.", 3.5)
		return
	end

	-- Don't fire the start flow while already inside a dungeon place.
	if isInDungeon() then
		setStatus("Already inside a dungeon or raid!", 2.5)
		return
	end

	-- Don't fire the start flow while a dungeon start is already pending.
	if raidStartPending then
		setStatus(Texts.Starting or "Entering the Raid...", 2.5)
		return
	end

	-- Match the raid menu's mode locks and party name format.
	local raid = RaidMenuConfig.Get(raidName)
	if not raid then
		setStatus("Raid not found!", 2.5)
		return
	end
	local data = if raid.SaveKey then fetchData(raid.SaveKey) else nil
	local lock = getModeLock(raidName, modeName, data)
	if lock then
		setStatus(RaidMenuConfig.LockText(lock, modeName), 3.5)
		return
	end

	-- Build and submit the team before opening the raid, as the raid menu does.
	local ok: boolean

	-- Unit IDs are the same values used by the game's Equip Best flow.
	local team, reason = getTeamToUse()
	print("[QuickStart] team built:", #team, "units, reason:", reason)
	if #team == 0 then
		local message = "Testing!"
		if reason == "inventory" then
			message = "Player data still loading - try again in a moment!"
		elseif reason == "inventory-empty" then
			message = "No units in inventory!"
		elseif reason == "no-characters" then
			message = "No character units in inventory!"
		elseif reason == "no-eligible" then
			message = "No Cosmic+ raid-eligible units - open stronger packs!"
		end
		setStatus(message, 3.5)
		return
	end

	ok = invokeRemote("SetTeam", table.clone(team))
	if not ok then
		return
	end

	ok = invokeRemote("Open", RaidModes.Party(raid.Name, modeName))
	if not ok then
		return
	end

	-- Start the raid. The delayed start can be cancelled (token)
	-- if the player toggles auto-start back off.
	local token = {}
	delayedStartToken = token
	setStatus("Starting in " .. START_DELAY_SECONDS .. "s...", 2.5)
	task.delay(START_DELAY_SECONDS, function()
		if delayedStartToken ~= token then
			return -- cancelled
		end
		delayedStartToken = nil
		invokeRemote("Start")
	end)
end

-- Cancels a pending delayed start (auto-start toggled back off).
local function cancelDelayedStart()
	delayedStartToken = nil
end

local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

local selectedRaid: string? = nil
local selectedMode: string = RaidModes.List[1].Name
local autoStart = false

	local card = ctx.makeCard(tab.right, "raid", "Auto Raid")

local raidDropdown, modeDropdown
local modeLocks = {}

local function rebuildModes()
	local raid = if selectedRaid then RaidMenuConfig.Get(selectedRaid) else nil
	local data = if raid and raid.SaveKey then PlayerData.Get(raid.SaveKey) else nil
	local options = {}
	table.clear(modeLocks)
	for _, mode in ipairs(RaidModes.List) do
		local lock = if raid then getModeLock(raid.Name, mode.Name, data) else nil
		modeLocks[mode.Name] = lock
		table.insert(options, {key = mode.Name, label = mode.Name .. (if lock then " (Locked)" else "")})
	end
	modeDropdown.SetOptions(options)
	modeDropdown.SetValue(selectedMode)
end

local function rebuildList()
	raidDropdown.SetOptions(getRaidNames())
	raidDropdown.SetValue(selectedRaid)
end

raidDropdown = ctx.makeDropdown(card, 1, {
	label = "Raid",
	placeholder = if RaidMenuConfig then "Select a raid..." else "Raid config unavailable",
	onSelect = function(name)
		selectedRaid = name
		selectedMode = RaidModes.List[1].Name
		modeDropdown.SetValue(selectedMode)
		local raid = RaidMenuConfig.Get(name)
		if raid and raid.SaveKey then
			task.spawn(fetchData, raid.SaveKey)
		end
		-- Selection only picks the dungeon; the lobby is created when
		-- the auto-start toggle is turned on.
	end,
})

modeDropdown = ctx.makeDropdown(card, 2, {
	label = "Difficulty",
	onSelect = function(modeName)
		local lock = modeLocks[modeName]
		if lock then
			setStatus(RaidMenuConfig.LockText(lock, modeName), 3.5)
			task.defer(modeDropdown.Open) -- a locked pick leaves the list open
			return
		end
		selectedMode = modeName
	end,
	-- The library marks the clicked row; put the real selection back.
	onChange = function()
		modeDropdown.SetValue(selectedMode)
	end,
})

-- Rebuild each list every time it opens, as the original panel did.
local openRaidList, openModeList = raidDropdown.Open, modeDropdown.Open

raidDropdown.Open = function()
	if not RaidMenuConfig then
		setStatus("Raid configuration is unavailable in this place.", 3.5)
		return
	end
	rebuildList()
	openRaidList()
end

modeDropdown.Open = function()
	if not selectedRaid then
		setStatus("Select a raid first!", 2.5)
		return
	end
	rebuildModes()
	openModeList()
end

rebuildList()
rebuildModes()

ctx.State.Features.AutoRaidStart = false
ctx.State.Features.AutoRaidSkip = false
ctx.State.Features.AutoRaidReady = false
ctx.makeToggle(card, 3, "Auto Start", "AutoRaidStart")
ctx.makeToggle(card, 4, "Auto Skip", "AutoRaidSkip")
ctx.makeToggle(card, 5, "Auto Ready", "AutoRaidReady")

ctx.FeatureHandlers.AutoRaidStart = function(enabled)
	autoStart = enabled

	if not autoStart then
		cancelDelayedStart()
		setStatus("Auto Start is off.")
		return
	end

	if not canStartRaid then
		setStatus("Auto Start is on. Raid configuration is unavailable.")
		return
	end

	if selectedRaid == nil then
		setStatus("Select a raid first.")
		autoStart = false
		ctx.State.Features.AutoRaidStart = false
		ctx.notify()
		return
	end
	-- Spawned so the toggle redraws without waiting for the server.
	task.spawn(startRaid, selectedRaid :: string, selectedMode)
end

-- Auto Skip calls the existing reel handler while enabled.
local autoSkip = false
local skipRun = 0
local reelHandler: any = nil

ctx.FeatureHandlers.AutoRaidSkip = function(enabled)
	autoSkip = enabled
	skipRun += 1
	local run = skipRun
	setStatus(if autoSkip then "Auto Skip is on." else "Auto Skip is off.")

	if not autoSkip then
		return
	end

	task.spawn(function()
		while autoSkip and skipRun == run and ctx.gui.Parent do
			if not reelHandler then
				local node: Instance? = LocalPlayer:FindFirstChild("PlayerScripts")
				for _, name in ipairs({"Client", "Controllers", "RaidChests", "Reel"}) do
					if not node then
						break
					end
					node = node:FindFirstChild(name)
				end
				if node and node:IsA("ModuleScript") then
					local ok, result = pcall(require, node)
					if ok and type(result) == "table" and type(result.Skip) == "function" then
						reelHandler = result
					end
				end
			end

			if reelHandler and autoSkip and skipRun == run then
				local ok = pcall(reelHandler.Skip)
				if not ok then
					reelHandler = nil
					setStatus("Raid reel skip failed.")
				end
				task.wait(0.2)
			else
				if autoSkip and skipRun == run then
					setStatus("Waiting for the raid reel handler.")
				end
				task.wait(1)
			end
		end
	end)
end

-- Auto Ready follows the results screen, including defeat results.
local autoReady = false
local readyRun = 0
local scheduledGui: Instance? = nil
local completedGui: Instance? = nil

local function scheduleReady(resultGui: Instance)
	if not autoReady or resultGui.Name ~= "RaidEnd" or resultGui == scheduledGui or resultGui == completedGui then
		return
	end
	scheduledGui = resultGui
	local run = readyRun
	task.spawn(function()
		local deadline = os.clock() + 15
		local replay: GuiButton? = nil
		while autoReady and readyRun == run and resultGui.Parent == PlayerGui and os.clock() < deadline do
			local button = resultGui:FindFirstChild("Replay", true)
			if button and button:IsA("GuiButton") then
				replay = button
				break
			end
			task.wait(0.1)
		end
		if not replay then
			if scheduledGui == resultGui then
				scheduledGui = nil
			end
			return
		end

		local manuallyVoted = false
		local connection = replay.Activated:Connect(function()
			manuallyVoted = true
		end)
		-- RaidEnd enables Replay after its results animation.
		task.wait(6)
		connection:Disconnect()
		if not autoReady or readyRun ~= run or resultGui.Parent ~= PlayerGui or manuallyVoted then
			if manuallyVoted then
				completedGui = resultGui
			end
			return
		end

		local remote: any = (TowerConfig :: any).Remote
		if type(remote) ~= "table" or type(remote.Namespace) ~= "string" or type(remote.Replay) ~= "string" then
			setStatus("Raid replay configuration is unavailable.")
			return
		end
		completedGui = resultGui
		local sent = pcall(function()
			Remotes.Get(remote.Namespace, remote.Replay):Fire()
		end)
		setStatus(if sent then "Replay requested." else "Could not request replay.")
	end)
end

PlayerGui.ChildAdded:Connect(scheduleReady)

ctx.FeatureHandlers.AutoRaidReady = function(enabled)
	autoReady = enabled
	readyRun += 1
	scheduledGui = nil
	setStatus(if autoReady then "Auto Ready is on." else "Auto Ready is off.")
	if autoReady then
		local resultGui = PlayerGui:FindFirstChild("RaidEnd")
		if resultGui then
			scheduleReady(resultGui)
		end
	end
end

-- Saved configs keep the chosen raid and difficulty alongside the toggles.
ctx.ConfigAdapters.autoRaid = {
	get = function()
		return {raid = selectedRaid, mode = selectedMode}
	end,
	set = function(data)
		if type(data) ~= "table" or not RaidMenuConfig or not data.raid or not RaidMenuConfig.Get(data.raid) then
			return
		end
		selectedRaid = data.raid
		for _, mode in ipairs(RaidModes.List) do
			if mode.Name == data.mode then
				selectedMode = data.mode
			end
		end
		raidDropdown.SetValue(selectedRaid)
		modeDropdown.SetValue(selectedMode)
	end,
}

if canStartRaid and type(PartyRemote.Started) == "string" then
	Remotes.Get(PartyRemote.Namespace, PartyRemote.Started):Connect(function()
		raidStartPending = true
		task.delay(TELEPORT_GRACE_SECONDS, function()
			raidStartPending = false
		end)
	end)
end
end)
if not raidOk then
	warn("[RayHub] Auto Raid could not load: " .. tostring(raidError))
end

end
