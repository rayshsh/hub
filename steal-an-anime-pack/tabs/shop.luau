return function(ctx)
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local MarketplaceService = game:GetService("MarketplaceService")
local Workspace = game:GetService("Workspace")

local LocalPlayer = Players.LocalPlayer

-- ----------------------------------------------------------
-- Config loading (cross-place compatible)
-- Existing modules are only read from, never modified.
-- Dungeon Place: DungeonShopConfig (rotating Limited Units Shop).
-- Main Place: DungeonShopConfig does not exist there, so the script
-- falls back to RobuxShopConfig's exclusive/limited units instead
-- of erroring. Missing modules are handled gracefully.
-- ----------------------------------------------------------
local function requireModule(parent, name)
	local module = parent and parent:FindFirstChild(name)
	if not module then
		return nil
	end
	local ok, result = pcall(require, module)
	if ok then
		return result
	end
	return nil
end

local Shared = ReplicatedStorage:FindFirstChild("Shared")
local Configs = Shared and Shared:FindFirstChild("Configs")
local Modules = Shared and Shared:FindFirstChild("Modules")
local DataReceiver = Modules and Modules:FindFirstChild("DataReceiver")

local DungeonShopConfig = requireModule(Configs, "DungeonShopConfig")
local RobuxShopConfig = requireModule(Configs, "RobuxShopConfig")
local ServerData = requireModule(DataReceiver, "ServerData")
local Remotes = requireModule(Modules, "Remotes")
local CharacterConfig = requireModule(Configs, "CharacterConfig")

-- Graceful stubs so the GUI still runs when a module is missing
if type(ServerData) ~= "table" then
	ServerData = {
		Get = function() return nil end,
		Subscribe = function() end,
		Request = function() end,
	}
end

-- Pick whichever shop configuration exists in the current place.
-- Rotation mode (the in-game Limited Units Shop): the config carrying the
-- rotation — DungeonShopConfig in the Dungeon Place, or RobuxShopConfig
-- where the Rotation is embedded in it. The stock panel must mirror the
-- shop's rotation, never the full unit database. Main Place fallback:
-- static exclusive offers from RobuxShopConfig.ExclusiveUnits.
local ShopConfig = nil
local shopMode = nil
if
	type(DungeonShopConfig) == "table"
	and type(DungeonShopConfig.Rotation) == "table"
	and DungeonShopConfig.Rotation.Enabled ~= false
then
	ShopConfig = DungeonShopConfig
	shopMode = "Dungeon"
elseif
	type(RobuxShopConfig) == "table"
	and type(RobuxShopConfig.Rotation) == "table"
	and RobuxShopConfig.Rotation.Enabled ~= false
then
	ShopConfig = RobuxShopConfig
	shopMode = "Dungeon"
elseif type(RobuxShopConfig) == "table" and type(RobuxShopConfig.ExclusiveUnits) == "table" then
	ShopConfig = RobuxShopConfig
	shopMode = "Main"
end

-- Offer lookup that works for both configs: DungeonShopConfig keeps its
-- offers in .Offers, while RobuxShopConfig keeps them in .ExclusiveUnits
-- (the same table the shop's rotation cards read from).
local function getOffer(unitName)
	if type(ShopConfig) ~= "table" then
		return nil
	end
	if type(ShopConfig.Offers) == "table" then
		return ShopConfig.Offers[unitName]
	end
	if type(ShopConfig.ExclusiveUnits) == "table" then
		return ShopConfig.ExclusiveUnits[unitName]
	end
	return nil
end

-- The name the game itself displays for a unit (shop cards, notifications).
-- Falls back to the internal unit name when CharacterConfig has no entry.
local function getUnitDisplayName(unitName)
	if type(CharacterConfig) == "table" and CharacterConfig.GetDisplayName then
		local ok, name = pcall(CharacterConfig.GetDisplayName, unitName)
		if ok and type(name) == "string" and name ~= "" then
			return name
		end
	end
	return unitName
end

-- Rarity of a unit (same source the shop UI reads for its cards);
-- nil when CharacterConfig has no entry for the unit
local function getUnitRarity(unitName)
	if type(CharacterConfig) == "table" and CharacterConfig.Get then
		local ok, character = pcall(CharacterConfig.Get, unitName)
		if ok and type(character) == "table" and type(character.Rarity) == "string" and character.Rarity ~= "" then
			return character.Rarity
		end
	end
	return nil
end

-- Rarity ranking (same ascending order as RebirthUtil's rarity rank list:
-- the game's canonical rarity ladder, with "Above All" at the top). Higher
-- rank = higher rarity; unknown rarities rank lowest.
local RARITY_ORDER = {
	"Common",
	"Uncommon",
	"Rare",
	"Epic",
	"Legendary",
	"Mythical",
	"Cosmic",
	"Divine",
	"Omniversal",
	"Eternal",
	"Primordial",
	"Exclusive",
	"Godlike",
	"Absolute",
	"???",
	"Immortal",
	"Supreme",
	"Divinity",
	"Above All",
}
local rarityRankLookup = {}
for index, rarity in RARITY_ORDER do
	rarityRankLookup[rarity] = index
end

local function getRarityRank(unitName)
	local rarity = getUnitRarity(unitName)
	return rarityRankLookup[rarity] or 0
end

-- Dropdown option text: display name plus rarity, e.g. "Sanz (Supreme)"
local function getUnitOptionText(unitName)
	local rarity = getUnitRarity(unitName)
	if rarity then
		return ("%s (%s)"):format(getUnitDisplayName(unitName), rarity)
	end
	return getUnitDisplayName(unitName)
end

-- ----------------------------------------------------------
-- State
-- ----------------------------------------------------------
local selectedUnits = {} -- unitName -> true (multi-select)
local selectedCurrency = "Golden Seal"
local autoBuyEnabled = false
local purchaseBusy = false
local lastFailAt = 0
local essenceCostCache = {} -- productId -> expected Essence cost
local boughtThisCycle = {} -- unitName -> rotation cycle it was bought in

-- ----------------------------------------------------------
-- Data helpers (read-only access to the shop systems)
-- ----------------------------------------------------------
local function getAllUnits()
	-- Every unit that can potentially appear in the shop in this place
	local units = {}
	if shopMode == "Dungeon" then
		for _, tierUnits in ShopConfig.Rotation.Units do
			for _, unitName in tierUnits do
				table.insert(units, unitName)
			end
		end
	elseif shopMode == "Main" then
		for unitName, unit in ShopConfig.ExclusiveUnits do
			-- Units flagged Limited are retired offers that can no
			-- longer be bought — skip them entirely.
			if unit.Limited ~= true then
				table.insert(units, unitName)
			end
		end
	end
	table.sort(units)
	return units
end

local function getProductId(unitName)
	local offer = getOffer(unitName)
	return offer and offer.ProductId or nil
end

local function currentCycle()
	if shopMode == "Dungeon" then
		return ShopConfig.RotationCycle(Workspace:GetServerTimeNow())
	end
	-- Main Place: no restock rotation; limited offers are one-time purchases
	return 0
end

-- Stock data key differs per place; both configs define ExclusiveStock
local stockDataKey = nil
if ShopConfig and type(ShopConfig.ExclusiveStock) == "table" then
	stockDataKey = ShopConfig.ExclusiveStock.DataKey
end

local function getStockTable()
	if not stockDataKey then
		return nil
	end
	local data = ServerData.Get(stockDataKey)
	if type(data) == "table" then
		return data
	end
	return nil
end

-- ----------------------------------------------------------
-- Admin Restock (Dungeon Place): a server-pushed extra offer that
-- gets its own shop section while its unit is NOT part of the
-- current rotation. Purchases go through the same product/remotes
-- as rotation units; only the stock key differs (AdminRestockKey
-- instead of RotationStockKey).
-- ----------------------------------------------------------
local function getAdminRestock()
	if shopMode ~= "Dungeon"
		or type(DungeonShopConfig) ~= "table"
		or type(DungeonShopConfig.GetAdminRestock) ~= "function"
	then
		return nil
	end
	local ok, result = pcall(DungeonShopConfig.GetAdminRestock)
	if ok and type(result) == "table" and type(result.Unit) == "string" then
		return result
	end
	return nil
end

-- Mirrors the shop UI's showAdmin check: the Admin Restock card only
-- counts while its unit is not in the current rotation. When the unit
-- IS in the rotation, it is sold as a normal rotation unit instead.
local function isAdminRestockActive(unitName)
	local admin = getAdminRestock()
	if not admin or admin.Unit ~= unitName then
		return false
	end
	local ok, rotation = pcall(DungeonShopConfig.GetRotation, currentCycle())
	if ok and type(rotation) == "table" and table.find(rotation, unitName) then
		return false
	end
	return true
end

-- A purchase is once per rotation cycle for rotation units, and once
-- per admin offer for Admin Restock units (keyed by the admin restock
-- id, so a new admin restock of the same unit is buyable again).
local function boughtKey(unitName, cycle)
	if isAdminRestockActive(unitName) then
		local admin = getAdminRestock()
		return "Admin:" .. tostring(admin.Id) .. ":" .. tostring(admin.Unit)
	end
	return cycle
end

-- Returns (left, total) for a unit; the server is the source of truth
local function getStockLeft(unitName, cycle)
	-- Admin Restock stock is tracked under its own admin key
	if isAdminRestockActive(unitName) then
		local admin = getAdminRestock()
		local total = tonumber(admin.Stock) or 0
		local stockTable = getStockTable()
		if not stockTable then
			-- Stock data has not loaded yet: remaining stock is unknown
			return nil, nil
		end
		local sold = tonumber(stockTable[DungeonShopConfig.AdminRestockKey(admin)]) or 0
		return math.max(0, total - sold), total
	end
	local total
	if shopMode == "Dungeon" then
		total = ShopConfig.RotationStock(unitName)
	elseif shopMode == "Main" then
		local unit = ShopConfig.ExclusiveUnits[unitName]
		total = unit and tonumber(unit.Stock) or nil
	end
	if not total then
		return nil, nil
	end
	local stockTable = getStockTable()
	if not stockTable then
		-- Stock data has not loaded yet: the remaining stock is unknown,
		-- not "full". Never assume full stock — sold-out units would slip
		-- through the filter and get listed as available.
		return nil, nil
	end
	local sold = 0
	if shopMode == "Dungeon" then
		sold = tonumber(stockTable[ShopConfig.RotationStockKey(unitName, cycle)]) or 0
	else
		-- Main Place: sold count is tracked per unit name when available
		sold = tonumber(stockTable[unitName]) or 0
	end
	return math.max(0, total - sold), total
end

-- Mirrors the shop UI's card filtering (DungeonShop setupSlot): a unit
-- card is only shown when it has an Offers entry AND a CharacterConfig
-- entry. Units failing either check are hidden from the shop.
local function isUnitDisplayedInShop(unitName)
	if shopMode == "Dungeon" then
		-- Mirrors the shop UI's rotation card setup: a card is only shown
		-- when the unit has an offer entry AND a CharacterConfig entry.
		if not getOffer(unitName) then
			return false
		end
		if type(CharacterConfig) == "table" and CharacterConfig.Get then
			local ok, character = pcall(CharacterConfig.Get, unitName)
			if not ok or character == nil then
				return false
			end
		end
		return true
	end
	return true
end

local function currentRotationUnits()
	if shopMode == "Dungeon" then
		local ok, result = pcall(ShopConfig.GetRotation, currentCycle())
		if ok and type(result) == "table" then
			-- Only list the units the shop is actually displaying: drop
			-- units with missing offers/CharacterConfig entries and never
			-- exceed the number of shop slots.
			local maxSlots = tonumber(#ShopConfig.Rotation.Slots) or #result
			local units = {}
			for i, unitName in result do
				if i > maxSlots then
					break
				end
				if isUnitDisplayedInShop(unitName) then
					table.insert(units, unitName)
				end
			end
			return units
		end
		return {}
	end
	-- Main Place fallback (no DungeonShopConfig rotation here): units
	-- flagged Limited are retired and unbuyable, so only exclusive
	-- units that are still purchasable and on stock are listed.
	if shopMode == "Main" then
		local now = Workspace:GetServerTimeNow()
		local units = {}
		for unitName, unit in ShopConfig.ExclusiveUnits do
			if unit.Limited ~= true then
				local endsAt = tonumber(unit.EndsAt)
				if not endsAt or endsAt > now then
					local left = getStockLeft(unitName, 0)
					if not left or left > 0 then
						table.insert(units, unitName)
					end
				end
			end
		end
		table.sort(units)
		return units
	end
	return {}
end

-- Whether a unit is currently purchasable in this place. The stock panel
-- only lists the units the shop displays, but auto-buy can pre-select any
-- unit from the pool: exclusive offers stay buyable by product id even
-- when the shop is not showing a card for them.
local function isUnitAvailable(unitName)
	if shopMode == "Dungeon" then
		-- Admin Restock units are buyable through their own shop card
		-- even though they are not part of the current rotation
		if isAdminRestockActive(unitName) then
			return true
		end
		return table.find(currentRotationUnits(), unitName) ~= nil
	elseif shopMode == "Main" then
		local unit = ShopConfig.ExclusiveUnits[unitName]
		if not unit or unit.Limited == true then
			return false
		end
		local endsAt = tonumber(unit.EndsAt)
		return not endsAt or endsAt > Workspace:GetServerTimeNow()
	end
	return false
end

local function secondsUntilRestock()
	if shopMode == "Dungeon" then
		local now = Workspace:GetServerTimeNow()
		local endsAt = ShopConfig.RotationEndsAt(currentCycle())
		return math.max(0, endsAt - now)
	end
	-- Main Place: no scheduled restock; count down to the soonest ending offer
	if shopMode == "Main" then
		local now = Workspace:GetServerTimeNow()
		local soonest = nil
		for _, unit in ShopConfig.ExclusiveUnits do
			if unit.Limited ~= true then
				local endsAt = tonumber(unit.EndsAt)
				if endsAt and endsAt > now and (not soonest or endsAt < soonest) then
					soonest = endsAt
				end
			end
		end
		if soonest then
			return math.max(0, soonest - now)
		end
	end
	return nil
end

local function getBalance(attributeName)
	return math.max(0, math.floor(tonumber(LocalPlayer:GetAttribute(attributeName)) or 0))
end

-- Best guess of the Essence price of a product (server corrects us if wrong)
local function getEssenceCost(productId)
	if essenceCostCache[productId] then
		return essenceCostCache[productId]
	end
	local ok, info = pcall(MarketplaceService.GetProductInfo, MarketplaceService, productId, Enum.InfoType.Product)
	local base = (ok and type(info) == "table") and (tonumber(info.UserBasePriceInRobux) or tonumber(info.PriceInRobux)) or nil
	if not base then
		return nil
	end
	local essencePerRobux = 1
	if ShopConfig and type(ShopConfig.Essence) == "table" and tonumber(ShopConfig.Essence.Robux) then
		essencePerRobux = tonumber(ShopConfig.Essence.Robux)
	end
	local cost = math.max(1, math.ceil(base / essencePerRobux))
	essenceCostCache[productId] = cost
	return cost
end

-- ----------------------------------------------------------
-- Purchase (Golden Seal or Essence only — never Robux)
-- ----------------------------------------------------------
local function attemptPurchase(unitName, currency)
	if type(Remotes) ~= "table" then
		return false, "Purchases unavailable in this place"
	end
	local productId = getProductId(unitName)
	if not productId then
		return false, "No product id for this unit"
	end

	purchaseBusy = true
	local result

	if currency == "Golden Seal" then
		local ok, res = pcall(function()
			return Remotes.Get("Monetization", "BuyWithSeal"):Invoke(productId)
		end)
		result = (ok and res) or nil
	else
		local expected = getEssenceCost(productId) or 1
		local ok, res = pcall(function()
			return Remotes.Get("Monetization", "BuyWithEssence"):Invoke({ProductId = productId, Expected = expected})
		end)
		result = (ok and res) or nil

		-- Server tells us the real price if our guess was off
		if type(result) == "table" and result.Reason == "Price" and type(result.Cost) == "number" then
			essenceCostCache[productId] = math.max(1, math.ceil(result.Cost))
			local ok2, res2 = pcall(function()
				return Remotes.Get("Monetization", "BuyWithEssence"):Invoke({ProductId = productId, Expected = essenceCostCache[productId]})
			end)
			result = (ok2 and res2) or nil
		end
	end

	purchaseBusy = false

	if type(result) ~= "table" then
		return false, "Purchase request failed"
	end
	if result.Success then
		return true, "Purchased!"
	end

	local messages = {
		NotEnough = "Not enough currency",
		Cooldown = "Pack cooldown active",
		DailyLimit = "Daily Essence limit reached",
		Limited = "Already bought this restock",
		SoldOut = "Sold out",
		RobuxOnly = "Not buyable with Seal/Essence",
		NotSold = "Not buyable this way",
	}
	local reason = tostring(result.Reason or "Unknown")
	return false, messages[reason] or reason
end

local function selectedCount()
	local count = 0
	for _ in selectedUnits do
		count += 1
	end
	return count
end

-- RayHub controls
local tab = ctx.addTab(1, "Shop")
local controls = ctx.makeCard(tab.left, nil, "Limited Units Shop")
local allUnits = getAllUnits()
if #allUnits == 0 then
	table.insert(allUnits, "(no units available)")
end
table.sort(allUnits, function(a, b)
	return getUnitDisplayName(a):lower() < getUnitDisplayName(b):lower()
end)

local unitOptions = {}
for _, unitName in ipairs(allUnits) do
	table.insert(unitOptions, {key = unitName, label = getUnitOptionText(unitName)})
end
local unitDropdown = ctx.makeDropdown(controls, 1, {
	label = "Unit", multi = true, searchable = true, maxHeight = 180,
	placeholder = "None selected", actions = true,
	onSelect = function(unitName, selected)
		selectedUnits[unitName] = selected and true or nil
		lastFailAt = 0
	end,
})
unitDropdown.SetOptions(unitOptions)

local availableUnits = {}
for _, unitName in ipairs(allUnits) do availableUnits[unitName] = true end
ctx.ConfigAdapters.shopUnits = {
	get = function()
		local units = {}
		for unitName in pairs(selectedUnits) do table.insert(units, unitName) end
		table.sort(units)
		return {units = units}
	end,
	set = function(settings)
		if type(settings) ~= "table" or type(settings.units) ~= "table" then return end
		table.clear(selectedUnits)
		for _, unitName in ipairs(settings.units) do
			if type(unitName) == "string" and availableUnits[unitName] then
				selectedUnits[unitName] = true
			end
		end
		unitDropdown.SetSelected(selectedUnits)
		lastFailAt = 0
	end,
}

local currencyDropdown = ctx.makeDropdown(controls, 2, {
	label = "Buy using",
	onSelect = function(option) selectedCurrency = option end,
})
currencyDropdown.SetOptions({"Golden Seal", "Essence"})
currencyDropdown.SetValue(selectedCurrency)
ctx.ConfigAdapters.shopCurrency = {
	get = function() return {currency = selectedCurrency} end,
	set = function(settings)
		if type(settings) ~= "table" then return end
		if settings.currency ~= "Golden Seal" and settings.currency ~= "Essence" then return end
		selectedCurrency = settings.currency
		currencyDropdown.SetValue(selectedCurrency)
	end,
}

local function setAutoBuy(enabled)
	autoBuyEnabled = enabled
	lastFailAt = 0
end
local featureName = "AutoBuyShop"
if ctx.State.Features[featureName] == nil then ctx.State.Features[featureName] = false end
ctx.FeatureHandlers[featureName] = setAutoBuy
ctx.makeToggle(controls, 3, "Auto Buy", featureName)

local statusLabel = ctx.makeLine(controls, 4, 12, ctx.THEME.subtext)
statusLabel.Text = "Auto Buy is disabled."
local function setStatus(text)
	statusLabel.Text = text
end

ctx.create("Frame", {
	LayoutOrder = 5, Size = UDim2.new(1, 0, 0, 1), BorderSizePixel = 0,
	BackgroundColor3 = ctx.THEME.stroke, BackgroundTransparency = 0.35, Parent = controls,
})
local stockHeader = ctx.makeLine(controls, 6, 12, ctx.THEME.text, Enum.Font.GothamBold)
stockHeader.Text = "Current Shop Stock"
local stockLabel = ctx.makeLine(controls, 7, 12, ctx.THEME.text)
stockLabel.Text = "Loading..."
local currencyRow = ctx.create("Frame", {
	LayoutOrder = 8, Size = UDim2.new(1, 0, 0, 34), BackgroundTransparency = 1, Parent = controls,
})
local function currencyLabel(color)
	return ctx.create("TextLabel", {
		Size = UDim2.new(1, 0, 0, 16), BackgroundTransparency = 1, Font = Enum.Font.Gotham,
		TextSize = 12, TextColor3 = color, TextXAlignment = Enum.TextXAlignment.Left, Parent = currencyRow,
	})
end
local sealLabel = currencyLabel(Color3.fromRGB(255, 214, 90))
sealLabel.Text = "Golden Seals: 0"
local essenceLabel = currencyLabel(Color3.fromRGB(215, 150, 255))
essenceLabel.Text = "Essence: 0"
local textService = game:GetService("TextService")
local function layoutCurrencies()
	local function textWidth(label)
		return math.ceil(textService:GetTextSize(label.Text, label.TextSize, label.Font, Vector2.new(10000, 1000)).X) + 2
	end
	local sealWidth, essenceWidth = textWidth(sealLabel), textWidth(essenceLabel)
	local fits = currencyRow.AbsoluteSize.X >= sealWidth + 12 + essenceWidth
	currencyRow.Size = UDim2.new(1, 0, 0, fits and 16 or 34)
	sealLabel.Position = UDim2.fromOffset(0, 0)
	sealLabel.Size = fits and UDim2.fromOffset(sealWidth, 16) or UDim2.new(1, 0, 0, 16)
	essenceLabel.Position = fits and UDim2.fromOffset(sealWidth + 12, 0) or UDim2.fromOffset(0, 18)
	essenceLabel.Size = fits and UDim2.fromOffset(essenceWidth, 16) or UDim2.new(1, 0, 0, 16)
end
table.insert(ctx.connections, currencyRow:GetPropertyChangedSignal("AbsoluteSize"):Connect(layoutCurrencies))
local restockLabel = ctx.makeLine(controls, 9, 12, ctx.THEME.subtext)

local function subscribe(key, callback)
	local subscription = ServerData.Subscribe(key, function()
		if ctx.Alive then callback() end
	end)
	if typeof(subscription) == "RBXScriptConnection" then
		table.insert(ctx.connections, subscription)
	elseif type(subscription) == "function" then
		ctx.CleanupHandlers["shop:" .. tostring(key)] = subscription
	end
end
-- ----------------------------------------------------------
-- Dynamic updates
-- ----------------------------------------------------------
local function formatClock(seconds)
	seconds = math.max(0, math.ceil(seconds))
	return string.format("%d:%02d:%02d", seconds // 3600, seconds % 3600 // 60, seconds % 60)
end

local function updateStockPanel()
	local cycle = currentCycle()
	local rotation = currentRotationUnits()
	local lines = {}
	if #rotation == 0 then
		table.insert(lines, "Loading shop rotation...")
	else
		for _, unitName in rotation do
			local left, total = getStockLeft(unitName, cycle)
			if left and total then
				if left > 0 then
					table.insert(lines, ("%s: %d/%d left"):format(unitName, left, total))
				else
					table.insert(lines, ("%s: SOLD OUT"):format(unitName))
				end
			else
				table.insert(lines, ("%s: ..."):format(unitName))
			end
		end
	end
	stockLabel.Text = table.concat(lines, "\n")

	-- Admin Restock line (only while its card is shown in the shop)
	if shopMode == "Dungeon" then
		local admin = getAdminRestock()
		if admin and isAdminRestockActive(admin.Unit) then
			local left, total = getStockLeft(admin.Unit, cycle)
			local line
			if left and total then
				if left > 0 then
					line = ("[ADMIN] %s: %d/%d left"):format(admin.Unit, left, total)
				else
					line = ("[ADMIN] %s: SOLD OUT"):format(admin.Unit)
				end
			else
				line = ("[ADMIN] %s: ..."):format(admin.Unit)
			end
			stockLabel.Text = stockLabel.Text .. "\n" .. line
		end
	end
end

local function updateRestockLabel()
	local secs = secondsUntilRestock()
	if secs == nil then
		restockLabel.Text = "Limited-time offers — no scheduled restock"
	elseif shopMode == "Main" then
		restockLabel.Text = ("Offers end in %s"):format(formatClock(secs))
	else
		restockLabel.Text = ("Next restock in %s"):format(formatClock(secs))
	end
end

local function updateCurrencies()
	sealLabel.Text = ("Golden Seals: %d"):format(getBalance("GoldenSealCount"))
	essenceLabel.Text = ("Essence: %d"):format(getBalance("EssenceCount"))
	layoutCurrencies()
end

table.insert(ctx.connections, LocalPlayer:GetAttributeChangedSignal("GoldenSealCount"):Connect(updateCurrencies))
table.insert(ctx.connections, LocalPlayer:GetAttributeChangedSignal("EssenceCount"):Connect(updateCurrencies))
updateCurrencies()

-- Live stock updates pushed by the server (when a stock feed exists here).
-- Subscribe alone does NOT fetch anything: it only fires once the topic is
-- already initialized on this client. Request the data up front so the
-- stock table is available immediately (otherwise every unit looks like
-- it has full stock and sold-out units stay listed).
if stockDataKey then
	subscribe(stockDataKey, function()
		updateStockPanel()
	end)
	pcall(ServerData.Request, stockDataKey)
end

-- Admin Restock feed: subscribe + request so the current admin offer is
-- known as soon as it appears. Unlike the rotation, an admin restock can
-- change at any time, so the feed keeps the auto-buyer in sync.
local adminRestockDataKey = nil
if shopMode == "Dungeon"
	and type(DungeonShopConfig) == "table"
	and type(DungeonShopConfig.AdminRestock) == "table"
then
	adminRestockDataKey = DungeonShopConfig.AdminRestock.DataKey
end
if adminRestockDataKey then
	subscribe(adminRestockDataKey, function()
		updateStockPanel()
	end)
	pcall(ServerData.Request, adminRestockDataKey)
end

-- How often the server expects stock data to be re-requested
local stockResyncSeconds = 60
if ShopConfig and type(ShopConfig.ExclusiveStock) == "table" then
	stockResyncSeconds = tonumber(ShopConfig.ExclusiveStock.ResyncSeconds) or 60
end

-- Periodic refresh of the stock panel (current shop units only) and
-- the restock countdown. The dropdown keeps the full rotation pool.
-- Stock data is re-requested on the config's resync interval so sold-out
-- units disappear from the panel soon after the server records a sale.
task.spawn(function()
	local lastResync = 0
	while ctx.Alive do
		updateStockPanel()
		updateRestockLabel()
		if os.clock() - lastResync >= stockResyncSeconds then
			lastResync = os.clock()
			if stockDataKey then
				pcall(ServerData.Request, stockDataKey)
			end
			if adminRestockDataKey then
				pcall(ServerData.Request, adminRestockDataKey)
			end
		end
		task.wait(0.5)
	end
end)

-- ----------------------------------------------------------
-- Auto Buy monitor loop
-- Runs ONLY while Auto Buy is enabled. Never uses Robux.
-- ----------------------------------------------------------
task.spawn(function()
	while ctx.Alive do
		if not ShopConfig then
			setStatus("Limited Units Shop is not available in this place.")
			task.wait(1)
		elseif autoBuyEnabled and not purchaseBusy then
			local currency = selectedCurrency
			local cycle = currentCycle()
			local count = selectedCount()

			if count == 0 then
				setStatus("No units selected — pick units in the UNIT dropdown.")
			else
				-- Scan the selected units and buy the one with the HIGHEST
				-- rarity that is currently listed in the shop with stock left
				-- (e.g. an "Above All" unit is always bought before any
				-- lower-rarity unit). Units that are unavailable, sold out, or
				-- already bought this restock are skipped; monitoring
				-- continues for the rest.
				local target = nil
				local targetKey = nil
				local targetRank = -1
				for unitName in selectedUnits do
					local key = boughtKey(unitName, cycle)
					if boughtThisCycle[unitName] ~= key and isUnitAvailable(unitName) then
						local left = getStockLeft(unitName, cycle)
						if left and left > 0 then
							local rank = getRarityRank(unitName)
							if rank > targetRank then
								target = unitName
								targetKey = key
								targetRank = rank
							end
						end
					end
				end

				if not target then
					setStatus(("Watching %d selected unit(s) — waiting for stock..."):format(count))
				elseif os.clock() - lastFailAt > 5 then
					setStatus(("Buying %s with %s..."):format(target, currency))
					local success, message = attemptPurchase(target, currency)
					if success then
						setStatus(("✔ %s — %s"):format(target, message))
						boughtThisCycle[target] = targetKey
					elseif message == "Already bought this restock" then
						setStatus(("%s already bought this restock — waiting for the next one..."):format(target))
						boughtThisCycle[target] = targetKey
						-- Auto Buy stays on; this unit is skipped for the rest of the cycle
					else
						setStatus(("✖ %s — retrying..."):format(message))
						lastFailAt = os.clock()
					end
				end
			end

			-- Restock awareness: poll fast and resync around the scheduled
			-- restock times (8:00 AM / 8:00 PM PHT) so new stock is caught instantly
			local untilRestock = secondsUntilRestock()
			if untilRestock and untilRestock < 120 and stockDataKey then
				pcall(ServerData.Request, stockDataKey)
				task.wait(0.25)
			else
				task.wait(1)
			end
		else
			-- Auto Buy disabled: no monitoring for purchases, no purchases
			setStatus("Auto Buy is disabled.")
			task.wait(0.5)
		end
	end
end)
end
