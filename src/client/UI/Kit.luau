--!strict
-- Small widget kit for the interface (plain Roblox GUI objects, no
-- framework). Event handlers go through Kit.on, which also records them so
-- tests can press buttons (Kit.fire) where GUI events do not exist.

local Theme = require(script.Parent.Theme)

local Kit = {}

local colors = Theme.colors

-- instance -> event -> handlers. Strong keys: an Instance's Lua wrapper can
-- be collected while the instance still exists, so a weak table would lose
-- handlers. Entries are dropped when the instance is destroyed (Destroying)
-- or cleared (Kit.clear / Kit.forget).
local registry: { [Instance]: { [string]: { (...any) -> () } } } = {}

local function entry(instance: Instance): { [string]: { (...any) -> () } }
	local events = registry[instance]
	if not events then
		events = {}
		registry[instance] = events
		pcall(function()
			instance.Destroying:Connect(function()
				registry[instance] = nil
			end)
		end)
	end
	return events
end

-- Drops the recorded handlers of an instance and its descendants.
function Kit.forget(root: Instance)
	registry[root] = nil
	for _, descendant in root:GetDescendants() do
		registry[descendant] = nil
	end
end

-- Number of instances with recorded handlers (tests: no leaks).
function Kit.registrySize(): number
	local n = 0
	for _ in registry do
		n += 1
	end
	return n
end

-- Plays an interface sound (set by the interface to the audio controller).
Kit.sound = function(_region: string) end
-- Explains a press on a disabled control (set by the interface to a toast).
Kit.blocked = function(_reason: string) end

-- Connects fn to instance[event] and records it for Kit.fire.
function Kit.on(instance: Instance, event: string, fn: (...any) -> ()): RBXScriptConnection?
	local events = entry(instance)
	local list = events[event]
	if not list then
		list = {}
		events[event] = list
	end
	table.insert(list, fn)
	local ok, signal = pcall(function()
		return (instance :: any)[event]
	end)
	if ok and typeof(signal) == "RBXScriptSignal" then
		return (signal :: RBXScriptSignal):Connect(fn)
	end
	return nil
end

-- Calls fn when a property changes.
function Kit.onChanged(instance: Instance, property: string, fn: () -> ()): RBXScriptConnection?
	local key = "Changed:" .. property
	local events = entry(instance)
	events[key] = events[key] or {}
	table.insert(events[key], fn)
	local ok, signal = pcall(function()
		return instance:GetPropertyChangedSignal(property)
	end)
	if ok and signal then
		return signal:Connect(fn)
	end
	return nil
end

-- Runs the handlers recorded for an event (tests; also used internally to
-- re-run a handler). Returns how many ran.
function Kit.fire(instance: Instance, event: string, ...: any): number
	local events = registry[instance]
	local list = events and events[event]
	if not list then
		return 0
	end
	for _, fn in table.clone(list) do
		fn(...)
	end
	return #list
end

function Kit.handlerCount(instance: Instance, event: string): number
	local events = registry[instance]
	local list = events and events[event]
	return if list then #list else 0
end

--------------------------------------------------------------------------------
-- Pointer drags (sliders, the touch pedal). A GUI object's own InputChanged
-- stops when the pointer leaves it, so an active drag follows the global
-- input stream until the button or finger is released.
--------------------------------------------------------------------------------

type Drag = { input: InputObject?, move: (Vector3) -> (), stop: () -> () }
local drag: Drag? = nil

local function isPointer(kind: Enum.UserInputType): boolean
	return kind == Enum.UserInputType.MouseMovement
		or kind == Enum.UserInputType.MouseButton1
		or kind == Enum.UserInputType.Touch
end

-- Starts a drag; move(position) runs on every pointer move until release,
-- then stop(). input (the touch that started it) keeps other fingers out.
function Kit.beginDrag(input: InputObject?, move: (Vector3) -> (), stop: () -> ())
	local previous = drag
	drag = { input = input, move = move, stop = stop }
	if previous then
		previous.stop()
	end
end

function Kit.isDragging(): boolean
	return drag ~= nil
end

-- Routes a global input change / end to the active drag (connected below;
-- tests call these directly).
function Kit.dragChanged(input: any)
	local current = drag
	if not current or not isPointer(input.UserInputType) then
		return
	end
	if input.UserInputType == Enum.UserInputType.Touch and current.input and input ~= current.input then
		return
	end
	current.move(input.Position)
end

function Kit.dragEnded(input: any)
	local current = drag
	if not current then
		return
	end
	local kind = input.UserInputType
	if
		kind == Enum.UserInputType.MouseButton1
		or (kind == Enum.UserInputType.Touch and (current.input == nil or input == current.input))
	then
		drag = nil
		current.stop()
	end
end

pcall(function()
	local UserInputService = game:GetService("UserInputService")
	UserInputService.InputChanged:Connect(Kit.dragChanged)
	UserInputService.InputEnded:Connect(Kit.dragEnded)
end)

--------------------------------------------------------------------------------
-- Construction
--------------------------------------------------------------------------------

-- Creates an instance with properties and children.
function Kit.new(className: string, props: { [string]: any }?, children: { any }?): any
	local instance = Instance.new(className)
	local parent = nil
	if props then
		for key, value in props do
			if key == "Parent" then
				parent = value
			else
				(instance :: any)[key] = value
			end
		end
	end
	if children then
		for _, child in children do
			child.Parent = instance
		end
	end
	if parent then
		instance.Parent = parent
	end
	return instance
end

function Kit.corner(radius: number?): Instance
	return Kit.new("UICorner", { CornerRadius = UDim.new(0, radius or Theme.radius) })
end

function Kit.stroke(color: Color3?, thickness: number?, transparency: number?): Instance
	return Kit.new("UIStroke", {
		Color = color or colors.stroke,
		Thickness = thickness or 1,
		Transparency = transparency or 0,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	})
end

function Kit.padding(all: number, horizontal: number?): Instance
	local h = horizontal or all
	return Kit.new("UIPadding", {
		PaddingTop = UDim.new(0, all),
		PaddingBottom = UDim.new(0, all),
		PaddingLeft = UDim.new(0, h),
		PaddingRight = UDim.new(0, h),
	})
end

function Kit.list(direction: string?, gap: number?, align: string?): Instance
	return Kit.new("UIListLayout", {
		FillDirection = if direction == "x" then Enum.FillDirection.Horizontal else Enum.FillDirection.Vertical,
		Padding = UDim.new(0, gap or Theme.gap),
		SortOrder = Enum.SortOrder.LayoutOrder,
		HorizontalAlignment = if align == "center"
			then Enum.HorizontalAlignment.Center
			elseif align == "right" then Enum.HorizontalAlignment.Right
			else Enum.HorizontalAlignment.Left,
		VerticalAlignment = if direction == "x" then Enum.VerticalAlignment.Center else Enum.VerticalAlignment.Top,
	})
end

-- A transparent auto-height container with a vertical (or horizontal) list.
function Kit.stack(props: { [string]: any }?, direction: string?, gap: number?): Frame
	local frame = Kit.new("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = if direction == "x" then Enum.AutomaticSize.None else Enum.AutomaticSize.Y,
	})
	if direction == "x" then
		frame.Size = UDim2.new(1, 0, 0, Theme.rowHeight)
	end
	Kit.list(direction, gap).Parent = frame
	if props then
		for key, value in props do
			(frame :: any)[key] = value
		end
	end
	return frame
end

-- A raised card with padding and a vertical list.
function Kit.card(props: { [string]: any }?, gap: number?): Frame
	local frame = Kit.new("Frame", {
		BackgroundColor3 = colors.raised,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
	}, { Kit.corner(), Kit.padding(10), Kit.list("y", gap or 6) })
	if props then
		for key, value in props do
			(frame :: any)[key] = value
		end
	end
	return frame
end

function Kit.label(text: string, props: { [string]: any }?): TextLabel
	local label = Kit.new("TextLabel", {
		BackgroundTransparency = 1,
		FontFace = Theme.font,
		Text = text,
		TextColor3 = colors.text,
		TextSize = Theme.text.body,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Center,
		TextWrapped = true,
		RichText = false,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
	})
	if props then
		for key, value in props do
			(label :: any)[key] = value
		end
	end
	return label
end

function Kit.heading(text: string, props: { [string]: any }?): TextLabel
	local label = Kit.label(text, { FontFace = Theme.fontBold, TextSize = Theme.text.title })
	if props then
		for key, value in props do
			(label :: any)[key] = value
		end
	end
	return label
end

function Kit.muted(text: string, props: { [string]: any }?): TextLabel
	local label = Kit.label(text, { TextColor3 = colors.muted, TextSize = Theme.text.small })
	if props then
		for key, value in props do
			(label :: any)[key] = value
		end
	end
	return label
end

local STYLES: { [string]: { bg: Color3, text: Color3, hover: Color3 } } = {
	primary = { bg = colors.accent, text = Color3.fromRGB(20, 14, 8), hover = Color3.fromRGB(255, 160, 70) },
	secondary = { bg = colors.raised, text = colors.text, hover = colors.hover },
	danger = { bg = Color3.fromRGB(120, 34, 34), text = colors.text, hover = Color3.fromRGB(150, 44, 44) },
	good = { bg = Color3.fromRGB(28, 104, 62), text = colors.text, hover = Color3.fromRGB(36, 128, 76) },
	ghost = { bg = colors.panel, text = colors.muted, hover = colors.raised },
}

-- A button. onClick runs unless the button is disabled (Kit.setEnabled).
function Kit.button(text: string, onClick: () -> (), style: string?, props: { [string]: any }?): TextButton
	local s = STYLES[style or "secondary"] or STYLES.secondary
	local button = Kit.new("TextButton", {
		AutoButtonColor = false,
		BackgroundColor3 = s.bg,
		BorderSizePixel = 0,
		FontFace = Theme.fontMedium,
		Text = text,
		TextColor3 = s.text,
		TextSize = Theme.text.body,
		Size = UDim2.new(0, 0, 0, Theme.rowHeight),
		AutomaticSize = Enum.AutomaticSize.X,
	}, { Kit.corner(6), Kit.padding(0, 12) })
	button:SetAttribute("Style", style or "secondary")
	if props then
		for key, value in props do
			(button :: any)[key] = value
		end
	end
	Kit.on(button, "MouseEnter", function()
		if not button:GetAttribute("Disabled") then
			button.BackgroundColor3 = s.hover
			Kit.sound("ui_hover")
		end
	end)
	Kit.on(button, "MouseLeave", function()
		if not button:GetAttribute("Disabled") then
			button.BackgroundColor3 = s.bg
		end
	end)
	Kit.on(button, "Activated", function()
		if button:GetAttribute("Disabled") then
			Kit.sound("ui_error")
			local reason = button:GetAttribute("Reason")
			if type(reason) == "string" and reason ~= "" then
				Kit.blocked(reason)
			end
			return
		end
		Kit.sound("ui_click")
		onClick()
	end)
	return button
end

function Kit.setEnabled(button: GuiButton, enabled: boolean, reason: string?)
	button:SetAttribute("Disabled", not enabled)
	button:SetAttribute("Reason", reason)
	local style = STYLES[(button:GetAttribute("Style") :: string?) or "secondary"] or STYLES.secondary
	button.BackgroundColor3 = if enabled then style.bg else colors.panel
	if button:IsA("TextButton") then
		button.TextColor3 = if enabled then style.text else colors.faint
	end
end

function Kit.isEnabled(button: Instance): boolean
	return not button:GetAttribute("Disabled")
end

-- A labelled on/off switch. Returns the row and a setter.
function Kit.toggle(text: string, value: boolean, onChange: (boolean) -> ()): (Frame, (boolean) -> ())
	local row = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, Theme.rowHeight) })
	Kit.label(text, { Size = UDim2.new(1, -64, 1, 0), AutomaticSize = Enum.AutomaticSize.None, Parent = row })
	local track = Kit.new("TextButton", {
		Name = "Switch",
		AutoButtonColor = false,
		Text = "",
		Size = UDim2.new(0, 48, 0, 24),
		Position = UDim2.new(1, -48, 0.5, -12),
		BorderSizePixel = 0,
		Parent = row,
	}, { Kit.corner(12) })
	local knob = Kit.new("Frame", {
		Size = UDim2.new(0, 18, 0, 18),
		BackgroundColor3 = colors.text,
		BorderSizePixel = 0,
		Parent = track,
	}, { Kit.corner(9) })
	local current = value
	local function set(v: boolean)
		current = v
		track:SetAttribute("On", v)
		track.BackgroundColor3 = if v then colors.accent else colors.stroke
		knob.Position = if v then UDim2.new(1, -21, 0.5, -9) else UDim2.new(0, 3, 0.5, -9)
	end
	set(value)
	Kit.on(track, "Activated", function()
		if track:GetAttribute("Disabled") then
			Kit.sound("ui_error")
			return
		end
		Kit.sound("ui_toggle")
		set(not current)
		onChange(current)
	end)
	return row, set
end

-- Rounds v to a multiple of step.
function Kit.snap(v: number, step: number): number
	if step <= 0 then
		return v
	end
	return math.floor(v / step + 0.5) * step
end

export type Slider = {
	frame: Frame,
	set: (number) -> (),
	get: () -> number,
	setEnabled: (boolean) -> (),
}

-- A labelled slider with -/+ buttons (precise and touch friendly).
-- onChange(value, final): final is true when a drag or step completes.
function Kit.slider(
	text: string,
	min: number,
	max: number,
	step: number,
	value: number,
	format: (number) -> string,
	onChange: (number, boolean) -> ()
): Slider
	local frame = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 52) })
	Kit.label(text, {
		Size = UDim2.new(1, -110, 0, 20),
		AutomaticSize = Enum.AutomaticSize.None,
		TextColor3 = colors.muted,
		TextSize = Theme.text.small,
		Parent = frame,
	})
	local readout = Kit.label("", {
		Name = "Value",
		Size = UDim2.new(0, 110, 0, 20),
		Position = UDim2.new(1, -110, 0, 0),
		AutomaticSize = Enum.AutomaticSize.None,
		TextXAlignment = Enum.TextXAlignment.Right,
		FontFace = Theme.fontMedium,
		Parent = frame,
	})
	local minus = Kit.new("TextButton", {
		Name = "Minus",
		Text = "-",
		FontFace = Theme.fontBold,
		TextSize = 18,
		TextColor3 = colors.text,
		BackgroundColor3 = colors.raised,
		AutoButtonColor = true,
		Size = UDim2.new(0, 26, 0, 26),
		Position = UDim2.new(0, 0, 0, 24),
		Parent = frame,
	}, { Kit.corner(6) })
	local plus = minus:Clone()
	plus.Name = "Plus"
	plus.Text = "+"
	plus.Position = UDim2.new(1, -26, 0, 24)
	plus.Parent = frame
	local track = Kit.new("TextButton", {
		Name = "Track",
		Text = "",
		AutoButtonColor = false,
		BackgroundColor3 = colors.stroke,
		BorderSizePixel = 0,
		Size = UDim2.new(1, -68, 0, 6),
		Position = UDim2.new(0, 34, 0, 34),
		Parent = frame,
	}, { Kit.corner(3) })
	local fill = Kit.new("Frame", {
		BackgroundColor3 = colors.accent,
		BorderSizePixel = 0,
		Size = UDim2.new(0, 0, 1, 0),
		Parent = track,
	}, { Kit.corner(3) })
	local knob = Kit.new("Frame", {
		BackgroundColor3 = colors.text,
		BorderSizePixel = 0,
		Size = UDim2.new(0, 16, 0, 16),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.new(0, 0, 0.5, 0),
		Parent = track,
	}, { Kit.corner(8) })

	local current = value
	local enabled = true
	local range = math.max(max - min, 1e-9)
	local function show()
		local f = math.clamp((current - min) / range, 0, 1)
		fill.Size = UDim2.new(f, 0, 1, 0)
		knob.Position = UDim2.new(f, 0, 0.5, 0)
		readout.Text = format(current)
	end
	local function set(v: number)
		current = math.clamp(Kit.snap(v, step), min, max)
		show()
	end
	local function change(v: number, final: boolean)
		if not enabled then
			return
		end
		local before = current
		set(v)
		if current ~= before or final then
			onChange(current, final)
		end
	end
	set(value)
	Kit.on(minus, "Activated", function()
		Kit.sound("ui_click")
		change(current - step, true)
	end)
	Kit.on(plus, "Activated", function()
		Kit.sound("ui_click")
		change(current + step, true)
	end)

	-- Dragging along the track (followed outside it until release).
	local function fromX(x: number)
		local ok, left, width = pcall(function()
			return track.AbsolutePosition.X, track.AbsoluteSize.X
		end)
		if ok and width > 0 then
			change(min + math.clamp((x - left) / width, 0, 1) * range, false)
		end
	end
	Kit.on(track, "InputBegan", function(input: InputObject)
		local t = input.UserInputType
		if enabled and (t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch) then
			fromX(input.Position.X)
			Kit.beginDrag(if t == Enum.UserInputType.Touch then input else nil, function(position: Vector3)
				fromX(position.X)
			end, function()
				change(current, true)
			end)
		end
	end)

	return {
		frame = frame,
		set = set,
		get = function(): number
			return current
		end,
		setEnabled = function(on: boolean)
			enabled = on
			fill.BackgroundColor3 = if on then colors.accent else colors.faint
			minus:SetAttribute("Disabled", not on)
			plus:SetAttribute("Disabled", not on)
		end,
	}
end

-- Segmented choice. options: { {value, text} }. Returns row and setter.
function Kit.choice(options: { any }, value: any, onChange: (any) -> ()): (Frame, (any) -> (), { [any]: TextButton })
	local row = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 30) })
	Kit.list("x", 4).Parent = row
	local buttons: { [any]: TextButton } = {}
	local current = value
	local function set(v: any)
		current = v
		for optionValue, button in buttons do
			local on = optionValue == v
			button.BackgroundColor3 = if on then colors.accent else colors.raised
			button.TextColor3 = if on then Color3.fromRGB(20, 14, 8) else colors.text
			button:SetAttribute("Selected", on)
		end
	end
	for i, option in options do
		local button = Kit.new("TextButton", {
			Name = "Option" .. i,
			Text = option.text,
			FontFace = Theme.fontMedium,
			TextSize = Theme.text.small,
			AutoButtonColor = true,
			BorderSizePixel = 0,
			Size = UDim2.new(0, 0, 1, 0),
			AutomaticSize = Enum.AutomaticSize.X,
			LayoutOrder = i,
			Parent = row,
		}, { Kit.corner(6), Kit.padding(0, 10) })
		buttons[option.value] = button
		Kit.on(button, "Activated", function()
			if row:GetAttribute("Disabled") then
				Kit.sound("ui_error")
				return
			end
			Kit.sound("ui_toggle")
			if current ~= option.value then
				set(option.value)
				onChange(option.value)
			end
		end)
	end
	set(value)
	return row, set, buttons
end

-- A horizontal meter. Returns frame and setter(fraction, color?).
function Kit.bar(fraction: number, color: Color3?, height: number?): (Frame, (number, Color3?) -> ())
	local frame = Kit.new("Frame", {
		BackgroundColor3 = colors.stroke,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, height or 8),
	}, { Kit.corner(4) })
	local fill = Kit.new("Frame", {
		Name = "Fill",
		BackgroundColor3 = color or colors.accent,
		BorderSizePixel = 0,
		Size = UDim2.new(0, 0, 1, 0),
		Parent = frame,
	}, { Kit.corner(4) })
	local function set(f: number, c: Color3?)
		if f ~= f then
			f = 0
		end
		fill.Size = UDim2.new(math.clamp(f, 0, 1), 0, 1, 0)
		if c then
			fill.BackgroundColor3 = c
		end
		frame:SetAttribute("Fraction", math.clamp(f, 0, 1))
	end
	set(fraction)
	return frame, set
end

-- A vertical scrolling list that grows with its content.
function Kit.scroll(props: { [string]: any }?, gap: number?): ScrollingFrame
	local frame = Kit.new("ScrollingFrame", {
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 1, 0),
		CanvasSize = UDim2.new(0, 0, 0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ScrollBarThickness = 5,
		ScrollBarImageColor3 = colors.stroke,
		VerticalScrollBarInset = Enum.ScrollBarInset.ScrollBar,
	}, { Kit.list("y", gap or Theme.gap), Kit.padding(2, 2) })
	if props then
		for key, value in props do
			(frame :: any)[key] = value
		end
	end
	return frame
end

-- Single-line text input; onCommit(text) when focus is lost with Enter or
-- by clicking away.
function Kit.textbox(text: string, placeholder: string, onCommit: (string) -> (), props: { [string]: any }?): TextBox
	local box = Kit.new("TextBox", {
		Text = text,
		PlaceholderText = placeholder,
		PlaceholderColor3 = colors.faint,
		ClearTextOnFocus = false,
		FontFace = Theme.font,
		TextSize = Theme.text.body,
		TextColor3 = colors.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		BackgroundColor3 = colors.background,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, Theme.rowHeight),
	}, { Kit.corner(6), Kit.padding(0, 10), Kit.stroke() })
	if props then
		for key, value in props do
			(box :: any)[key] = value
		end
	end
	Kit.on(box, "FocusLost", function()
		onCommit(box.Text)
	end)
	return box
end

-- Removes everything but layout objects from a container.
function Kit.clear(container: Instance)
	for _, child in container:GetChildren() do
		if
			not (
				child:IsA("UIListLayout")
				or child:IsA("UIPadding")
				or child:IsA("UIGridLayout")
				or child:IsA("UICorner")
				or child:IsA("UIStroke")
			)
		then
			Kit.forget(child)
			child:Destroy()
		end
	end
end

-- Label/value pair on one line.
function Kit.stat(name: string, value: string, color: Color3?): Frame
	local row = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 20) })
	Kit.label(name, {
		Size = UDim2.new(0.55, 0, 1, 0),
		AutomaticSize = Enum.AutomaticSize.None,
		TextColor3 = colors.muted,
		TextSize = Theme.text.small,
		Parent = row,
	})
	Kit.label(value, {
		Name = "Value",
		Size = UDim2.new(0.45, 0, 1, 0),
		Position = UDim2.new(0.55, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.None,
		TextXAlignment = Enum.TextXAlignment.Right,
		FontFace = Theme.fontMedium,
		TextColor3 = color or colors.text,
		Parent = row,
	})
	return row
end

-- A row of buttons that wraps onto further lines.
function Kit.buttonRow(buttons: { any }): Frame
	local row = Kit.new("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
	})
	Kit.new("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Wraps = true,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
		Parent = row,
	})
	for i, button in buttons do
		button.LayoutOrder = i
		button.Parent = row
	end
	return row
end

-- Status pill.
function Kit.pill(text: string, color: Color3): TextLabel
	return Kit.new("TextLabel", {
		BackgroundColor3 = color,
		BackgroundTransparency = 0.75,
		TextColor3 = color,
		FontFace = Theme.fontMedium,
		TextSize = Theme.text.small,
		Text = text,
		Size = UDim2.new(0, 0, 0, 20),
		AutomaticSize = Enum.AutomaticSize.X,
	}, { Kit.corner(10), Kit.padding(0, 8) })
end

return Kit
