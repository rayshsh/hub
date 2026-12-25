return function(ctx)
	local tab = ctx.addTab(3, "Webhook")
	local card = ctx.makeCard(tab.left, nil, "Webhook")
	local featureName = "WebhookEnabled"
	if ctx.State.Features[featureName] == nil then
		ctx.State.Features[featureName] = false
	end

	local webhookUrl = ""
	local busy = false
	local pendingPosts = {}
	local status = ctx.makeLine(card, 4, 11, ctx.THEME.subtext)
	status.Text = "Idle"

	local function setStatus(text)
		if ctx.Alive then status.Text = text end
	end

	local urlInput = ctx.makeInput(card, 2, "Webhook URL", "", "https://discord.com/api/webhooks/...")
	webhookUrl = urlInput.Text
	urlInput:GetPropertyChangedSignal("Text"):Connect(function()
		webhookUrl = urlInput.Text
	end)

	ctx.ConfigAdapters.webhook = {
		get = function()
			return {url = webhookUrl}
		end,
		set = function(data)
			if type(data) == "table" and type(data.url) == "string" then
				webhookUrl = data.url
				urlInput.Text = data.url
			end
		end,
	}

	ctx.makeToggle(card, 1, "Enabled", featureName)

	local function findRequestFunction()
		local env = (getgenv and getgenv()) or _G
		if type(env.request) == "function" then return env.request end
		if type(env.http_request) == "function" then return env.http_request end
		if type(env.syn) == "table" and type(env.syn.request) == "function" then return env.syn.request end
		if type(env.http) == "table" and type(env.http.request) == "function" then return env.http.request end
		return nil
	end

	local function post(content)
		if ctx.GetFeature(featureName) ~= true then
			setStatus("Enable Webhook to send")
			return
		end
		local url = webhookUrl:match("^%s*(.-)%s*$")
		if url == "" then
			setStatus("Enter a Webhook URL")
			return
		end
		if not url:match("^https?://") then
			setStatus("Webhook URL must start with http:// or https://")
			return
		end
		local requestFn = findRequestFunction()
		if not requestFn then
			setStatus("HTTP requests are unavailable")
			return
		end

		table.insert(pendingPosts, {url = url, payload = content})
		if busy then return end
		busy = true
		setStatus("Sending...")
		task.spawn(function()
			while #pendingPosts > 0 do
				local pending = table.remove(pendingPosts, 1)
				local bodyOk, body = pcall(function()
					local payload = pending.payload
					if type(payload) ~= "table" then payload = {content = tostring(payload)} end
					return game:GetService("HttpService"):JSONEncode(payload)
				end)
				local sent, response
				if bodyOk then
					sent, response = pcall(requestFn, {
						Url = pending.url,
						Method = "POST",
						Headers = { ["Content-Type"] = "application/json" },
						Body = body,
					})
				else
					sent, response = false, body
				end
				if not sent then
					setStatus("Failed to send")
					warn("[RayHub] Webhook request failed: " .. tostring(response))
				else
					local code = type(response) == "table" and (response.StatusCode or response.Status) or nil
					if type(response) == "table" and response.Success == false then
						setStatus("Failed: HTTP " .. tostring(code or "error"))
					elseif type(code) == "number" and (code < 200 or code >= 300) then
						setStatus("Failed: HTTP " .. tostring(code))
					else
						setStatus("Sent")
					end
				end
			end
			busy = false
		end)
	end

	ctx.SendWebhookMessage = post

	local testButton = ctx.makeButton({
		LayoutOrder = 3,
		Size = UDim2.new(1, 0, 0, 24),
		Text = "Send Test Post",
		Parent = card,
	})
	testButton.Activated:Connect(function()
		post("RayHub webhook test post.")
	end)

end
