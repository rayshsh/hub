--!strict
return function(ctx)
-- RealTimeLootFeed
-- Shows loot obtained during a dungeon run in real time in a single panel.
-- Dynamically detects loot by watching LocalPlayer attributes and PlayerData
-- numbers: at run start every value is snapshotted, and any value that
-- increases during the run is displayed as loot (delta only, never totals).
-- No existing game scripts are modified.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- Optional config modules (loaded defensively so the feed still works if one is missing)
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
local RarityColors = safeRequire(data and data:FindFirstChild("RarityColors"))
local PacksConfig = safeRequire(configs and configs:FindFirstChild("PacksConfig"))
local TowerConfig = safeRequire(configs and configs:FindFirstChild("TowerConfig"))
local PlayerData = safeRequire(receiver and receiver:FindFirstChild("PlayerData"))

local LocalPlayer = Players.LocalPlayer
if not LocalPlayer then
	return
end

-- Fallback palette for rarities not present in RarityColors
local FALLBACK_RARITY_COLORS = {
	Common = Color3.fromRGB(180, 180, 180),
	Uncommon = Color3.fromRGB(50, 205, 50),
	Rare = Color3.fromRGB(0, 150, 255),
	Epic = Color3.fromRGB(148, 0, 211),
	Legendary = Color3.fromRGB(255, 215, 0),
	Mythical = Color3.fromRGB(255, 80, 80),
	Cosmic = Color3.fromRGB(120, 80, 255),
	Divine = Color3.fromRGB(255, 235, 130),
	Omniversal = Color3.fromRGB(90, 220, 255),
	Eternal = Color3.fromRGB(170, 0, 255),
	Primordial = Color3.fromRGB(255, 120, 255),
	Exclusive = Color3.fromRGB(0, 255, 200),
	Godlike = Color3.fromRGB(255, 165, 0),
	Absolute = Color3.fromRGB(255, 255, 255),
	Immortal = Color3.fromRGB(255, 60, 60),
	Supreme = Color3.fromRGB(60, 255, 255),
	Divinity = Color3.fromRGB(255, 220, 120),
}

local function getRarityColor(rarity)
	if RarityColors and rarity then
		local color = RarityColors[rarity]
		if color then
			return color
		end
	end
	if rarity and FALLBACK_RARITY_COLORS[rarity] then
		return FALLBACK_RARITY_COLORS[rarity]
	end
	-- Derive a stable color from the rarity name so unknown tiers still look distinct
	if rarity then
		local hash = 0
		for i = 1, #rarity do
			hash = (hash * 31 + string.byte(rarity, i)) % 360
		end
		return Color3.fromHSV(hash / 360, 0.65, 1)
	end
	return Color3.fromRGB(200, 200, 200)
end

-- Converts a Color3 to a RichText hex color string
local function toHex(color)
	return string.format("#%02x%02x%02x",
		math.floor(color.R * 255 + 0.5),
		math.floor(color.G * 255 + 0.5),
		math.floor(color.B * 255 + 0.5))
end

-- Rarity hierarchy, resolved at runtime from the game's own configs so new
-- or reordered tiers are followed automatically. Entries are sorted by this
-- so they stay in a stable order instead of jumping around as loot arrives.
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

-- Loot feed exclusions: progression stats that increase during a run but are
-- not items obtained
local EXCLUDED_LOOT = {
	["speed"] = true,
	["cash"] = true,
	["dungeon experience"] = true,
}

-- Pity counters track guarantee progress, not items obtained. The dungeon's
-- pity store name comes from TowerConfig.Dungeon.PityStore, and any other
-- pity-named field (summon/craft pity, etc.) is filtered by the same check.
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
	-- Catch any pity counter regardless of prefix/suffix (e.g. "valleypitycount_v1")
	return string.find(key, "pity", 1, true) ~= nil
end

-- Build a quick lookup for ItemConfig items by Id
local itemById = {}
if ItemConfig and type(ItemConfig.Items) == "table" then
	for _, item in ItemConfig.Items do
		if type(item) == "table" and item.Id then
			itemById[item.Id] = item
		end
	end
end

-- Lookup of pack drops defined by the dungeon reward table (matches the game's own logic)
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
local card = ctx.makeCard(tab.left, nil, "Auto Dungeon")
local divider = ctx.create("Frame", {
	LayoutOrder = 2, Size = UDim2.new(1, 0, 0, 18), BackgroundTransparency = 1, Parent = card,
})
local function dividerLine(position)
	ctx.create("Frame", {
		AnchorPoint = Vector2.new(0, 0.5), Position = position, Size = UDim2.new(0.5, -28, 0, 1),
		BorderSizePixel = 0, BackgroundColor3 = ctx.THEME.stroke, BackgroundTransparency = 0.35, Parent = divider,
	})
end
dividerLine(UDim2.new(0, 0, 0.5, 0))
dividerLine(UDim2.new(0.5, 28, 0.5, 0))
ctx.create("TextLabel", {
	AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(50, 18),
	BackgroundTransparency = 1, Text = "LOOT", Font = Enum.Font.GothamBold, TextSize = 14,
	TextColor3 = ctx.THEME.subtext, Parent = divider,
})
local panel = ctx.create("Frame", {
	LayoutOrder = 3, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
	BackgroundTransparency = 1, Visible = false, Parent = card,
}, {ctx.vlist(4)})
local list = ctx.create("ScrollingFrame", {
	LayoutOrder = 1, Size = UDim2.new(1, 0, 0, 220), BackgroundTransparency = 1,
	BorderSizePixel = 0, ScrollBarThickness = 3, CanvasSize = UDim2.new(),
	AutomaticCanvasSize = Enum.AutomaticSize.Y, Parent = panel,
})
local entriesLabel = ctx.create("TextLabel", {
	Size = UDim2.new(1, -6, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
	BackgroundTransparency = 1, Font = Enum.Font.GothamBold, TextSize = 11,
	TextColor3 = ctx.THEME.text, TextXAlignment = Enum.TextXAlignment.Left,
	TextYAlignment = Enum.TextYAlignment.Top, RichText = false, TextWrapped = true,
	Text = "", Parent = list,
})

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

----------------------------------------------------------------
-- Loot feed logic
----------------------------------------------------------------

local MAX_ENTRIES = 50
local entriesByKey = {}
local entrySeq = 0
local totalEntries = 0
local webhookInterval = 30 * 60
local webhookLoopGeneration = 0

-- Normalizes a display name into the stacking key so the same item always
-- stacks even when its name arrives with different casing, extra spacing, or
-- a plural "s" from a different data field (e.g. "Trait Reroll" vs "Trait Rerolls")
local function normalizeKey(name)
	local key = tostring(name)
	key = string.gsub(key, "^%s+", "")
	key = string.gsub(key, "%s+$", "")
	key = string.gsub(key, "%s+", " ")
	return string.lower(key)
end

-- Finds an existing entry for a display name, also matching singular/plural
-- variants so "Gems" stacks with "Gem" and "Rerolls" with "Reroll"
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

-- Formats one loot line: rarity-colored name, dimmed count
local function formatEntryText(name, count, rarity)
	local countText = if count % 1 == 0 then tostring(count) else string.format("%.2g", count)
	-- Render using the RayHub text theme.
	return string.format("%s x%s", name, countText)
end

-- Rebuilds the single text list from all tracked entries, sorted by rarity
-- tier first, then newest within a tier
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

	-- Skip excluded non-loot stats (Speed, Cash, Dungeon Experience, pity counters)
	if isExcludedLoot(key) then
		return
	end

	if existing then
		-- Stack: same item adds to the existing entry's count (x2 + x5 -> x7)
		-- and the entry keeps its place in the rarity-sorted list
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

	-- Trim the oldest entries if the feed grows too long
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

----------------------------------------------------------------
-- Inventory record detection
--
-- The game also marks items "Won in this dungeon" via inventory records
-- (ClaimedAt >= DungeonSince). We watch that data live as a second channel.
----------------------------------------------------------------

local knownIds = {} -- record Ids already baselined (already shown or predating the run)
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
		-- While in a dungeon, records claimed during this run are not baselined,
		-- so the run's loot so far shows in the feed (matches the game's
		-- "Won in this dungeon" marking logic).
		if not dungeonSince or not record.ClaimedAt or not (dungeonSince <= record.ClaimedAt) then
			knownIds[record.Id] = true
		end
	end
	baselineTaken = true
end

-- Resolves an inventory record into display info for the feed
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

----------------------------------------------------------------
-- Dynamic value detection
--
-- No item, attribute, or data-field names are hardcoded. When a dungeon run
-- starts we snapshot every LocalPlayer attribute and every top-level
-- PlayerData number. While the run is active, any value that INCREASES is
-- shown as loot using only the amount obtained (the delta), never the
-- player's total. Decreases (spending) just move the baseline, and changes
-- that happen outside an active run are ignored.
----------------------------------------------------------------

local attributeBaselines = {}
local dataBaselines = {}

-- Derives a display name from a raw key: "GoldenSealCount" -> "Golden Seal"
local function prettifyName(raw)
	local name = string.gsub(tostring(raw), "Count$", "")
	name = string.gsub(name, "(%l)(%u)", "%1 %2")
	return name
end

-- Bookkeeping fields (timestamps, playtime, versions, etc.) change over time
-- but are not loot, so they are never displayed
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

-- Resolves a raw key into display info, using the game's item config for
-- rarity when the key matches a known item
local function resolveMeta(rawKey)
	local pretty = prettifyName(rawKey)
	-- Also try the bare Id ("GoldenSealCount" -> "GoldenSeal") so mirrored
	-- cosmetic count attributes resolve their ItemConfig rarity
	local bare = string.gsub(tostring(rawKey), "Count$", "")
	local item = itemById[pretty] or itemById[rawKey] or itemById[bare]
	return pretty, item and item.Rarity, item ~= nil
end

-- Track connections through RayHub so unloading disconnects them.
trackConnection(LocalPlayer.AttributeChanged, function(attr)
	local value = LocalPlayer:GetAttribute(attr)
	local baseline = attributeBaselines[attr]
	attributeBaselines[attr] = value

	-- DungeonSince is the run marker; bookkeeping fields are not loot;
	-- changes outside an active run are not loot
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

----------------------------------------------------------------
-- Wiring
----------------------------------------------------------------

-- Watch the inventory for new loot records
if PlayerData and type(PlayerData.Subscribe) == "function" then
	subscribePlayerData("Inventory", function()
		scanInventory()
	end)

	-- Make sure the inventory data gets requested/synced
	if type(PlayerData.Request) == "function" then
		pcall(PlayerData.Request, "Inventory")
	end
end

-- Any top-level PlayerData number that increases during the run is loot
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

-- Reset the feed and re-snapshot baselines whenever a new run starts, so
-- pre-run totals are never shown as loot
trackConnection(LocalPlayer:GetAttributeChangedSignal("DungeonSince"), function()
	clearFeed()
	takeBaseline()
	snapshotAttributes()
	snapshotData()
end)

-- Initial baselines
snapshotAttributes()
snapshotData()

----------------------------------------------------------------
-- Auto Dungeon
----------------------------------------------------------------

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

local waveLine = ctx.makeLine(controls, 1, 12, ctx.THEME.text, Enum.Font.GothamBold)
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

local ultLine = ctx.makeLine(controls, 5, 11, ctx.THEME.subtext)
ultLine.Text = "Auto Ult: unavailable"
ultLine.Visible = false

-- Hidden, as in the original script.
status = ctx.makeLine(controls, 6, 11, ctx.THEME.subtext)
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

-- Rebuild from TowerConfig so additions made in future config revisions appear automatically.
task.spawn(function()
	while gui.Parent do
		task.wait(10)
		refreshDungeons()
	end
end)
end

end
