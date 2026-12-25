-- Start this game's shared UI and load its tabs.
local env = (getgenv and getgenv()) or _G
if env.RayHubInitializing then
	warn("[RayHub] Initialization already in progress")
	return
end
local initializationToken = {}
env.RayHubInitializing = initializationToken
local startedApp

local function initializeHub()
	if env.RayHub and env.RayHub.Unload then
		pcall(env.RayHub.Unload)
	end

	local baseUrl = "https://raw.githubusercontent.com/rayshsh/hub/refs/heads/main/hub/"
	local fetch = env.RayHubFetch or function(url) return game:HttpGet(url) end
	local function loadModule(path)
		local source = fetch(baseUrl .. path)
		local chunk, err = loadstring(source, "=RayHub/" .. path)
		assert(chunk, err or ("Could not compile " .. path))
		return chunk()
	end

	if not game:IsLoaded() then game.Loaded:Wait() end
	local players = game:GetService("Players")
	local deadline = os.clock() + 60
	while not players.LocalPlayer and os.clock() < deadline do
		task.wait(0.25)
	end
	local player = players.LocalPlayer
	assert(player, "RayHub timed out waiting for the local player")
	local playerGui = player:WaitForChild("PlayerGui", 30)
	assert(playerGui, "RayHub timed out waiting for PlayerGui")
	local UI = loadModule("ui_library.luau")
	local app = UI.new({
		Title = "Steal an Anime Pack",
		ScriptName = "RayHub",
		Parent = playerGui,
		Features = {AutoExecute = env.RayHubAutoExecuteEnabled == true},
	})
	startedApp = app
	local unload = app.Unload
	function app:Unload()
		unload(self)
		if env.RayHub and env.RayHub.App == self then env.RayHub = nil end
	end
	env.RayHub = {App = app, Unload = function() app:Unload() end}
	app.Gui.Enabled = true
	app:SetVisible(true)

	local ok, err = xpcall(function()
		for _, name in ipairs({"shop", "tower", "webhook", "misc", "settings"}) do
			if not app.Context.Alive then return end
			local initialized, tabError = xpcall(function()
				local initialize = loadModule("steal-an-anime-pack/tabs/" .. name .. ".luau")
				assert(type(initialize) == "function", "Invalid tab module: " .. name)
				if env.RayHubLocalTest then print("[RayHub:local] Initializing " .. name) end
				initialize(app.Context)
				if env.RayHubLocalTest then print("[RayHub:local] Initialized " .. name) end
			end, function(message) return debug.traceback(tostring(message), 2) end)
			if not initialized then
				if name == "shop" then error(tabError, 0) end
				warn("[RayHub] Could not initialize " .. name .. ": " .. tostring(tabError))
			elseif name == "shop" then
				app:SelectTab("Shop")
			end
		end
	end, function(err)
		return debug.traceback(tostring(err), 2)
	end)
	if not ok then
		error(err, 0)
	end

	if app.Context.Alive then print("[RayHub] Steal an Anime Pack GUI ready") end
end

local ok, err = xpcall(initializeHub, function(message)
	return debug.traceback(tostring(message), 2)
end)
if not ok and startedApp then
	local cleaned, cleanupError = pcall(function() startedApp:Unload() end)
	if not cleaned then warn("[RayHub] Cleanup failed: " .. tostring(cleanupError)) end
end
if env.RayHubInitializing == initializationToken then env.RayHubInitializing = nil end
if not ok then error(err, 0) end
