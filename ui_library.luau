-- Reusable RayHub-style UI shell and control builders.
-- Call UI.new(options), then pass app.Context to existing tab modules.
local UI = {}

local DEFAULT_THEME = {
	bg = Color3.fromRGB(18, 19, 22),
	card = Color3.fromRGB(26, 27, 31),
	field = Color3.fromRGB(35, 36, 41),
	popup = Color3.fromRGB(40, 41, 47),
	stroke = Color3.fromRGB(46, 47, 54),
	text = Color3.fromRGB(240, 241, 245),
	body = Color3.fromRGB(196, 198, 208),
	subtext = Color3.fromRGB(128, 130, 142),
	accent = Color3.fromRGB(255, 132, 44),
	accentDim = Color3.fromRGB(62, 38, 26),
	off = Color3.fromRGB(62, 63, 71),
	knobOn = Color3.fromRGB(20, 20, 22),
	knobOff = Color3.fromRGB(150, 152, 162),
}

local function create(class, props, children)
	local object = Instance.new(class)
	if class == "TextButton" then
		object.AutomaticSize = Enum.AutomaticSize.None
		object.Style = Enum.ButtonStyle.Custom
		object.AutoButtonColor = false
		object.TextScaled = false
	end
	for key, value in pairs(props or {}) do
		if key ~= "Parent" then object[key] = value end
	end
	for _, child in ipairs(children or {}) do child.Parent = object end
	if props and props.Parent then object.Parent = props.Parent end
	return object
end
local function corner(radius) return create("UICorner", {CornerRadius = UDim.new(0, radius or 6)}) end
local function pill() return create("UICorner", {CornerRadius = UDim.new(1, 0)}) end
local function stroke(color, thickness)
	return create("UIStroke", {Color = color, Thickness = thickness or 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border})
end
local function pad(left, top, right, bottom)
	return create("UIPadding", {
		PaddingLeft = UDim.new(0, left), PaddingTop = UDim.new(0, top),
		PaddingRight = UDim.new(0, right), PaddingBottom = UDim.new(0, bottom),
	})
end
local function vlist(gap)
	return create("UIListLayout", {Padding = UDim.new(0, gap or 8), SortOrder = Enum.SortOrder.LayoutOrder})
end

-- Feature state and notification dispatch are independent of the window.
local function createStateController(options, State, FeatureHandlers, refreshers, listeners)
	local configDirtyHandler
	local function markConfigDirty(name)
		if configDirtyHandler then pcall(configDirtyHandler, name) end
	end
	local function notify(...)
		for _, refresh in ipairs(refreshers) do pcall(refresh) end
		for _, callback in ipairs(listeners) do pcall(callback) end
		if options.onNotify then pcall(options.onNotify, ...) end
	end
	local function onChange(callback) table.insert(listeners, callback) end
	local function SetFeature(name, value)
		if State.Features[name] == nil then return false end
		value = value == true
		if State.Features[name] == value then return true end
		State.Features[name] = value
		local handler = FeatureHandlers[name]
		if handler then pcall(handler, value) end
		notify()
		markConfigDirty(name)
		return true
	end
	local function GetFeature(name) return State.Features[name] end

	return {
		markConfigDirty = markConfigDirty, notify = notify, onChange = onChange,
		SetFeature = SetFeature, GetFeature = GetFeature,
		SetConfigDirtyHandler = function(callback) configDirtyHandler = callback end,
	}
end

-- Buttons expose the original TextButton interface while rendering on a stable surface.
local function createButtonBuilder(theme, connections)
	local buttonCaptions = setmetatable({}, {__mode = "k"})
	local buttonVisuals = setmetatable({}, {__mode = "k"})
	local function bindHoverShade(button, surface)
		local baseColor
		button.MouseEnter:Connect(function()
			baseColor = surface.BackgroundColor3
			surface.BackgroundColor3 = baseColor:Lerp(Color3.new(1, 1, 1), 0.12)
		end)
		button.MouseLeave:Connect(function()
			if baseColor then
				surface.BackgroundColor3 = baseColor
				baseColor = nil
			end
		end)
	end
	local function makeButton(props, children, decorated, animate)
		local buttonProps = {
			BackgroundColor3 = theme.field, AutoButtonColor = false,
			TextColor3 = theme.text, Font = Enum.Font.GothamMedium, TextSize = 12,
		}
		for key, value in pairs(props or {}) do buttonProps[key] = value end
		local size = buttonProps.Size
		if typeof(size) == "UDim2" and size.Y.Scale == 0 and size.Y.Offset > 24 then
			buttonProps.Size = UDim2.new(size.X.Scale, size.X.Offset, 0, 24)
		end
		if decorated ~= false and buttonProps.BackgroundTransparency ~= 1 then
			-- Keep the layout and visible surface independent of the input button.
			local surface = create("Frame", {
				Name = "ButtonSurface", Size = buttonProps.Size or UDim2.fromOffset(100, 100),
				Position = buttonProps.Position or UDim2.new(), AnchorPoint = buttonProps.AnchorPoint or Vector2.zero,
				LayoutOrder = buttonProps.LayoutOrder or 0, ZIndex = buttonProps.ZIndex or 1,
				Visible = buttonProps.Visible ~= false, BackgroundTransparency = 1, BorderSizePixel = 0,
				Parent = buttonProps.Parent,
			})
			-- Keep the visual centered within the layout surface.
			local visual = create("Frame", {
				Name = "ButtonVisual", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
				Size = UDim2.fromScale(1, 1), BackgroundColor3 = buttonProps.BackgroundColor3,
				BackgroundTransparency = buttonProps.BackgroundTransparency or 0, BorderSizePixel = 0,
				ZIndex = surface.ZIndex, Parent = surface,
			}, {corner(8)})
			local caption = create("TextLabel", {
				Size = UDim2.new(1, 0, 1, -2), Position = UDim2.fromOffset(0, 1),
				BackgroundTransparency = 1, Text = buttonProps.Text or "", Font = buttonProps.Font,
				TextSize = buttonProps.TextSize, TextColor3 = buttonProps.TextColor3,
				TextXAlignment = buttonProps.TextXAlignment or Enum.TextXAlignment.Center,
				TextYAlignment = buttonProps.TextYAlignment or Enum.TextYAlignment.Center,
				TextTransparency = buttonProps.TextTransparency or 0, TextTruncate = buttonProps.TextTruncate or Enum.TextTruncate.None,
				ZIndex = surface.ZIndex, Parent = visual,
			})
			buttonProps.Parent, buttonProps.Position, buttonProps.AnchorPoint = surface, UDim2.new(), Vector2.zero
			buttonProps.Size, buttonProps.BackgroundTransparency, buttonProps.TextTransparency = UDim2.fromScale(1, 1), 1, 1
			buttonProps.Visible, buttonProps.ZIndex, buttonProps.BorderSizePixel = true, surface.ZIndex + 1, 0
			local button = create("TextButton", buttonProps)
			buttonCaptions[button] = caption
			buttonVisuals[button] = visual
			bindHoverShade(button, visual)
			for _, property in ipairs({"Text", "Font", "TextSize", "TextColor3", "TextXAlignment", "TextYAlignment", "TextTruncate"}) do
				button:GetPropertyChangedSignal(property):Connect(function() caption[property] = button[property] end)
			end
			for _, child in ipairs(children or {}) do child.Parent = button end
			return button
		end
		local buttonChildren = {}
		if decorated ~= false then
			table.insert(buttonChildren, corner(8))
			table.insert(buttonChildren, pad(0, 1, 0, 1))
		end
		for _, child in ipairs(children or {}) do table.insert(buttonChildren, child) end
		local button = create("TextButton", buttonProps, buttonChildren)
		if buttonProps.BackgroundTransparency ~= 1 then bindHoverShade(button, button) end
		return button
	end

	return makeButton, buttonCaptions, buttonVisuals
end

-- Modal overlays own their input handling and share the button builder.
local function createModalBuilder(deps)
	local create, theme, gui, makeButton = deps.create, deps.theme, deps.gui, deps.makeButton
	local corner, stroke, pad, vlist, modalList = deps.corner, deps.stroke, deps.pad, deps.vlist, deps.modalList
	local function makeModal()
		local overlay = create("Frame", {
			Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(0, 0, 0),
			BackgroundTransparency = 0.4, BorderSizePixel = 0, Active = true, Visible = false, ZIndex = 200, Parent = gui,
		})
		local panel = create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.new(0.8, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundColor3 = theme.card, BorderSizePixel = 0,
			ZIndex = 201, Parent = overlay,
		}, {corner(12), stroke(theme.stroke), pad(12, 10, 12, 10), vlist(6)})
		create("UISizeConstraint", {MinSize = Vector2.new(260, 0), MaxSize = Vector2.new(360, 10000), Parent = panel})
		local title = create("TextLabel", {
			LayoutOrder = 1, Size = UDim2.new(1, 0, 0, 22), BackgroundTransparency = 1,
			Text = "Confirm", Font = Enum.Font.GothamBold, TextSize = 15, TextColor3 = theme.text,
			TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 202, Parent = panel,
		})
		local message = create("TextLabel", {
			LayoutOrder = 2, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1,
			Text = "Are you sure?", Font = Enum.Font.Gotham, TextSize = 12,
			TextColor3 = theme.body, TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left,
			TextYAlignment = Enum.TextYAlignment.Top, ZIndex = 202, Parent = panel,
		})
		local row = create("Frame", {LayoutOrder = 3, Size = UDim2.new(1, 0, 0, 24), BackgroundTransparency = 1, ZIndex = 202, Parent = panel})
		local confirm = makeButton({Position = UDim2.new(0, 0, 0, 0), Size = UDim2.new(0.5, -3, 1, 0), Text = "Confirm", ZIndex = 203, Parent = row})
		local cancel = makeButton({Position = UDim2.new(0.5, 3, 0, 0), Size = UDim2.new(0.5, -3, 1, 0), Text = "Cancel", ZIndex = 203, Parent = row})
		local onConfirm, onCancel
		local modal = {}
		function modal.Hide() overlay.Visible = false; onConfirm, onCancel = nil, nil end
		function modal.IsVisible() return overlay.Visible end
		function modal.Show(data)
			data = data or {}
			title.Text, message.Text = data.title or "Confirm", data.message or "Are you sure?"
			confirm.Text, cancel.Text = data.confirmText or "Confirm", data.cancelText or "Cancel"
			onConfirm, onCancel = data.onConfirm, data.onCancel
			overlay.Visible = true
		end
		confirm.Activated:Connect(function() local cb = onConfirm; modal.Hide(); if cb then cb() end end)
		cancel.Activated:Connect(function() local cb = onCancel; modal.Hide(); if cb then cb() end end)
		overlay.InputBegan:Connect(function(input)
			if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then return end
			local point, pos, size = input.Position, panel.AbsolutePosition, panel.AbsoluteSize
			if point.X >= pos.X and point.X < pos.X + size.X and point.Y >= pos.Y and point.Y < pos.Y + size.Y then return end
			local cb = onCancel; modal.Hide(); if cb then cb() end
		end)
		table.insert(modalList, modal)
		return modal
	end

	return makeModal
end

-- Each control builder owns its visuals and behavior. Dependencies are scoped per UI instance.
-- Lucide sprite coordinates from latte-soft/lucide-roblox (see LUCIDE-LICENSE.md).
local CARD_ICONS = {
	folder = {16898613353, 404, 967},
	shop = {16898613777, 869, 257},
	dungeon = {16898613777, 967, 759},
	raid = {16898613777, 869, 0},
	webhook = {16898612819, 820, 257},
	misc = {16898613777, 820, 355},
	session = {16898613613, 404, 820},
	menu = {16898613613, 49, 820},
	settings = {16898613777, 771, 257},
	castle = {16898612819, 453, 869},
	wrench = {16898613869, 820, 906},
}

local function drawCardIcon(tile, name, theme)
	local icon = CARD_ICONS[name]
	if not icon then return false end
	return create("ImageLabel", {
		AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(16, 16), BackgroundTransparency = 1,
		Image = "rbxassetid://" .. tostring(icon[1]), ImageRectSize = Vector2.new(48, 48),
		ImageRectOffset = Vector2.new(icon[2], icon[3]), ImageColor3 = theme.accent,
		Parent = tile,
	})
end

local TAB_ICONS = {
	Shop = "shop", Tower = "castle", Webhook = "webhook",
	Miscellaneous = "wrench", Settings = "settings",
}

local function createCardBuilder(deps)
	local create, theme = deps.create, deps.theme
	local corner, pad, vlist, stroke = deps.corner, deps.pad, deps.vlist, deps.stroke
	local makeButton, closeDropdowns = deps.makeButton, deps.closeDropdowns
	local tweenService = game:GetService("TweenService")
	local collapseTweenInfo = TweenInfo.new(0.22, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	local function makeCard(parent, buildIcon, title, order)
		local card = create("Frame", {
			LayoutOrder = order or 1, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundColor3 = theme.card, BorderSizePixel = 0, Parent = parent,
		}, {corner(10), pad(10, 8, 10, 10), vlist(8)})
		local header = create("Frame", {
			LayoutOrder = 1, Size = UDim2.new(1, 0, 0, 26),
			BackgroundTransparency = 1, BorderSizePixel = 0, Parent = card,
		})
		local tile = create("Frame", {Size = UDim2.fromOffset(26, 26), BackgroundColor3 = theme.accentDim, BorderSizePixel = 0, Parent = header}, {corner(8)})
		if type(buildIcon) == "function" then
			buildIcon(tile)
		elseif type(buildIcon) == "string" then
			drawCardIcon(tile, buildIcon, theme)
		end
		create("TextLabel", {Size = UDim2.new(1, -62, 1, 0), Position = UDim2.fromOffset(36, 0), BackgroundTransparency = 1, Text = title, Font = Enum.Font.GothamBold, TextSize = 13, TextColor3 = theme.text, TextXAlignment = Enum.TextXAlignment.Left, Parent = header})
		local arrow = create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(1, -10, 0.5, 0),
			Size = UDim2.fromOffset(10, 6), BackgroundTransparency = 1, BorderSizePixel = 0,
			Rotation = 180, Parent = header,
		})
		for row = 0, 4 do
			create("Frame", {
				AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, row + 0.5),
				Size = UDim2.fromOffset(10 - row * 2, 1), BackgroundColor3 = theme.subtext,
				BorderSizePixel = 0, Parent = arrow,
			})
		end
		local clip = create("Frame", {
			LayoutOrder = 2, Size = UDim2.new(1, 0, 0, 0), BackgroundTransparency = 1,
			ClipsDescendants = true, Parent = card,
		})
		local body = create("Frame", {
			Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1, Parent = clip,
		}, {vlist(4)})
		local open, heightTween, arrowTween = true, nil, nil
		local function fitBody()
			if open and not heightTween then
				clip.Size = UDim2.new(1, 0, 0, math.ceil(body.AbsoluteSize.Y))
			end
		end
		body:GetPropertyChangedSignal("AbsoluteSize"):Connect(fitBody)
		task.defer(fitBody)
		local headerButton = create("TextButton", {
			Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Text = "",
			AutoButtonColor = false, BorderSizePixel = 0, Parent = header,
		})
		headerButton.Activated:Connect(function()
			closeDropdowns()
			open = not open
			if heightTween then heightTween:Cancel() end
			if arrowTween then arrowTween:Cancel() end
			clip.Visible = true
			local tween = tweenService:Create(clip, collapseTweenInfo, {
				Size = UDim2.new(1, 0, 0, open and math.ceil(body.AbsoluteSize.Y) or 0),
			})
			heightTween = tween
			tween.Completed:Once(function(state)
				if heightTween ~= tween or state ~= Enum.PlaybackState.Completed then return end
				heightTween = nil
				clip.Visible = open
				fitBody()
			end)
			arrowTween = tweenService:Create(arrow, collapseTweenInfo, {Rotation = open and 180 or -90})
			tween:Play()
			arrowTween:Play()
		end)
		return body
	end
	return makeCard
end

local function createDividerBuilder(theme)
	local textService = game:GetService("TextService")
	return function(parent, order, text)
		local divider = create("Frame", {
			LayoutOrder = order, Size = UDim2.new(1, 0, 0, 18),
			BackgroundTransparency = 1, Parent = parent,
		})
		local width = math.ceil(textService:GetTextSize(text, 11, Enum.Font.GothamMedium, Vector2.new(10000, 18)).X)
		create("TextLabel", {
			AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.fromOffset(width + 4, 18), BackgroundTransparency = 1,
			Text = text, Font = Enum.Font.GothamMedium, TextSize = 11, TextColor3 = theme.subtext, Parent = divider,
		})
		for _, side in ipairs({0, 1}) do
			create("Frame", {
				AnchorPoint = Vector2.new(side, 0.5), Position = UDim2.new(side, 0, 0.5, 0),
				Size = UDim2.new(0.5, -(width / 2 + 8), 0, 1),
				BackgroundColor3 = theme.stroke, BorderSizePixel = 0, Parent = divider,
			})
		end
		return divider
	end
end

local function createLineBuilder(deps)
	local create, theme = deps.create, deps.theme
	local function makeLine(parent, order, size, color, font)
		return create("TextLabel", {LayoutOrder = order, Size = UDim2.new(1, 0, 0, size + 4), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, Text = "", Font = font or Enum.Font.Gotham, TextSize = size, TextColor3 = color or theme.body, TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top, Parent = parent})
	end
	return makeLine
end

local function createInputBuilder(deps)
	local create, theme, corner, pad = deps.create, deps.theme, deps.corner, deps.pad
	local markConfigDirty = deps.markConfigDirty
	local function makeInput(parent, order, labelText, initialText, placeholder)
		local row = create("Frame", {LayoutOrder = order, Size = UDim2.new(1, 0, 0, 30), BackgroundTransparency = 1, Parent = parent})
		create("TextLabel", {Size = UDim2.new(0, 140, 1, 0), BackgroundTransparency = 1, Text = labelText, Font = Enum.Font.GothamMedium, TextSize = 12, TextColor3 = theme.text, TextXAlignment = Enum.TextXAlignment.Left, Parent = row})
		local input = create("TextBox", {Position = UDim2.new(0, 150, 0, 0), Size = UDim2.new(1, -150, 1, 0), BackgroundColor3 = theme.field, BorderSizePixel = 0, ClipsDescendants = true, Text = initialText or "", PlaceholderText = placeholder or "", PlaceholderColor3 = theme.subtext, TextColor3 = theme.text, Font = Enum.Font.GothamMedium, TextSize = 12, ClearTextOnFocus = false, Parent = row}, {corner(8), pad(8, 0, 8, 0)})
		input.TextXAlignment = Enum.TextXAlignment.Left
		input.FocusLost:Connect(function() markConfigDirty() end)
		return input
	end
	return makeInput
end

local function createBooleanBuilder(deps, checkbox)
	local create, theme, pill, corner = deps.create, deps.theme, deps.pill, deps.corner
	local makeButton, SetFeature, GetFeature = deps.makeButton, deps.SetFeature, deps.GetFeature
	local refreshers = deps.refreshers
	local tweenService = game:GetService("TweenService")
	local tweenInfo = TweenInfo.new(0.1, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	local function makeToggle(parent, order, labelText, featureName)
		local row = create("Frame", {LayoutOrder = order, Size = UDim2.new(1, 0, 0, 22), AutomaticSize = Enum.AutomaticSize.None, BackgroundTransparency = 1, BorderSizePixel = 0, Parent = parent})
		create("TextLabel", {Size = UDim2.new(1, -46, 1, 0), BackgroundTransparency = 1, Text = labelText, Font = Enum.Font.GothamMedium, TextSize = 13, TextColor3 = theme.text, TextTruncate = Enum.TextTruncate.AtEnd, TextXAlignment = Enum.TextXAlignment.Left, Parent = row})
		local track = create("Frame", {Size = UDim2.fromOffset(checkbox and 20 or 36, 20), AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.fromScale(1, 0.5), BackgroundColor3 = theme.off, BorderSizePixel = 0, Parent = row}, {checkbox and corner(5) or pill()})
		local knob
		if checkbox then
			knob = create("TextLabel", {Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Text = "✓", Font = Enum.Font.GothamBold, TextSize = 14, TextColor3 = theme.knobOn, Visible = false, Parent = track})
		else
			knob = create("Frame", {Size = UDim2.fromOffset(14, 14), Position = UDim2.fromOffset(3, 3), BackgroundColor3 = theme.knobOff, BorderSizePixel = 0, Parent = track}, {pill()})
		end
		local hitArea = makeButton({Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Text = "", AutoButtonColor = false, Parent = row}, nil, false)
		hitArea.Activated:Connect(function() SetFeature(featureName, not GetFeature(featureName)) end)
		local last, trackTween, knobTween
		table.insert(refreshers, function()
			local enabled = GetFeature(featureName) == true
			if enabled == last then return end
			local animate = last ~= nil
			last = enabled
			if trackTween then trackTween:Cancel() end
			if knobTween then knobTween:Cancel() end
			local trackGoal = {BackgroundColor3 = enabled and theme.accent or theme.off}
			local knobGoal
			if checkbox then
				knob.Visible = true
				knobGoal = {TextTransparency = enabled and 0 or 1}
			else
				knobGoal = {
					Position = enabled and UDim2.fromOffset(19, 3) or UDim2.fromOffset(3, 3),
					BackgroundColor3 = enabled and theme.knobOn or theme.knobOff,
				}
			end
			if animate then
				trackTween = tweenService:Create(track, tweenInfo, trackGoal)
				knobTween = tweenService:Create(knob, tweenInfo, knobGoal)
				trackTween:Play()
				knobTween:Play()
			else
				for property, value in pairs(trackGoal) do track[property] = value end
				for property, value in pairs(knobGoal) do knob[property] = value end
			end
		end)
	end
	return makeToggle
end

local function createDropdownBuilder(deps)
	local create, theme, corner, stroke = deps.create, deps.theme, deps.corner, deps.stroke
	local tweenService = game:GetService("TweenService")
	local tweenInfo = TweenInfo.new(0.1, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	local pad, vlist = deps.pad, deps.vlist
	local makeButton, buttonCaptions = deps.makeButton, deps.buttonCaptions
	local gui, catcher, popupState = deps.gui, deps.catcher, deps.popupState
	local closeDropdowns, markConfigDirty = deps.closeDropdowns, deps.markConfigDirty
	local function makeDropdown(parent, order, config)
		config = config or {}
		local multi, searchable = config.multi == true, config.searchable == true
		local actionButtons = multi and config.actions ~= false
		local selectAllButton, clearButton
		local wrap = create("Frame", {LayoutOrder = order, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, Parent = parent}, {vlist(4)})
		local label = create("TextLabel", {LayoutOrder = 1, Size = UDim2.new(1, 0, 0, 16), BackgroundTransparency = 1, Text = config.label or "", Font = Enum.Font.GothamMedium, TextSize = 12, TextColor3 = theme.text, TextXAlignment = Enum.TextXAlignment.Left, Visible = config.label ~= nil, Parent = wrap})
		local trigger = makeButton({LayoutOrder = 2, Size = UDim2.new(1, 0, 0, 30), BackgroundColor3 = theme.field, Text = config.placeholder or "None", TextXAlignment = Enum.TextXAlignment.Left, Parent = wrap}, nil, true, false)
		local triggerPadding = 12
		local triggerCaption = buttonCaptions[trigger]
		triggerCaption.Position = UDim2.fromOffset(triggerPadding, 1)
		triggerCaption.Size = UDim2.new(1, -2 * triggerPadding, 1, -2)
		local popup = create("CanvasGroup", {Visible = false, GroupTransparency = 1, ZIndex = 20, ClipsDescendants = true, BackgroundColor3 = theme.popup, BorderSizePixel = 0, Parent = gui}, {corner(8)})
		local popupFade
		local searchBox, actionsHeight = nil, 0
		if searchable then
			searchBox = create("TextBox", {Position = UDim2.fromOffset(6, 6), Size = UDim2.new(1, -12, 0, 24), BackgroundColor3 = theme.field, BorderSizePixel = 0, Text = "", PlaceholderText = "Search...", PlaceholderColor3 = theme.subtext, TextColor3 = theme.text, Font = Enum.Font.GothamMedium, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Left, ClearTextOnFocus = false, ZIndex = 21, Parent = popup}, {corner(6), pad(8, 0, 8, 0)})
			actionsHeight = 34
		end
		local listTop = actionsHeight
		if actionButtons then
			selectAllButton = makeButton({Position = UDim2.new(0, 6, 0, listTop), Size = UDim2.new(0.5, -9, 0, 22), Text = "Select All", TextSize = 11, ZIndex = 21, Parent = popup})
			clearButton = makeButton({Position = UDim2.new(0.5, 3, 0, listTop), Size = UDim2.new(0.5, -9, 0, 22), Text = "Clear All", TextSize = 11, ZIndex = 21, Parent = popup})
			listTop += 28
		end
		local list = create("ScrollingFrame", {Position = UDim2.fromOffset(0, listTop), Size = UDim2.new(1, 0, 1, -listTop), BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3, ScrollingDirection = Enum.ScrollingDirection.Y, AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(), ZIndex = 21, Parent = popup}, {vlist(0)})
		local emptyLabel = create("TextLabel", {LayoutOrder = 0, Size = UDim2.new(1, 0, 0, 26), BackgroundTransparency = 1, Text = config.emptyText or "No options", Font = Enum.Font.Gotham, TextSize = 12, TextColor3 = theme.subtext, ZIndex = 22, Parent = list})
		local dd = {options = {}, byKey = {}, selected = {}, value = nil, isOpen = false}
		local optionWidth
		local textService = game:GetService("TextService")
		local function optionHeight(text, width)
			local bounds = textService:GetTextSize(text, 12, Enum.Font.GothamMedium, Vector2.new(math.max(1, width - 24), 10000))
			return math.max(1, math.ceil(bounds.Y)) + 12
		end
		local function fitLabels(labels)
			local full = table.concat(labels, ", ")
			local width = wrap.AbsoluteSize.X - 2 * triggerPadding
			if width <= 0 then return full end
			local function fits(text)
				return textService:GetTextSize(text, trigger.TextSize, trigger.Font, Vector2.new(100000, 1000)).X <= width
			end
			if fits(full) then return full end
			local prefix = ""
			for _, labelText in ipairs(labels) do
				local candidate = prefix == "" and labelText or (prefix .. ", " .. labelText)
				if not fits(candidate .. "...") then break end
				prefix = candidate
			end
			if prefix ~= "" then return prefix .. "..." end
			-- Even the first name can be wider than the control.
			local shortened = ""
			for _, codepoint in utf8.codes(labels[1] or "") do
				local candidate = shortened .. utf8.char(codepoint)
				if not fits(candidate .. "...") then break end
				shortened = candidate
			end
			return fits(shortened .. "...") and (shortened .. "...") or ""
		end
		local function updateTrigger()
			if multi then
				local labels = {}
				for _, option in ipairs(dd.options) do if dd.selected[option.key] then table.insert(labels, option.label) end end
				trigger.Text = #labels > 0 and fitLabels(labels) or config.placeholder or "None"
			else
				local option = dd.byKey[dd.value]
				trigger.Text = option and fitLabels({option.label}) or config.placeholder or "None"
			end
		end
		trigger:GetPropertyChangedSignal("AbsoluteSize"):Connect(updateTrigger)
		local function paint()
			for _, item in ipairs(dd.items or {}) do
				local active = multi and dd.selected[item.option.key] or (not multi and dd.value == item.option.key)
				item.caption.TextColor3 = active and theme.accent or theme.text
			end
			updateTrigger()
		end
		local function matches(item, filter)
			item.button.Visible = filter == "" or string.find(string.lower(item.option.label), filter, 1, true) ~= nil
		end
		local function filterItems()
			local filter = searchBox and string.lower(searchBox.Text) or ""
			local visible = 0
			for _, item in ipairs(dd.items or {}) do
				matches(item, filter)
				if item.button.Visible then visible += 1 end
			end
			emptyLabel.Visible = visible == 0
			emptyLabel.Text = #dd.options == 0 and (config.emptyText or "No options") or "No matches"
		end
		local function choose(option)
			if multi then
				if dd.selected[option.key] then
					dd.selected[option.key] = nil
				else
					dd.selected[option.key] = true
				end
				if config.onSelect then config.onSelect(option.key, dd.selected[option.key] == true) end
			else
				dd.value = option.key
				if config.onSelect then config.onSelect(option.key, true) end
				dd.Close()
			end
			markConfigDirty()
			paint()
			if config.onChange then config.onChange(multi and dd.selected or dd.value) end
		end
		local function positionPopup()
			local origin, viewport = gui.AbsolutePosition, gui.AbsoluteSize
			local anchor = trigger.AbsolutePosition - origin
			local width = math.round(wrap.AbsoluteSize.X)
			if width <= 0 then return false end
			local below = viewport.Y - 8 - (anchor.Y + trigger.AbsoluteSize.Y + 4)
			local above = anchor.Y - 4 - 8
			local contentHeight = 0
			for _, item in ipairs(dd.items or {}) do
				local height = optionHeight(item.option.label, width)
				item.button.Size = UDim2.fromOffset(width, height)
				contentHeight = contentHeight + height
			end
			if contentHeight == 0 then contentHeight = 26 end
			local desired = listTop + math.min(contentHeight, config.maxHeight or 130)
			local useBelow = below >= desired or (above < desired and below >= above)
			local available = useBelow and below or above
			local height = math.min(desired, available)
			if height < listTop + math.min(contentHeight, 12) then return false end
			local y = useBelow and (anchor.Y + trigger.AbsoluteSize.Y + 4) or (anchor.Y - height - 4)
			local x = math.clamp(anchor.X, 0, math.max(0, viewport.X - width))
			popup.Position, popup.Size = UDim2.fromOffset(x, y), UDim2.fromOffset(width, height)
			list.Size = UDim2.fromOffset(width, height - listTop)
			emptyLabel.Size = UDim2.fromOffset(width, 26)
			optionWidth = width
			return true
		end
		function dd.Open()
			closeDropdowns()
			if not positionPopup() then return end
			if popupFade then popupFade:Cancel() end
			popupState.current, dd.isOpen, popup.Visible = dd, true, true
			catcher.Visible = true
			popupFade = tweenService:Create(popup, tweenInfo, {GroupTransparency = 0})
			popupFade:Play()
			filterItems()
		end
		function dd.Close()
			dd.isOpen = false
			if popupState.current == dd then popupState.current = nil; catcher.Visible = false end
			if popupFade then popupFade:Cancel() end
			popupFade = tweenService:Create(popup, tweenInfo, {GroupTransparency = 1})
			popupFade.Completed:Once(function(state)
				if state == Enum.PlaybackState.Completed and not dd.isOpen then popup.Visible = false end
			end)
			popupFade:Play()
		end
		function dd.SetOptions(optionsList)
			local wasOpen = dd.isOpen
			for _, item in ipairs(dd.items or {}) do item.button:Destroy() end
			dd.items, dd.options, dd.byKey = {}, {}, {}
			for index, raw in ipairs(optionsList or {}) do
				local option = type(raw) == "table" and {key = raw.key or raw.label, label = tostring(raw.label or raw.key), color = raw.color} or {key = raw, label = tostring(raw)}
				table.insert(dd.options, option); dd.byKey[option.key] = option
				-- Keep padding on the caption so it cannot affect the scrolling canvas width.
				local width = optionWidth or math.max(1, math.round(wrap.AbsoluteSize.X))
				local button = create("Frame", {
					LayoutOrder = index, Size = UDim2.fromOffset(width, optionHeight(option.label, width)),
					BackgroundColor3 = theme.text, BackgroundTransparency = 1, BorderSizePixel = 0, ZIndex = 22, Parent = list,
				})
				local caption = create("TextLabel", {
					Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -24, 1, 0), BackgroundTransparency = 1,
					BorderSizePixel = 0, Text = option.label, Font = Enum.Font.GothamMedium, TextColor3 = theme.text,
					TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Center,
					TextWrapped = true, TextSize = 12, ZIndex = 22, Parent = button,
				})
				local item = {option = option, button = button, caption = caption}
				table.insert(dd.items, item)
				local hitTarget = create("TextButton", {
					Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0,
					Text = "", AutoButtonColor = false, ZIndex = 23, Parent = button,
				})
				local hoverTween
				local function setHover(hovered)
					if hoverTween then hoverTween:Cancel() end
					hoverTween = tweenService:Create(button, tweenInfo, {BackgroundTransparency = hovered and 0.92 or 1})
					hoverTween:Play()
				end
				hitTarget.MouseEnter:Connect(function() setHover(true) end)
				hitTarget.MouseLeave:Connect(function() setHover(false) end)
				hitTarget.Activated:Connect(function() choose(option) end)
			end
			if not multi and dd.value ~= nil and not dd.byKey[dd.value] then dd.value = nil end
			if multi then for key in pairs(dd.selected) do if not dd.byKey[key] then dd.selected[key] = nil end end end
			emptyLabel.Visible = #dd.options == 0
			paint(); filterItems()
			if wasOpen then dd.Open() end
		end
		function dd.SetValue(value) dd.value = value; paint() end
		function dd.GetValue() return dd.value end
		function dd.SetSelected(values)
			table.clear(dd.selected)
			for key, value in pairs(values or {}) do
				if type(key) == "number" then dd.selected[value] = true elseif value then dd.selected[key] = true end
			end
			paint()
		end
		function dd.GetSelected() local result = {}; for key in pairs(dd.selected) do result[key] = true end; return result end
		function dd.SetLabel(value) label.Text = value or ""; label.Visible = value ~= nil end
		function dd.SetPlaceholder(value) config.placeholder = value or "None"; updateTrigger() end
		function dd.SetDimmed(value) buttonCaptions[trigger].TextTransparency = value and 0.45 or 0 end
		if searchBox then searchBox:GetPropertyChangedSignal("Text"):Connect(filterItems) end
		trigger:GetPropertyChangedSignal("AbsolutePosition"):Connect(function()
			if dd.isOpen then positionPopup() end
		end)
		wrap:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
			if dd.isOpen then positionPopup() end
		end)
		trigger.Activated:Connect(function(input)
			if popupState.dismissedInput == input then
				popupState.dismissedInput = nil
				return
			end
			if dd.isOpen then closeDropdowns() else dd.Open() end
		end)
		if actionButtons then
			selectAllButton.Activated:Connect(function()
				local changed = false
				for _, item in ipairs(dd.items) do
					local key = item.option.key
					if item.button.Visible and not dd.selected[key] then
						dd.selected[key] = true
						changed = true
						if config.onSelect then config.onSelect(key, true) end
					end
				end
				if changed then
					paint(); if config.onChange then config.onChange(dd.selected) end; markConfigDirty()
				end
			end)
			clearButton.Activated:Connect(function()
				local changed = false
				for _, item in ipairs(dd.items) do
					local key = item.option.key
					if item.button.Visible and dd.selected[key] then
						dd.selected[key] = nil
						changed = true
						if config.onSelect then config.onSelect(key, false) end
					end
				end
				if changed then
					paint(); if config.onChange then config.onChange(dd.selected) end; markConfigDirty()
				end
			end)
		end
		return dd
	end

	return makeDropdown
end

-- Slider: makeSlider(parent, order, {label, min, max, step, value, onChange, format}).
-- Values are owned by the caller. SetValue is silent unless emit is true.
local function createSliderBuilder(deps)
	local create, theme = deps.create, deps.theme
	local makeButton, markConfigDirty = deps.makeButton, deps.markConfigDirty
	return function(parent, order, config)
		config = config or {}
		local minimum, maximum = config.min or 0, config.max or 100
		local step = config.step or 1
		assert(maximum > minimum and step > 0, "Slider requires max > min and step > 0")
		local row = create("Frame", {LayoutOrder = order, Size = UDim2.new(1, 0, 0, 42), BackgroundTransparency = 1, BorderSizePixel = 0, Parent = parent})
		local label = create("TextLabel", {Size = UDim2.new(1, -60, 0, 18), BackgroundTransparency = 1, Text = config.label or "", Font = Enum.Font.GothamMedium, TextSize = 12, TextColor3 = theme.text, TextXAlignment = Enum.TextXAlignment.Left, Parent = row})
		local valueLabel = create("TextLabel", {Position = UDim2.new(1, -60, 0, 0), Size = UDim2.fromOffset(60, 18), BackgroundTransparency = 1, Font = Enum.Font.GothamMedium, TextSize = 12, TextColor3 = theme.subtext, TextXAlignment = Enum.TextXAlignment.Right, Parent = row})
		local track = create("Frame", {Position = UDim2.fromOffset(0, 26), Size = UDim2.new(1, 0, 0, 6), BackgroundColor3 = theme.off, BorderSizePixel = 0, Parent = row}, {deps.pill()})
		local fill = create("Frame", {Size = UDim2.fromScale(0, 1), BackgroundColor3 = theme.accent, BorderSizePixel = 0, Parent = track}, {deps.pill()})
		local hit = makeButton({Position = UDim2.fromOffset(0, 19), Size = UDim2.new(1, 0, 0, 20), BackgroundTransparency = 1, BorderSizePixel = 0, Text = "", Parent = row}, nil, false)
		local value
		local function setValue(nextValue, emit)
			nextValue = math.clamp(tonumber(nextValue) or minimum, minimum, maximum)
			nextValue = math.clamp(minimum + math.floor((nextValue - minimum) / step + 0.5) * step, minimum, maximum)
			if nextValue == value then return end
			value = nextValue
			fill.Size = UDim2.fromScale((value - minimum) / (maximum - minimum), 1)
			valueLabel.Text = config.format and config.format(value) or tostring(value)
			if emit then
				if config.onChange then config.onChange(value) end
				markConfigDirty()
			end
		end
		local function updateAt(x)
			if track.AbsoluteSize.X <= 0 then return end
			local fraction = math.clamp((x - track.AbsolutePosition.X) / track.AbsoluteSize.X, 0, 1)
			setValue(minimum + fraction * (maximum - minimum), true)
		end
		local inputService = game:GetService("UserInputService")
		local dragging
		hit.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
				dragging = input
				updateAt(input.Position.X)
			end
		end)
		table.insert(deps.connections, inputService.InputChanged:Connect(function(input)
			if dragging and ((dragging.UserInputType == Enum.UserInputType.MouseButton1 and input.UserInputType == Enum.UserInputType.MouseMovement) or input == dragging) then
				updateAt(input.Position.X)
			end
		end))
		table.insert(deps.connections, inputService.InputEnded:Connect(function(input)
			if input == dragging or (dragging and dragging.UserInputType == Enum.UserInputType.MouseButton1 and input.UserInputType == Enum.UserInputType.MouseButton1) then dragging = nil end
		end))
		setValue(config.value or minimum, false)
		return {SetValue = setValue, GetValue = function() return value end, Label = label}
	end
end

local function createControlBuilders(deps)
	-- Toggle and checkbox share feature state and refresh behavior.
	return {
		makeCard = createCardBuilder(deps), makeLine = createLineBuilder(deps),
		makeInput = createInputBuilder(deps), makeToggle = createBooleanBuilder(deps),
		makeCheckbox = createBooleanBuilder(deps, true), makeSlider = createSliderBuilder(deps),
		makeDropdown = createDropdownBuilder(deps),
	}
end

-- Window layout owns navigation, responsive columns and viewport subscriptions.
local function createWindowLayout(deps)
	local create, theme, main = deps.create, deps.theme, deps.main
	local headerHeight = deps.headerHeight or 26
	local corner, stroke, vlist, pill = deps.corner, deps.stroke, deps.vlist, deps.pill
	local makeButton, closeDropdowns, connections = deps.makeButton, deps.closeDropdowns, deps.connections
	local sidebarSurface = create("Frame", {
		Position = UDim2.fromOffset(-8, headerHeight - 6), Size = UDim2.new(0, 216, 1, 14 - headerHeight),
		BackgroundColor3 = theme.card, BorderSizePixel = 0, Parent = main,
	}, {corner(10)})
	create("Frame", {
		Position = UDim2.fromScale(0.5, 0), Size = UDim2.fromScale(0.5, 1),
		BackgroundColor3 = theme.card, BorderSizePixel = 0, Parent = sidebarSurface,
	})
	local sidebar = create("ScrollingFrame", {
		Position = UDim2.fromOffset(-8, headerHeight - 6), Size = UDim2.new(0, 216, 1, 14 - headerHeight - 48),
		BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 0,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(), Parent = main,
	}, {vlist(8)})
	sidebar:FindFirstChildOfClass("UIListLayout").HorizontalAlignment = Enum.HorizontalAlignment.Center
	create("Frame", {LayoutOrder = -1, Size = UDim2.new(1, -12, 0, 0), BackgroundTransparency = 1, Parent = sidebar})
	create("Frame", {LayoutOrder = 1000000, Size = UDim2.new(1, -12, 0, 0), BackgroundTransparency = 1, Parent = sidebar})
	local profile = create("Frame", {
		AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, -8, 1, 8),
		Size = UDim2.fromOffset(216, 48), BackgroundTransparency = 1, ZIndex = 3, Parent = main,
	})
	create("Frame", {
		Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = theme.stroke, BorderSizePixel = 0, Parent = profile,
	})
	local player = deps.player
	create("ImageLabel", {
		Position = UDim2.new(0, 8, 0.5, -14), Size = UDim2.fromOffset(28, 28),
		BackgroundColor3 = theme.field, BorderSizePixel = 0,
		Image = player and ("rbxthumb://type=AvatarHeadShot&id=" .. tostring(player.UserId) .. "&w=100&h=100") or "",
		Parent = profile,
	}, {pill()})
	create("TextLabel", {
		Position = UDim2.fromOffset(42, 7), Size = UDim2.new(1, -48, 0, 18),
		BackgroundTransparency = 1, Text = player and player.DisplayName or "",
		Font = Enum.Font.GothamBold, TextSize = 13, TextColor3 = theme.text,
		TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd, Parent = profile,
	})
	local profileTimer = create("TextLabel", {
		Position = UDim2.fromOffset(42, 25), Size = UDim2.new(1, -48, 0, 15),
		BackgroundTransparency = 1, Text = "00:00:00", Font = Enum.Font.GothamMedium,
		TextSize = 10, TextColor3 = theme.subtext, TextXAlignment = Enum.TextXAlignment.Left, Parent = profile,
	})
	local content = create("ScrollingFrame", {
		Position = UDim2.fromOffset(216, headerHeight + 38), Size = UDim2.new(1, -222, 1, -(headerHeight + 38)),
		BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3,
		ScrollBarImageColor3 = theme.accent, ScrollingDirection = Enum.ScrollingDirection.Y, AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.new(), Parent = main,
	})
	local tabHeader = create("TextLabel", {
		Position = UDim2.fromOffset(216, headerHeight + 8), Size = UDim2.new(1, -222, 0, 22),
		BackgroundTransparency = 1, Text = "", Font = Enum.Font.GothamBold, TextSize = 16,
		TextColor3 = theme.text, TextXAlignment = Enum.TextXAlignment.Left, Parent = main,
	})
	local twoColumn, columnSets, tabs = false, {}, {}
	local function columnSize(two) return two and UDim2.new(0.5, -5, 0, 0) or UDim2.new(1, 0, 0, 0) end
	local function makeColumns(parent, order)
		local layout = create("UIListLayout", {
			FillDirection = twoColumn and Enum.FillDirection.Horizontal or Enum.FillDirection.Vertical,
			Padding = UDim.new(0, twoColumn and 10 or 8), SortOrder = Enum.SortOrder.LayoutOrder,
			Parent = parent,
		})
		local container = create("Frame", {
			LayoutOrder = order, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1, Parent = parent,
		})
		layout.Parent = container
		local left = create("Frame", {LayoutOrder = 1, Size = columnSize(twoColumn), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, Parent = container}, {vlist(8)})
		local right = create("Frame", {LayoutOrder = 2, Size = columnSize(twoColumn), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, Parent = container}, {vlist(8)})
		local set = {layout = layout, left = left, right = right}
		table.insert(columnSets, set)
		return set
	end
	local function refreshColumns()
		for _, set in ipairs(columnSets) do
			set.layout.FillDirection = twoColumn and Enum.FillDirection.Horizontal or Enum.FillDirection.Vertical
			set.layout.Padding = UDim.new(0, twoColumn and 10 or 8)
			set.left.Size, set.right.Size = columnSize(twoColumn), columnSize(twoColumn)
		end
	end
	local function applyLayout()
		local camera = workspace.CurrentCamera
		local viewport = camera and camera.ViewportSize or Vector2.new(1280, 720)
		local width = math.min(math.floor(math.clamp(math.floor(viewport.X * 0.5), 320, 640) * 1.2), viewport.X - 16)
		local height = math.floor(math.min(math.clamp(math.floor(viewport.Y * 0.75), 220, 580), viewport.Y - 16) * 0.95)
		local innerWidth = math.max(0, width - 16)
		local originalSideWidth = math.floor(math.max(0, innerWidth - 8) * 0.2)
		local sideWidth = math.floor((originalSideWidth + 8) * 1.2) - 8
		local cardWidth = innerWidth - sideWidth - 14
		twoColumn = cardWidth >= 380
		main.Size = UDim2.fromOffset(width, height)
		sidebar.Size = UDim2.new(0, sideWidth + 8, 1, 14 - headerHeight - 48)
		sidebarSurface.Size = UDim2.new(0, sideWidth + 8, 1, 14 - headerHeight)
		profile.Size = UDim2.fromOffset(sideWidth + 8, 48)
		tabHeader.Position = UDim2.fromOffset(sideWidth + 8, headerHeight + 8)
		tabHeader.Size = UDim2.new(1, -(sideWidth + 14), 0, 22)
		content.Position = UDim2.fromOffset(sideWidth + 8, headerHeight + 38)
		content.Size = UDim2.new(1, -(sideWidth + 14), 1, -(headerHeight + 38))
		refreshColumns()
	end
	applyLayout()
	local cameraConnection
	local function watchCamera()
		if cameraConnection then cameraConnection:Disconnect(); cameraConnection = nil end
		local camera = workspace.CurrentCamera
		if camera then
			cameraConnection = camera:GetPropertyChangedSignal("ViewportSize"):Connect(applyLayout)
			table.insert(connections, cameraConnection)
		end
	end
	watchCamera()
	table.insert(connections, workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function() watchCamera(); applyLayout() end))

	local activeTab
	local tweenService = game:GetService("TweenService")
	local indicatorTween
	local function selectTab(name)
		local previous = tabs[activeTab]
		local previousCenter
		if previous and previous.bar.Visible then
			previousCenter = previous.bar.AbsolutePosition.Y + previous.bar.AbsoluteSize.Y / 2
		end
		if indicatorTween then indicatorTween:Cancel(); indicatorTween = nil end
		activeTab = name
		tabHeader.Text = name
		closeDropdowns()
		content.CanvasPosition = Vector2.zero
		for tabName, tab in pairs(tabs) do
			local selected = tabName == name
			tab.page.Visible = selected
			tab.button.BackgroundTransparency = 1
			tab.label.TextColor3 = selected and Color3.new(1, 1, 1) or theme.body
			if tab.icon then tab.icon.ImageColor3 = selected and Color3.new(1, 1, 1) or theme.subtext end
			tab.bar.Visible = selected
			tab.bar.Position = UDim2.new(0, 0, 0.5, 0)
			tab.bar.Size = UDim2.fromOffset(3, 14)
		end
		local selected = tabs[name]
		if selected and previousCenter and previous ~= selected then
			local bar = selected.bar
			bar.Position = UDim2.new(0, 0, 0, previousCenter - selected.button.AbsolutePosition.Y)
			bar.Size = UDim2.fromOffset(3, 21)
			indicatorTween = tweenService:Create(bar, TweenInfo.new(0.22, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
				Position = UDim2.new(0, 0, 0.5, 0), Size = UDim2.fromOffset(3, 14),
			})
			indicatorTween:Play()
		end
	end
	local function addTab(order, name, iconName)
		assert(type(name) == "string" and name ~= "", "tab name must be a non-empty string")
		assert(not tabs[name], "tab already exists: " .. name)
		local button = create("Frame", {
			LayoutOrder = order, Size = UDim2.new(1, -12, 0, 24),
			BackgroundTransparency = 1, BorderSizePixel = 0, Parent = sidebar,
		})
		local bar = create("Frame", {AnchorPoint = Vector2.new(0, 0.5), Size = UDim2.fromOffset(3, 14), Position = UDim2.new(0, 0, 0.5, 0), BackgroundColor3 = theme.accent, BorderSizePixel = 0, Visible = false, Parent = button}, {pill()})
		local iconSlot = create("Frame", {
			Position = UDim2.new(0, 8, 0.5, -9), Size = UDim2.fromOffset(18, 18),
			BackgroundTransparency = 1, Parent = button,
		})
		local icon = drawCardIcon(iconSlot, iconName or TAB_ICONS[name] or "menu", theme)
		if icon then icon.ImageColor3 = theme.subtext end
		local label = create("TextLabel", {Size = UDim2.new(1, -38, 1, 0), Position = UDim2.fromOffset(34, 0), BackgroundTransparency = 1, Text = name, Font = Enum.Font.GothamMedium, TextSize = 13, TextColor3 = theme.body, TextTruncate = Enum.TextTruncate.AtEnd, TextXAlignment = Enum.TextXAlignment.Left, Parent = button})
		local page = create("Frame", {Size = UDim2.new(1, -6, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, Visible = false, Parent = content}, {vlist(8)})
		tabs[name] = {button = button, label = label, bar = bar, page = page, icon = icon}
		local hitTarget = create("TextButton", {
			Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Text = "",
			AutoButtonColor = false, BorderSizePixel = 0, Parent = button,
		})
		hitTarget.Activated:Connect(function() selectTab(name) end)
		if not activeTab then selectTab(name) end
		return makeColumns(page, 1)
	end

	return {addTab = addTab, selectTab = selectTab, sidebar = sidebar, profileTimer = profileTimer}
end

-- Toasts live outside the main window so they remain visible when it is hidden.
local function createToastController(gui, theme)
	local tweenService = game:GetService("TweenService")
	local textService = game:GetService("TextService")
	local holder = create("Frame", {
		Name = "Toasts", AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, -16, 1, -16), Size = UDim2.new(0.85, 0, 1, -32),
		BackgroundTransparency = 1, BorderSizePixel = 0, ZIndex = 300, Parent = gui,
	}, {
		create("UISizeConstraint", {MaxSize = Vector2.new(340, 10000)}),
		create("UIListLayout", {
			SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 8),
			VerticalAlignment = Enum.VerticalAlignment.Bottom,
		}),
	})
	local colors = {
		info = theme.accent, success = Color3.fromRGB(90, 215, 120),
		warning = Color3.fromRGB(255, 200, 80), error = Color3.fromRGB(240, 85, 85),
	}
	local pending, active, sequence = {}, 0, 0
	local fade = TweenInfo.new(0.22, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	local pump
	pump = function()
		if not holder.Parent then return end
		while active < 4 and #pending > 0 do
			local item = table.remove(pending, 1)
			active = active + 1
			sequence = sequence + 1
			local textWidth = holder.AbsoluteSize.X > 0 and holder.AbsoluteSize.X - 24 or 316
			local textHeight = textService:GetTextSize(item.message, 12, Enum.Font.Gotham, Vector2.new(math.max(1, textWidth), 10000)).Y
			textHeight = math.max(15, math.ceil(textHeight))
			local group = create("CanvasGroup", {
				Name = "Toast", LayoutOrder = sequence, Size = UDim2.new(1, 0, 0, 25 + textHeight + 3),
				BackgroundColor3 = theme.card, BorderSizePixel = 0, GroupTransparency = 1,
				ZIndex = 301, Parent = holder,
			}, {corner(10), stroke(theme.stroke)})
			create("Frame", {
				Position = UDim2.fromOffset(0, 6), Size = UDim2.new(0, 3, 1, -12),
				BackgroundColor3 = colors[item.kind] or colors.info, BorderSizePixel = 0, Parent = group,
			}, {pill()})
			create("TextLabel", {
				Position = UDim2.fromOffset(12, 5), Size = UDim2.new(1, -24, 0, 18),
				BackgroundTransparency = 1, Text = item.title, Font = Enum.Font.GothamBold,
				TextSize = 13, TextColor3 = theme.text, TextXAlignment = Enum.TextXAlignment.Left,
				TextTruncate = Enum.TextTruncate.AtEnd, Parent = group,
			})
			create("TextLabel", {
				Position = UDim2.fromOffset(12, 25), Size = UDim2.new(1, -24, 0, textHeight),
				BackgroundTransparency = 1, Text = item.message, Font = Enum.Font.Gotham,
				TextSize = 12, TextColor3 = theme.body, TextWrapped = true,
				TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top,
				TextTruncate = Enum.TextTruncate.AtEnd, Parent = group,
			})
			tweenService:Create(group, fade, {GroupTransparency = 0}):Play()
			task.delay(item.duration + 0.22, function()
				if not group.Parent then return end
				local tween = tweenService:Create(group, fade, {GroupTransparency = 1})
				tween.Completed:Once(function()
					if not group.Parent then return end
					group:Destroy()
					active = active - 1
					pump()
				end)
				tween:Play()
			end)
		end
	end
	return function(title, message, duration, kind)
		if not holder.Parent then return end
		table.insert(pending, {
			title = tostring(title or "Notification"), message = tostring(message or ""),
			duration = math.max(0.5, tonumber(duration) or 3), kind = kind,
		})
		pump()
	end
end

function UI.new(options)
	options = options or {}
	local Players = options.Players or game:GetService("Players")
	local player = options.player or Players.LocalPlayer
	local State = options.State or {}
	State.Features = State.Features or {}
	for name, value in pairs(options.Features or {}) do
		if State.Features[name] == nil then State.Features[name] = value end
	end
	State.Hotkey = State.Hotkey or options.DefaultHotkey or Enum.KeyCode.LeftControl
	State.Status = State.Status or "Idle"
	State.Detail = State.Detail or "Ready."
	State.TowerStatus = State.TowerStatus or "Off"
	State.TowerDetail = State.TowerDetail or ""
	for name, value in pairs({
		AntiAfk = false, AutoReconnect = false, AutoExecute = false,
		AutoClaimQuest = false, ConfigsAutosave = false, ConfigsPerAccount = false,
	}) do
		if State.Features[name] == nil then State.Features[name] = value end
	end

	local theme = table.clone(DEFAULT_THEME)
	for key, value in pairs(options.theme or {}) do theme[key] = value end
	local FeatureHandlers = options.FeatureHandlers or {}
	local CleanupHandlers = options.CleanupHandlers or {}
	local ConfigAdapters = options.ConfigAdapters or {}
	local connections, refreshers, listeners = {}, {}, {}
	local alive = true
	local context
	local stateController = createStateController(options, State, FeatureHandlers, refreshers, listeners)
	local markConfigDirty, notify, onChange = stateController.markConfigDirty, stateController.notify, stateController.onChange
	local SetFeature, GetFeature = stateController.SetFeature, stateController.GetFeature
	local makeButton, buttonCaptions, buttonVisuals = createButtonBuilder(theme, connections)
	local guiParent = options.Parent
	if not guiParent then
		local ok, parent = pcall(function()
			if gethui then return gethui() end
			return player:WaitForChild("PlayerGui")
		end)
		guiParent = ok and parent or player:WaitForChild("PlayerGui")
	end
	local gui = create("ScreenGui", {
		Name = options.GuiName or "RayHubUI",
		DisplayOrder = options.DisplayOrder or 1000,
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = guiParent,
	})
	local Toast = createToastController(gui, theme)
	local backdrop = create("Frame", {
		Name = "MainBackdrop", Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.new(0, 0, 0), BackgroundTransparency = 0.45,
		BorderSizePixel = 0, ZIndex = 1, Parent = gui,
	})
	local main = create("CanvasGroup", {
		Name = "Main", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(380, 460), BackgroundColor3 = theme.bg, BorderSizePixel = 0,
		GroupTransparency = 0, Active = false, ZIndex = 2, Parent = gui,
	}, {corner(16), pad(8, 6, 8, 8)})
	local titleBar, closeButton
	local hideHeader = options.HideHeader ~= false
	local headerHeight = hideHeader and 0 or 26
	if not hideHeader then
		titleBar = create("TextLabel", {
			Name = "DragHandle", Size = UDim2.new(1, -28, 0, 20),
			BackgroundTransparency = 1, BorderSizePixel = 0, Text = options.Title or "Ray Hub",
			Font = Enum.Font.GothamBold, TextSize = 11, TextColor3 = theme.subtext,
			TextXAlignment = Enum.TextXAlignment.Left, Parent = main, ZIndex = 3,
		})
		closeButton = makeButton({
			Size = UDim2.fromOffset(20, 20), Position = UDim2.new(1, -20, 0, 0),
			Text = "×", TextSize = 16, Parent = main, ZIndex = 4,
		})
	end

	local popupState = {}
	local catcher = create("Frame", {
		Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0,
		Active = true, Visible = false, ZIndex = 15, Parent = gui,
	})
	local function closeDropdowns()
		if popupState.current then popupState.current.Close(); popupState.current = nil end
		catcher.Visible = false
	end
	catcher.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			popupState.dismissedInput = input
			closeDropdowns()
		end
	end)

	local modalList = {}
	local makeModal = createModalBuilder({create = create, theme = theme, gui = gui, makeButton = makeButton,
		corner = corner, stroke = stroke, pad = pad, vlist = vlist, modalList = modalList})
	local visibilityTweenService = game:GetService("TweenService")
	local visibilityInfo = TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	local desiredVisible = true
	local mainFade, backdropFade
	local function setMainVisible(visible)
		if desiredVisible == visible then return end
		desiredVisible = visible
		if mainFade then mainFade:Cancel() end
		if backdropFade then backdropFade:Cancel() end
		if visible then
			if not main.Visible then
				main.GroupTransparency, backdrop.BackgroundTransparency = 1, 1
			end
			main.Visible, backdrop.Visible = true, true
		else
			closeDropdowns()
			for _, modal in ipairs(modalList) do modal.Hide() end
		end
		local tween = visibilityTweenService:Create(main, visibilityInfo, {GroupTransparency = visible and 0 or 1})
		mainFade = tween
		backdropFade = visibilityTweenService:Create(backdrop, visibilityInfo, {BackgroundTransparency = visible and 0.45 or 1})
		tween.Completed:Once(function(state)
			if mainFade == tween and state == Enum.PlaybackState.Completed and not desiredVisible then
				main.Visible, backdrop.Visible = false, false
			end
		end)
		tween:Play()
		backdropFade:Play()
	end
	local function toggleMainVisible() setMainVisible(not desiredVisible) end
	local sessionStarted = options.SessionStartedAt or os.clock()
	local scriptName = options.ScriptName or "RayHub"
	local scriptTextWidth = math.ceil(game:GetService("TextService"):GetTextSize(
		scriptName, 11, Enum.Font.GothamBold, Vector2.new(10000, 30)
	).X)
	local floatButton = makeButton({
		Name = "SessionToggle", AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0.1, 0),
		Size = UDim2.fromOffset(scriptTextWidth + 39, 30), Text = "", ZIndex = 100, Parent = gui,
	})
	local floatVisual = buttonVisuals[floatButton]
	local floatCorner = floatVisual:FindFirstChildOfClass("UICorner")
	if floatCorner then floatCorner.CornerRadius = UDim.new(1, 0) end
	create("TextLabel", {
		Position = UDim2.new(0, 8, 0.5, -7), Size = UDim2.fromOffset(14, 14),
		BackgroundColor3 = theme.accent, Text = string.sub(options.ScriptName or "R", 1, 1),
		Font = Enum.Font.GothamBold, TextSize = 9, TextColor3 = theme.text, ZIndex = 101, Parent = buttonVisuals[floatButton],
	}, {pill()})
	create("TextLabel", {
		Position = UDim2.new(0, 29, 0, 0), Size = UDim2.new(0, scriptTextWidth, 1, 0), BackgroundTransparency = 1,
		Text = scriptName, Font = Enum.Font.GothamBold, TextSize = 11,
		TextColor3 = theme.text, TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 101, Parent = buttonVisuals[floatButton],
	})
	floatButton.Activated:Connect(toggleMainVisible)

	local windowLayout = createWindowLayout({
		create = create, theme = theme, main = main, corner = corner, stroke = stroke, vlist = vlist,
		headerHeight = headerHeight, player = player,
		pill = pill, makeButton = makeButton, closeDropdowns = closeDropdowns, connections = connections,
	})
	task.spawn(function()
		while alive and gui.Parent do
			local seconds = math.max(0, math.floor(os.clock() - sessionStarted))
			windowLayout.profileTimer.Text = string.format("%02d:%02d:%02d", math.floor(seconds / 3600), math.floor(seconds / 60) % 60, seconds % 60)
			task.wait(0.25)
		end
	end)
	local addTab, selectTab = windowLayout.addTab, windowLayout.selectTab

	local controls = createControlBuilders({
		create = create, theme = theme, corner = corner, pill = pill, stroke = stroke, pad = pad, vlist = vlist,
		makeButton = makeButton, buttonCaptions = buttonCaptions, gui = gui, catcher = catcher,
		popupState = popupState, closeDropdowns = closeDropdowns, SetFeature = SetFeature,
		GetFeature = GetFeature, refreshers = refreshers, connections = connections, markConfigDirty = markConfigDirty,
	})
	local makeCard, makeLine, makeInput = controls.makeCard, controls.makeLine, controls.makeInput
	local makeDivider = createDividerBuilder(theme)
	local makeToggle, makeDropdown = controls.makeToggle, controls.makeDropdown

	local function addTabModule(moduleSource, name)
		local initializer
		if type(moduleSource) == "function" then
			initializer = moduleSource
		elseif type(moduleSource) == "string" then
			local chunk, compileError = loadstring(moduleSource)
			if not chunk then error(compileError or "Could not compile tab " .. tostring(name), 0) end
			initializer = chunk()
		end
		if type(initializer) ~= "function" then error("Tab module must return an initializer function.", 0) end
		return initializer(context)
	end

	context = {
		Alive = true, SessionStartedAt = sessionStarted, Players = Players,
		ReplicatedStorage = options.ReplicatedStorage or game:GetService("ReplicatedStorage"),
		player = player, State = State, CONFIG = options.CONFIG or {DefaultHotkey = State.Hotkey},
		ConfigAdapters = ConfigAdapters, FeatureHandlers = FeatureHandlers, CleanupHandlers = CleanupHandlers,
		SetFeature = SetFeature, GetFeature = GetFeature, notify = notify, onChange = onChange,
		SetConfigDirtyHandler = stateController.SetConfigDirtyHandler,
		markConfigDirty = markConfigDirty, addTab = addTab, makeCard = makeCard, makeToggle = makeToggle,
		makeDropdown = makeDropdown, makeLine = makeLine, makeDivider = makeDivider, makeInput = makeInput, makeButton = makeButton,
		makeCheckbox = controls.makeCheckbox, makeSlider = controls.makeSlider,
		makeModal = makeModal, Toast = Toast, create = create, corner = corner, pill = pill, stroke = stroke, pad = pad, vlist = vlist,
		THEME = theme, gui = gui, connections = connections, refreshers = refreshers,
		AutumnTravel = options.AutumnTravel, getHRP = options.getHRP,
		getRemote = options.getRemote, invoke = options.invoke, pathString = options.pathString,
		BLUE = options.BLUE or Color3.fromRGB(120, 170, 255), GREEN = options.GREEN or Color3.fromRGB(90, 215, 120),
		YELLOW = options.YELLOW or Color3.fromRGB(255, 200, 80), ORANGE = options.ORANGE or theme.accent,
		GRAY = options.GRAY or Color3.fromRGB(150, 150, 160), RED = options.RED or Color3.fromRGB(240, 85, 85),
	}

	local inputService = game:GetService("UserInputService")
	local app
	local capturingHotkey = false
	local hotkey
	local function refreshHotkey()
		if hotkey then hotkey.Text = capturingHotkey and "Press a key..." or ("[ " .. State.Hotkey.Name .. " ]") end
	end
	table.insert(refreshers, refreshHotkey)
	local function makeHotkey(parent, order)
		local row = create("Frame", {
			LayoutOrder = order, Size = UDim2.new(1, 0, 0, 22), BackgroundTransparency = 1, Parent = parent,
		})
		create("TextLabel", {
			Size = UDim2.new(1, -110, 1, 0), BackgroundTransparency = 1, Text = "Show / hide GUI",
			Font = Enum.Font.Gotham, TextSize = 11, TextColor3 = theme.subtext,
			TextXAlignment = Enum.TextXAlignment.Left, Parent = row,
		})
		hotkey = makeButton({
			Size = UDim2.fromOffset(104, 20), Position = UDim2.new(1, -104, 0.5, -10),
			Text = "[ " .. State.Hotkey.Name .. " ]", Font = Enum.Font.GothamBold,
			TextSize = 11, TextColor3 = theme.accent, Parent = row,
		})
		hotkey.Activated:Connect(function()
			capturingHotkey = true
			refreshHotkey()
		end)
		return row
	end
	context.makeHotkey = makeHotkey
	local function containsPoint(object, point)
		local position, size = object.AbsolutePosition, object.AbsoluteSize
		return point.X >= position.X and point.X < position.X + size.X
			and point.Y >= position.Y and point.Y < position.Y + size.Y
	end
	local drag = {}
	table.insert(connections, inputService.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			if not main.Visible then return end
			for _, modal in ipairs(modalList) do
				if modal.IsVisible and modal.IsVisible() then return end
			end
			if popupState.current then return end
			if closeButton and containsPoint(closeButton, input.Position) then
				if app then app:Unload() end
			elseif titleBar and containsPoint(titleBar, input.Position) then
				closeDropdowns()
				drag.active, drag.origin, drag.position = input, input.Position, main.Position
				drag.absolute = main.AbsolutePosition
			end
			return
		end
		if input.UserInputType ~= Enum.UserInputType.Keyboard then return end
		if capturingHotkey then
			if input.KeyCode == Enum.KeyCode.Unknown then return end
			capturingHotkey = false
			if input.KeyCode ~= Enum.KeyCode.Escape then
				State.Hotkey = input.KeyCode
				markConfigDirty()
			end
			refreshHotkey()
			return
		end
		if not inputService:GetFocusedTextBox() and input.KeyCode == State.Hotkey then
			toggleMainVisible()
		end
	end))
	table.insert(connections, inputService.InputChanged:Connect(function(input)
		if drag.active and ((drag.active.UserInputType == Enum.UserInputType.MouseButton1 and input.UserInputType == Enum.UserInputType.MouseMovement) or input == drag.active) then
			local delta = input.Position - drag.origin
			local viewport, origin, size = gui.AbsoluteSize, gui.AbsolutePosition, main.AbsoluteSize
			local start = drag.absolute - origin
			local dx = math.clamp(delta.X, -start.X, math.max(-start.X, viewport.X - size.X - start.X))
			local dy = math.clamp(delta.Y, -start.Y, math.max(-start.Y, viewport.Y - size.Y - start.Y))
			main.Position = UDim2.new(drag.position.X.Scale, drag.position.X.Offset + dx, drag.position.Y.Scale, drag.position.Y.Offset + dy)
		end
	end))
	table.insert(connections, inputService.InputEnded:Connect(function(input)
		if input == drag.active or (drag.active and drag.active.UserInputType == Enum.UserInputType.MouseButton1 and input.UserInputType == Enum.UserInputType.MouseButton1) then drag.active = nil end
	end))
	app = {Context = context, Gui = gui, Theme = theme}
	function app:Toast(title, message, duration, kind) Toast(title, message, duration, kind) end
	function app:SetVisible(visible) setMainVisible(visible == true) end
	function app:SetHotkey(keyCode)
		if typeof(keyCode) ~= "EnumItem" or keyCode.EnumType ~= Enum.KeyCode or keyCode == Enum.KeyCode.Unknown then return false end
		State.Hotkey = keyCode
		refreshHotkey()
		markConfigDirty()
		return true
	end
	function app:LoadTab(source, name) return addTabModule(source, name) end
	function app:LoadRemoteTab(baseUrl, fileName)
		local source = game:HttpGet(baseUrl:gsub("/$", "") .. "/" .. fileName)
		return addTabModule(source, fileName)
	end
	function app:LoadStandardTabs(baseUrl)
		baseUrl = baseUrl or options.TabsBaseUrl or "https://raw.githubusercontent.com/rayshsh/hub/refs/heads/main/tabs"
		self:LoadRemoteTab(baseUrl, "misc.luau")
		self:LoadRemoteTab(baseUrl, "settings.luau")
	end
	function app:SelectTab(name) selectTab(name) end
	function app:SetFeature(name, value) return SetFeature(name, value) end
	function app:GetFeature(name) return GetFeature(name) end
	function app:Unload()
		if not alive then return end
		alive, context.Alive = false, false
		for name, handler in pairs(FeatureHandlers) do pcall(handler, false); State.Features[name] = false end
		for _, cleanup in pairs(CleanupHandlers) do pcall(cleanup) end
		for _, connection in ipairs(connections) do pcall(function() connection:Disconnect() end) end
		local destroyed, destroyError = pcall(function() gui:Destroy() end)
		if not destroyed then warn("[RayHub] Could not destroy UI: " .. tostring(destroyError)) end
	end
	local function close() app:Unload() end
	if closeButton then
		table.insert(connections, closeButton.MouseButton1Click:Connect(close))
		table.insert(connections, closeButton.Activated:Connect(close))
	end
	return app
end

return UI
