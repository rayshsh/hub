-- Shared RayHub entry point. Register experiences by GameId.
local GAME_LOADERS = {
	[10701622575] = "hub/steal-an-anime-pack/loader.luau",
}

if not game:IsLoaded() then game.Loaded:Wait() end
local gameLoader = GAME_LOADERS[game.GameId]
if not gameLoader then
	warn("RayHub: no game loader registered for GameId " .. tostring(game.GameId))
	return
end

local BASE_URL = "https://raw.githubusercontent.com/rayshsh/hub/refs/heads/main/"
local env = (getgenv and getgenv()) or _G
local fetch = env.RayHubFetch or function(url) return game:HttpGet(url) end
local url = BASE_URL .. gameLoader
local ok, source = pcall(function()
	return fetch(url)
end)
if not ok or type(source) ~= "string" or source == "" then
	error("RayHub: could not fetch game loader " .. url .. ": " .. tostring(source), 0)
end

local chunk, compileError = loadstring(source, "=RayHub/" .. gameLoader)
if not chunk then
	error("RayHub: game loader compile failed: " .. tostring(compileError), 0)
end
chunk()
