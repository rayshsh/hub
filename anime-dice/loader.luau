local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local env = (getgenv and getgenv()) or _G

if env.RayHub and env.RayHub.Unload then
	pcall(env.RayHub.Unload)
end
if env.RayHubContext then env.RayHubContext.Alive = false end

-- A previous unload can fail partway through; remove any GUI it left behind.
do
	local roots = {}
	local ok, root = pcall(function() return gethui and gethui() end)
	if ok and root then table.insert(roots, root) end
	ok, root = pcall(function() return game:GetService("CoreGui") end)
	if ok and root then table.insert(roots, root) end
	local player = Players.LocalPlayer
	if player then
		local playerGui = player:FindFirstChildOfClass("PlayerGui")
		if playerGui then table.insert(roots, playerGui) end
	end
	for _, rootInstance in ipairs(roots) do
		for _, instance in ipairs(rootInstance:GetDescendants()) do
			if instance:IsA("ScreenGui") and instance.Name == "RayHubAutoRoll" then
				pcall(function() instance:Destroy() end)
			end
		end
	end
end

local SCRIPT_NAME = "RayHub"
local SESSION_STARTED_AT = os.clock()
local STARTUP_DELAY = 6   
do
	if not game:IsLoaded() then game.Loaded:Wait() end

	local lp = Players.LocalPlayer
	while not lp do
		task.wait(0.25)
		lp = Players.LocalPlayer
	end

	lp:WaitForChild("PlayerGui")
	ReplicatedStorage:WaitForChild("Framework", 60) 

	local deadline = os.clock() + 30
	while not lp.Character and os.clock() < deadline do
		task.wait(0.25)
	end
	local char = lp.Character
	if char then
		char:WaitForChild("HumanoidRootPart", 15)
	end

	task.wait(STARTUP_DELAY)
end

local player = Players.LocalPlayer
local CONFIG = {
	DefaultHotkey = Enum.KeyCode.LeftControl,

	RollAmount = 5,           
	RollDelay = 0.1,          
	MaxRollErrors = 5,        
	RollErrorDelay = 3,       

	RemoteWaitTimeout = 10,
	InvokeTimeout = 15,
	StepDelay = 1,
	TeleportSettle = 2,

	ArriveDistance = 8,

	TowerRestartCooldown = 3, 
	TowerTickInterval = 1,    
	BestTowerPreference = "MostAdvanced",
	BestReevalInterval = 30,
	EquipDelay = 1,
	EquipOnProbe = false,
	IsRunActive = nil,

	RunActiveCandidates = { "isInTower", "isRunning", "isInRun", "hasActiveRun" },
}

local TOWER_MODES = { "Single", "Best Leaf Tower" }
local State = {
	Features = {
		AutoTower = false, AutoEquipBest = false, AutoPotion = false, AutoFusePotion = false,
		AutoTraitReroll = false, TraitRerollEventOnly = false,
		AutoGradeReroll = false, GradeRerollEventOnly = false, AutoQuirkReroll = false,
		AutoUnitsFuse = false, SkipFuseAnimation = false,
		TradeSendMax = false, TradeAutoSend = false, AutoAcceptTrade = false, AutoAcceptUseWhitelist = false,
		ConfigsAutosave = false,
		ConfigsPerAccount = false,
		AutoExecute = env.RayHubAutoExecuteEnabled == true,
		AntiAfk = false, AutoReconnect = false,
	},
	Hotkey = CONFIG.DefaultHotkey,

	TowerMode = "Best Leaf Tower",
	SelectedTower = nil,
	TowerStatus = "Off",
	TowerDetail = "Auto Tower is disabled.",

	TowerStats = {
		Runs = 0,          
		Floors = 0,        
		Best = 0,          
		Floor = nil,      
		LastFloor = nil,  
		Tracking = false, 
	},
}

local listeners = {}
local function onChange(fn) table.insert(listeners, fn) end
local function notify()
	for _, fn in ipairs(listeners) do
		pcall(fn)
	end
end

local BLUE = Color3.fromRGB(120, 170, 255)
local GREEN = Color3.fromRGB(90, 215, 120)
local YELLOW = Color3.fromRGB(255, 200, 80)
local ORANGE = Color3.fromRGB(255, 150, 70)
local GRAY = Color3.fromRGB(150, 150, 160)
local RED = Color3.fromRGB(240, 85, 85)

local function getRemote(path, timeout, shouldContinue)
    local node = ReplicatedStorage
    for _, name in ipairs(path) do
        if shouldContinue then
            local deadline = timeout and (os.clock() + timeout)
            local child
            repeat
                if not shouldContinue() then return nil end
                child = node:FindFirstChild(name)
                if child then break end
                if deadline and os.clock() >= deadline then return nil end
                task.wait(0.05)
            until false
            node = child
        else
            node = node:WaitForChild(name, timeout)
            if not node then return nil end
        end
    end
    return node
end
local function pathString(path)
	return "ReplicatedStorage." .. table.concat(path, ".")
end

local inFlight = {}
local function invoke(remote, ...)
	local args = table.pack(...)
	local done, ok, result = false, false, nil

	local waited = os.clock()
	while inFlight[remote] do
		if os.clock() - waited > CONFIG.InvokeTimeout then
			return false, "previous call still pending"
		end
		task.wait(0.1)
	end

	inFlight[remote] = true
	task.spawn(function()
		ok, result = pcall(function()
			return remote:InvokeServer(table.unpack(args, 1, args.n))
		end)
		done = true
		inFlight[remote] = nil
	end)

	local t0 = os.clock()
	while not done do
		if os.clock() - t0 > CONFIG.InvokeTimeout then
			return false, "timed out"
		end
		task.wait(0.05)
	end
	return ok, result
end

local function getHRP(timeout)
	local deadline = os.clock() + (timeout or 0)
	repeat
		local char = player.Character
		local hrp = char and char:FindFirstChild("HumanoidRootPart")
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		if hrp and hum and hum.Health > 0 then
			return hrp
		end
		if timeout then task.wait(0.2) end
	until not timeout or os.clock() > deadline
	return nil
end

local AutumnTravel = { travelRemote = nil, traveling = false, movementOwner = nil, questRequested = false, autoQuestMoving = false, autoQuestRequested = false, autoQuestRequestCount = 0,
	buyRequested = false } 

local function canContinue(shouldContinue)
	return not shouldContinue or shouldContinue()
end

function AutumnTravel.acquire(owner, shouldContinue)
	local deadline = os.clock() + 90
	while ((AutumnTravel.movementOwner and AutumnTravel.movementOwner ~= owner) or (AutumnTravel.rollRemote and inFlight[AutumnTravel.rollRemote])) and canContinue(shouldContinue) and os.clock() < deadline do
		task.wait(0.1)
	end
	if not canContinue(shouldContinue) or os.clock() >= deadline then return false end
	AutumnTravel.movementOwner = owner
	return true
end

function AutumnTravel.release(owner)
	if AutumnTravel.movementOwner == owner then AutumnTravel.movementOwner = nil end
end
function AutumnTravel.findZone(zoneName)
	if type(zoneName) ~= "string" or zoneName == "" then return nil end
	local zones = workspace:FindFirstChild("Zones")
	local zone = zones and zones:FindFirstChild(zoneName)
	return zone and (zone:IsA("BasePart") or zone:IsA("Model")) and zone or nil
end

function AutumnTravel.isNearZone(zoneName, margin)
	local zone, root = AutumnTravel.findZone(zoneName), getHRP()
	if not zone or not root then return false end
	local frame, size = zone:IsA("Model") and zone:GetBoundingBox() or zone.CFrame, zone:IsA("Model") and select(2, zone:GetBoundingBox()) or zone.Size
	local localPosition = frame:PointToObjectSpace(root.Position)
	local half = size / 2 + Vector3.new(margin or 0, margin or 0, margin or 0)
	return math.abs(localPosition.X) <= half.X and math.abs(localPosition.Y) <= half.Y and math.abs(localPosition.Z) <= half.Z
end

function AutumnTravel.isInAutumnWorld()
	local zone = AutumnTravel.findZone("AutumnWorld")
	local root = getHRP()
	if not zone or not root then return false end
	local frame, size
	if zone:IsA("Model") then
		frame, size = zone:GetBoundingBox()
	else
		frame, size = zone.CFrame, zone.Size
	end
	local position = frame:PointToObjectSpace(root.Position)
	local half = size / 2
	return math.abs(position.X) <= half.X and math.abs(position.Y) <= half.Y and math.abs(position.Z) <= half.Z
end

function AutumnTravel.ensureInAutumnWorld(shouldContinue)
	local characterDeadline = os.clock() + 15
	while canContinue(shouldContinue) and not getHRP() and os.clock() < characterDeadline do
		task.wait(0.2)
	end
	if not canContinue(shouldContinue) then return false, "Cancelled." end
	if not getHRP() then return false, "Character not found." end
	if AutumnTravel.isInAutumnWorld() then return true end

	local waitDeadline = os.clock() + CONFIG.InvokeTimeout * 2
	while AutumnTravel.traveling and canContinue(shouldContinue) and os.clock() < waitDeadline do
		if AutumnTravel.isInAutumnWorld() then return true end
		task.wait(0.1)
	end
	if not canContinue(shouldContinue) then return false, "Cancelled." end
	if AutumnTravel.isInAutumnWorld() then return true end
	if AutumnTravel.traveling then return false, "Travel is still in progress." end

	AutumnTravel.traveling = true
	local function finish(success, reason)
		AutumnTravel.traveling = false
		return success, reason
	end

	local found, remote = pcall(function()
		return AutumnTravel.travelRemote or getRemote({ "Network", "AutumnService", "RF", "Travel" }, CONFIG.RemoteWaitTimeout, shouldContinue)
	end)
	if not found or not remote then return finish(false, "Travel remote not found.") end
	AutumnTravel.travelRemote = remote

	local called, ok, result = pcall(invoke, remote, "Autumn")
	if not called then return finish(false, tostring(ok)) end
	if not canContinue(shouldContinue) then return finish(false, "Cancelled.") end
	if not ok or result == false then return finish(false, "Travel failed: " .. tostring(result)) end

	local deadline = os.clock() + 15
	while canContinue(shouldContinue) and not AutumnTravel.isInAutumnWorld() and os.clock() < deadline do
		task.wait(0.25)
	end
	if not canContinue(shouldContinue) then return finish(false, "Cancelled.") end
	if not AutumnTravel.isInAutumnWorld() then return finish(false, "Timed out waiting for Autumn World.") end
	return finish(true)
end
function AutumnTravel.pivotToZone(zoneName, shouldContinue, margin, destinationOffset)
    local zone = AutumnTravel.findZone(zoneName)
    if not zone then return false, "Zone not found: " .. tostring(zoneName) end
    local root = getHRP(15)
    if not canContinue(shouldContinue) then return false, "Cancelled." end
    if not root then return false, "Character not found." end
    local frame, size = zone:IsA("Model") and zone:GetBoundingBox() or zone.CFrame, zone:IsA("Model") and select(2, zone:GetBoundingBox()) or zone.Size
    local offsets = zoneName == "LeafDice"
        and { Vector3.zero, Vector3.new(12, 0, 0), Vector3.new(-12, 0, 0), Vector3.new(0, 0, 12), Vector3.new(0, 0, -12) }
        or { Vector3.zero, Vector3.new(3, 0, 0), Vector3.new(-3, 0, 0), Vector3.new(0, 0, 3), Vector3.new(0, 0, -3) }
    if destinationOffset then table.insert(offsets, 1, destinationOffset) end
    local character = player.Character
    local rootOffset = character:GetPivot():ToObjectSpace(root.CFrame)
    for _, offset in ipairs(offsets) do
        if not canContinue(shouldContinue) then return false, "Cancelled." end
        local localPoint = Vector3.new(offset.X, 0, offset.Z)
        if math.abs(localPoint.X) <= size.X / 2 + (margin or 0) and math.abs(localPoint.Z) <= size.Z / 2 + (margin or 0) then
            local destination = frame * CFrame.new(localPoint)
            local ok = pcall(function() character:PivotTo(CFrame.new(destination.Position) * (root.CFrame - root.Position) * rootOffset:Inverse()) end)
            if ok then
                task.wait()
                if player.Character == character and AutumnTravel.isNearZone(zoneName, margin) then return true end
            end
        end
    end
    return false, "Could not verify arrival at zone: " .. tostring(zoneName)
end


local FeatureHandlers, CleanupHandlers = {}, {}
local configDirtyHandler
local function markConfigDirty(name)
	if configDirtyHandler then pcall(configDirtyHandler, name) end
end
local function SetFeature(name, value)
	if State.Features[name] == nil then return end
	value = value and true or false
	if State.Features[name] == value then return end
	State.Features[name] = value
	local handler = FeatureHandlers[name]
	if handler then handler(value) end
	notify()
	markConfigDirty(name)
end
local function GetFeature(name)
	return State.Features[name]
end

local TweenService = game:GetService("TweenService")

local function create(class, props, children)
	local inst = Instance.new(class)
	for k, v in pairs(props) do
		inst[k] = v
	end
	for _, child in ipairs(children or {}) do
		child.Parent = inst
	end
	return inst
end

local function corner(r) return create("UICorner", { CornerRadius = UDim.new(0, r or 6) }) end
local function pill() return create("UICorner", { CornerRadius = UDim.new(1, 0) }) end
local function stroke(color, thickness)
	return create("UIStroke", {
		Color = color,
		Thickness = thickness or 1,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	})
end
local function pad(l, t, r, b)
	return create("UIPadding", {
		PaddingLeft = UDim.new(0, l), PaddingTop = UDim.new(0, t),
		PaddingRight = UDim.new(0, r), PaddingBottom = UDim.new(0, b),
	})
end
local function vlist(gap)
	return create("UIListLayout", { Padding = UDim.new(0, gap or 8), SortOrder = Enum.SortOrder.LayoutOrder })
end

local function formatNumber(n)
	local s = (n % 1 == 0) and string.format("%d", n) or string.format("%.2f", n)
	local int, frac = s:match("^(%d+)(%.?%d*)$")
	if not int then return s end
	local r = int:reverse():gsub("(%d%d%d)", "%1,")
	r = r:reverse():gsub("^,", "")
	return r .. frac
end

local function makeChevron(parent, position, color)
	local box = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = position,
		Size = UDim2.fromOffset(12, 12),
		BackgroundTransparency = 1,
		Parent = parent,
	})
	for _, spec in ipairs({ { 45, 3.75 }, { -45, 8.25 } }) do
		create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromOffset(spec[2], 5.75),
			Size = UDim2.fromOffset(7, 2),
			Rotation = spec[1],
			BackgroundColor3 = color,
			BorderSizePixel = 0,
			Parent = box,
		}, { create("UICorner", { CornerRadius = UDim.new(1, 0) }) })
	end
	return box
end

local fetch = env.RayHubFetch or function(url) return game:HttpGet(url) end
local uiLibraryUrl = "https://raw.githubusercontent.com/rayshsh/hub/refs/heads/main/hub/ui_library.luau"
local uiSource = fetch(uiLibraryUrl)
local uiChunk, uiCompileError = loadstring(uiSource, "=RayHub/ui_library.luau")
assert(uiChunk, uiCompileError or "Could not compile shared UI library")
local UI = uiChunk()
local uiApp = UI.new({
    GuiName = "RayHubAutoRoll", Title = "Ray Hub", ScriptName = SCRIPT_NAME,
    Players = Players, player = player, State = State, CONFIG = CONFIG,
    FeatureHandlers = FeatureHandlers, CleanupHandlers = CleanupHandlers,
    ConfigAdapters = {}, Features = State.Features, DefaultHotkey = CONFIG.DefaultHotkey,
})
local uiContext = uiApp.Context
local THEME, gui = uiContext.THEME, uiContext.gui
local connections, refreshers = uiContext.connections, uiContext.refreshers
local create, corner, stroke, pill = uiContext.create, uiContext.corner, uiContext.stroke, uiContext.pill
local pad, vlist = uiContext.pad, uiContext.vlist
local addTab, makeCard, makeToggle = uiContext.addTab, uiContext.makeCard, uiContext.makeToggle
local makeDropdown, makeLine, makeInput = uiContext.makeDropdown, uiContext.makeLine, uiContext.makeInput
local makeButton, makeModal = uiContext.makeButton, uiContext.makeModal

uiContext.Alive = true
uiContext.TOWER_MODES = TOWER_MODES
uiContext.AutumnTravel = AutumnTravel
uiContext.getHRP, uiContext.getRemote = getHRP, getRemote
uiContext.invoke, uiContext.pathString = invoke, pathString
uiContext.formatNumber = formatNumber
uiContext.BLUE, uiContext.GREEN = BLUE, GREEN
uiContext.YELLOW, uiContext.ORANGE, uiContext.GRAY, uiContext.RED = YELLOW, ORANGE, GRAY, RED
env.RayHubContext = uiContext
env.RayHubLoadModule = function(fileName)
	local url = "https://raw.githubusercontent.com/rayshsh/hub/refs/heads/main/hub/anime-dice/tabs/" .. fileName
	local source = fetch(url)
	local chunk, compileError = loadstring(source)
	if type(chunk) ~= "function" then error(compileError or "Could not compile " .. fileName, 0) end
	local initialize = chunk()
	if type(initialize) ~= "function" then error("Invalid tab module: " .. fileName, 0) end
	return initialize(uiContext)
end

env.RayHubLoadModule("event.luau")
env.RayHubLoadModule("reroll.luau")
env.RayHubLoadModule("potion.luau")
env.RayHubLoadModule("tower.luau")
env.RayHubLoadModule("trade.luau")
env.RayHubLoadModule("misc.luau")
env.RayHubLoadModule("settings.luau")
uiApp:SelectTab("Event")


local function Unload() uiApp:Unload() end

local sharedUnload = uiApp.Unload
function uiApp:Unload()
    if not uiContext.Alive then return end
    uiContext.Alive = false
    sharedUnload(self)
    for name in pairs(State.Features) do State.Features[name] = false end
    env.RayHubContext = nil
    env.RayHubLoadModule = nil
    env.RayHub = nil
end
env.RayHub = {
	SetFeature = function(name, value)
        SetFeature(name, value)
        for _, refresh in ipairs(refreshers) do pcall(refresh) end
    end,
	GetFeature = GetFeature,
	SetTowerMode = function(mode)
		local tower = env.RayHubContext and env.RayHubContext.Tower
		if tower and tower.setMode then tower.setMode(mode) end
	end,
	SetSelectedTower = function(name)
		local tower = env.RayHubContext and env.RayHubContext.Tower
		if tower and tower.setSelected then tower.setSelected(name) end
	end,
	GetTowerStatus = function() return State.TowerStatus, State.TowerDetail end,
	SetHotkey = function(keyCode) State.Hotkey = keyCode notify() end,
	Unload = Unload,
	Travel = AutumnTravel,
}

SetFeature("AntiAfk", true)
