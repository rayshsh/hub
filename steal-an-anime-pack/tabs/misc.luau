return function(ctx)
	local env = (getgenv and getgenv()) or _G
	local localTest = env.RayHubLocalTest == true
	local loaderUrl = "https://raw.githubusercontent.com/rayshsh/hub/refs/heads/main/hub/steal-an-anime-pack/loader.luau"
	local queued = false
	local teleportService = game:GetService("TeleportService")
	local teleportBusy = false
	local idleConnection

	local function setAntiAfk(enabled)
		if idleConnection then idleConnection:Disconnect(); idleConnection = nil end
		if not enabled then return end
		local ok, vim = pcall(function() return game:GetService("VirtualInputManager") end)
		if not ok or not vim then
			ctx.State.Features.AntiAfk = false
			warn("[RayHub] Anti AFK requires VirtualInputManager.")
			return
		end
		idleConnection = ctx.player.Idled:Connect(function()
			local sent, err = pcall(function()
				vim:SendKeyEvent(true, Enum.KeyCode.Unknown, false, game)
				task.wait()
				vim:SendKeyEvent(false, Enum.KeyCode.Unknown, false, game)
			end)
			if not sent then warn("[RayHub] Anti AFK input failed: " .. tostring(err)) end
		end)
	end

	local function rejoin()
		if teleportBusy or game.JobId == "" then return end
		teleportBusy = true
		local ok, err = pcall(function()
			teleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, ctx.player)
		end)
		if not ok then teleportBusy = false; warn("[RayHub] Rejoin failed: " .. tostring(err)) end
	end

	local function findPublicServer()
		local requestFn = env.request or _G.request
		if type(requestFn) ~= "function" then
			local ok, current = pcall(getfenv, 0)
			if ok and type(current) == "table" then requestFn = current.request end
		end
		if type(requestFn) ~= "function" then error("Request API is unavailable.", 0) end
		local http = game:GetService("HttpService")
		local cursor, candidates = nil, {}
		for _ = 1, 4 do
			local url = ("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=100%s")
				:format(game.PlaceId, cursor and ("&cursor=" .. http:UrlEncode(cursor)) or "")
			local response = requestFn({Url = url, Method = "GET"})
			if type(response) ~= "table" or response.Success ~= true or type(response.Body) ~= "string" then
				error("Server list request failed.", 0)
			end
			local data = http:JSONDecode(response.Body)
			for _, server in ipairs(data.data or {}) do
				if type(server) == "table" and type(server.id) == "string" and server.id ~= game.JobId and type(server.playing) == "number"
					and type(server.maxPlayers) == "number" and server.playing < server.maxPlayers then
					table.insert(candidates, server.id)
				end
			end
			cursor = data.nextPageCursor
			if #candidates > 0 or type(cursor) ~= "string" or cursor == "" then break end
		end
		if #candidates == 0 then error("No other available public server was found.", 0) end
		return candidates[math.random(1, #candidates)]
	end

	local function serverHop()
		if teleportBusy then return end
		teleportBusy = true
		task.spawn(function()
			local found, serverId = pcall(findPublicServer)
			if not found then teleportBusy = false; warn("[RayHub] Server hop failed: " .. tostring(serverId)); return end
			if not ctx.Alive then teleportBusy = false; return end
			local ok, err = pcall(function()
				teleportService:TeleportToPlaceInstance(game.PlaceId, serverId, ctx.player)
			end)
			if not ok then teleportBusy = false; warn("[RayHub] Server hop failed: " .. tostring(err)) end
		end)
	end

	table.insert(ctx.connections, teleportService.TeleportInitFailed:Connect(function(player)
		if player == ctx.player then teleportBusy = false end
	end))
	local reconnectGeneration = 0
	local reconnectAttempts = 0
	local reconnectPending = false

	local function setAutoReconnect(enabled)
		reconnectGeneration += 1
		reconnectAttempts = 0
		reconnectPending = false
	end

	-- Retry a failed rejoin while the client is still in this session.
	table.insert(ctx.connections, teleportService.TeleportInitFailed:Connect(function(player, _, _, placeId, options)
		if not ctx.Alive or not ctx.GetFeature("AutoReconnect") or player ~= ctx.player
			or placeId ~= game.PlaceId or game.JobId == "" or reconnectPending or reconnectAttempts >= 3 then
			return
		end
		local hasTarget, serverId = pcall(function() return options.ServerInstanceId end)
		if not hasTarget or serverId ~= game.JobId then return end
		reconnectAttempts += 1
		reconnectPending = true
		local generation = reconnectGeneration
		task.delay(3 * reconnectAttempts, function()
			if not ctx.Alive or generation ~= reconnectGeneration or not ctx.GetFeature("AutoReconnect") then return end
			reconnectPending = false
			local ok, err = pcall(function()
				teleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, ctx.player)
			end)
			if not ok then warn("[RayHub] Rejoin retry failed: " .. tostring(err)) end
		end)
	end))

	local function setAutoExecute(enabled)
		-- Preserve the preference when the UI is unloaded for a reload.
		if not ctx.Alive then return end
		env.RayHubAutoExecuteEnabled = enabled
		if not enabled then
			local clear = env.clear_teleport_queue
			if type(clear) ~= "function" then clear = _G.clear_teleport_queue end
			if type(clear) ~= "function" then
				local ok, current = pcall(getfenv, 0)
				if ok and type(current) == "table" then clear = current.clear_teleport_queue end
			end
			if type(clear) == "function" then
				local ok, err = pcall(clear)
				if not ok then warn("[RayHub] Could not clear teleport queue: " .. tostring(err)) end
			end
			queued = false
			return
		end
		if queued then return end

		local queue = env.queue_on_teleport
		if type(queue) ~= "function" then queue = _G.queue_on_teleport end
		if type(queue) ~= "function" then
			local ok, current = pcall(getfenv, 0)
			if ok and type(current) == "table" then queue = current.queue_on_teleport end
		end
		if type(queue) ~= "function" then
			env.RayHubAutoExecuteEnabled = false
			ctx.State.Features.AutoExecute = false
			warn("[RayHub] Auto Execute requires queue_on_teleport.")
			ctx.notify()
			return
		end

		local source
		if localTest then
			source = [=[
local runtimeEnv = (getgenv and getgenv()) or _G
if runtimeEnv.RayHubAutoExecuteEnabled ~= false then
    runtimeEnv.RayHubAutoExecuteEnabled = true
    local ok, err = pcall(function()
        local chunk, compileError = loadstring(readfile("ray-hub/test_loader.luau"))
        assert(chunk, compileError)
        chunk()
    end)
    if not ok then warn("[RayHub] Local Auto Execute failed: " .. tostring(err)) end
end
]=]
		else
			source = ([=[
local runtimeEnv = (getgenv and getgenv()) or _G
if runtimeEnv.RayHubAutoExecuteEnabled ~= false then
    runtimeEnv.RayHubAutoExecuteEnabled = true
    local ok, err = pcall(function()
        local source = game:HttpGet(%q)
        local chunk, compileError = loadstring(source)
        assert(chunk, compileError)
        chunk()
    end)
    if not ok then warn("[RayHub] Auto Execute failed: " .. tostring(err)) end
end
]=]):format(loaderUrl)
		end
		local ok, err = pcall(queue, source)
		if not ok then
			env.RayHubAutoExecuteEnabled = false
			ctx.State.Features.AutoExecute = false
			warn("[RayHub] Auto Execute could not queue script: " .. tostring(err))
			ctx.notify()
			return
		end
		queued = true
	end

	ctx.FeatureHandlers.AutoExecute = setAutoExecute
	ctx.FeatureHandlers.AutoReconnect = setAutoReconnect
	ctx.FeatureHandlers.AntiAfk = setAntiAfk
	local tab = ctx.addTab(4, "Miscellaneous")
	local card = ctx.makeCard(tab.left, "session", "Session")
	ctx.makeToggle(card, 1, "Anti AFK", "AntiAfk")
	ctx.makeToggle(card, 2, "Auto Reconnect", "AutoReconnect")
	ctx.makeToggle(card, 3, "Auto Execute", "AutoExecute")
	local row = ctx.create("Frame", {LayoutOrder = 4, Size = UDim2.new(1, 0, 0, 24), BackgroundTransparency = 1, Parent = card})
	local rejoinButton = ctx.makeButton({Position = UDim2.fromScale(0, 0), Size = UDim2.new(0.5, -4, 1, 0), Text = "Rejoin", Parent = row})
	local hopButton = ctx.makeButton({Position = UDim2.new(0.5, 4, 0, 0), Size = UDim2.new(0.5, -4, 1, 0), Text = "Server Hop", Parent = row})
	local modal = ctx.makeModal()
	local function confirm(action, callback)
		if teleportBusy then return end
		modal.Show({title = "Confirm " .. action, message = action == "Rejoin" and "Rejoin this server?" or "Hop to another server?",
			confirmText = action, cancelText = "Cancel", onConfirm = callback})
	end
	rejoinButton.Activated:Connect(function() confirm("Rejoin", rejoin) end)
	hopButton.Activated:Connect(function() confirm("Server Hop", serverHop) end)
	if ctx.State.Features.AutoExecute then setAutoExecute(true) end
end
