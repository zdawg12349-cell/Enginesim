--!strict
-- The always-on layer of the interface:
--   * top bar: money, active build, assembly progress, current install job;
--   * next-step hint (Settings > Show hints);
--   * gauge cluster for the engine being inspected (own or visited): RPM with
--     the redline, throttle, boost, temperatures, mixture, power and the
--     limiter / launch / knock / cut / surge / overheat / oil warnings;
--   * mode buttons: inspect or walk, start / stop, engine control, and the
--     exploded, cutaway and slow-motion views (the only way to reach them on
--     touch screens and gamepads without a keyboard);
--   * touch controls in engine control: a throttle pedal (slide up to open)
--     and a launch button (hold);
--   * toasts from the server and the client.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local EngineDefinitions = require(Shared.Data.EngineDefinitions)
local Compatibility = require(Shared.Engine.Compatibility)
local Units = require(Shared.Engine.Units)
local UI = script.Parent
local Kit = require(UI.Kit)
local Theme = require(UI.Theme)
local Fmt = require(UI.Fmt)
local Panel = require(UI.Panel)
local Jobs = require(UI.Panels.Jobs)
local Dyno = require(UI.Panels.Dyno)

local colors = Theme.colors

local Hud = {}

Hud.TOAST_SECONDS = 4.5
Hud.ERROR_TOAST_SECONDS = 6.5
Hud.MAX_TOASTS = 4
Hud.REFRESH = 0.2 -- seconds between top bar / button refreshes

--------------------------------------------------------------------------------
-- Pure helpers (tested)
--------------------------------------------------------------------------------

-- Full scale of the RPM bar: the next thousand above the redline + 12 %.
function Hud.rpmScale(redline: number): number
	return math.max(1000, math.ceil(math.max(redline, 1000) * 1.12 / 1000) * 1000)
end

-- Full scale of the boost bar (kPa gauge): a quarter above the target.
function Hud.boostScale(target: number, boost: number): number
	return math.max(100, math.ceil(math.max(target * 1.25, boost) / 25) * 25)
end

export type Indicator = { key: string, text: string, color: Color3 }

-- Warning lights for a telemetry frame, in a fixed order.
function Hud.indicators(t: { [string]: any }): { Indicator }
	local out: { Indicator } = {}
	local function add(key: string, text: string, color: Color3)
		table.insert(out, { key = key, text = text, color = color })
	end
	if t.failed then
		add("failed", "FAILED", colors.danger)
	end
	if t.limiter then
		add("limiter", "LIMITER", colors.warn)
	end
	if t.launch then
		add("launch", "LAUNCH", colors.accent)
	end
	if (t.knockRetard or 0) > 0.5 or (t.knock or 0) > 0.35 then
		add("knock", "KNOCK", colors.danger)
	end
	if (t.cutFraction or 0) > 0.05 and not t.limiter and not t.launch then
		add("cut", "FUEL CUT", colors.warn)
	end
	if (t.surge or 0) > 0.3 then
		add("surge", "SURGE", colors.warn)
	end
	if (t.coolant or 0) > 108 or (t.oil or 0) > 135 then
		add("hot", "HOT", colors.danger)
	end
	if t.running and (t.rpm or 0) > 400 and (t.oilPressure or 0) < 0.6 then
		add("oil", "LOW OIL", colors.danger)
	end
	return out
end

-- Pedal travel from a pointer's Y position on the pedal (top = full).
function Hud.pedalValue(y: number, top: number, height: number): number
	if height <= 0 or y ~= y then
		return 0
	end
	return math.clamp(1 - (y - top) / height, 0, 1)
end

-- Top bar text for the own profile.
function Hud.topBar(state: any, now: number): { [string]: string }
	local out = { money = Fmt.money(state:money()), build = "No build selected", progress = "", job = "" }
	local build, engine = Panel.activeBuild(state)
	if build and engine then
		out.build = string.format("%s  ·  %s", build.name, engine.name)
		local done, total = Compatibility.progress(engine, build.installed or {})
		out.progress = string.format("%d/%d", done, total)
	end
	local current = state.jobs and state.jobs.current
	if current then
		local _, remaining = Jobs.progress(current, now)
		local queued = #(state.jobs.queued or {})
		out.job = string.format(
			"%s  %ds%s",
			Jobs.describe(current, engine),
			math.ceil(remaining),
			if queued > 0 then string.format("  (+%d)", queued) else ""
		)
	end
	return out
end

-- The next thing to do in the core loop (nil = nothing to suggest).
function Hud.hint(state: any, modes: any, touch: boolean, t: { [string]: any }?): string?
	if not state:isLoaded() then
		return nil
	end
	local build, engine = Panel.activeBuild(state)
	if not build or not engine then
		return "Open Builds to start a project on your engine stand."
	end
	if state.jobs and state.jobs.current then
		return nil
	end
	local canStart = Compatibility.canStart(engine, build.installed or {})
	if not canStart then
		local done, total = Compatibility.progress(engine, build.installed or {})
		return string.format("Open the Checklist and install the next part (%d of %d done).", done, total)
	end
	local running = t and (t.running or t.cranking)
	if state.engine and state.engine.failed then
		return "The engine has failed: open Engine to repair or rebuild it."
	end
	if not running then
		return if touch then "Tap Start to fire up the engine." else "Press Start to fire up the engine."
	end
	if not modes.engineControl then
		return if touch then "Tap Control to take the throttle." else "Press F (or Control) to take the throttle."
	end
	if touch then
		return "Slide the pedal up to rev. Hold Launch for the two-step."
	end
	return "W to rev (Shift for half), 1–9 to hold, Space for launch control. Then try the Dyno."
end

-- Label of the start button and why it cannot be pressed.
function Hud.startState(state: any, t: { [string]: any }?): (string, boolean, string?)
	local running = t ~= nil and (t.running or t.cranking)
	if running then
		local dyno = state.dyno
		if dyno and dyno.active and dyno.userId == state.userId then
			return "Stop", false, "Abort the dyno run to stop the engine."
		end
		return "Stop", true, nil
	end
	local build, engine = Panel.activeBuild(state)
	if not build or not engine then
		return "Start", false, "No build selected."
	end
	if state.engine and state.engine.failed then
		return "Start", false, "The engine has failed: repair or rebuild it."
	end
	if state.jobs and state.jobs.current then
		return "Start", false, "Wait for the installation work to finish."
	end
	local ok, missing = Compatibility.canStart(engine, build.installed or {})
	if not ok then
		return "Start", false, missing[1] or "The engine is not complete."
	end
	return "Start", true, nil
end

--------------------------------------------------------------------------------
-- Widgets
--------------------------------------------------------------------------------

local function meter(name: string, label: string, color: Color3, parent: Instance)
	local row = Kit.new("Frame", {
		Name = name,
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 16),
		Parent = parent,
	})
	Kit.label(label, {
		Size = UDim2.new(0, 64, 1, 0),
		AutomaticSize = Enum.AutomaticSize.None,
		TextSize = Theme.text.small,
		TextColor3 = colors.muted,
		Parent = row,
	})
	local track = Kit.new("Frame", {
		Name = "Track",
		BackgroundColor3 = colors.stroke,
		BorderSizePixel = 0,
		Position = UDim2.new(0, 68, 0.5, -4),
		Size = UDim2.new(1, -150, 0, 8),
		Parent = row,
	}, { Kit.corner(4) })
	local fill = Kit.new("Frame", {
		Name = "Fill",
		BackgroundColor3 = color,
		BorderSizePixel = 0,
		Size = UDim2.new(0, 0, 1, 0),
		Parent = track,
	}, { Kit.corner(4) })
	local value = Kit.label("", {
		Name = "Value",
		Position = UDim2.new(1, -78, 0, 0),
		Size = UDim2.new(0, 78, 1, 0),
		AutomaticSize = Enum.AutomaticSize.None,
		TextXAlignment = Enum.TextXAlignment.Right,
		TextSize = Theme.text.small,
		FontFace = Theme.fontMono,
		Parent = row,
	})
	return row,
		function(fraction: number, text: string, fillColor: Color3?)
			fill.Size = UDim2.new(math.clamp(fraction, 0, 1), 0, 1, 0)
			if fillColor then
				fill.BackgroundColor3 = fillColor
			end
			value.Text = text
		end
end

--------------------------------------------------------------------------------
-- Construction
--------------------------------------------------------------------------------

export type Options = {
	app: any,
	state: any,
	parent: Instance, -- the ScreenGui
	request: (string, { [string]: any }?, ((boolean, any) -> ())?) -> (),
	units: () -> string,
	touch: boolean,
	clock: (() -> number)?,
}

function Hud.new(options: Options)
	local app = options.app
	local state = options.state
	local clock = options.clock or os.clock

	local root = Kit.new("Frame", {
		Name = "Hud",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 1, 0),
		Parent = options.parent,
	})

	-- Top bar ---------------------------------------------------------------
	local top = Kit.new("Frame", {
		Name = "TopBar",
		BackgroundColor3 = colors.panel,
		BackgroundTransparency = 0.08,
		BorderSizePixel = 0,
		Position = UDim2.new(0, 84, 0, 8),
		Size = UDim2.new(0, 0, 0, 36),
		AutomaticSize = Enum.AutomaticSize.X,
		Parent = root,
	}, { Kit.corner(), Kit.padding(6, 12), Kit.list("x", 14, "center") })
	local function topLabel(name: string, color: Color3, font: Font?)
		return Kit.label("", {
			Name = name,
			Size = UDim2.new(0, 0, 1, 0),
			AutomaticSize = Enum.AutomaticSize.X,
			TextColor3 = color,
			FontFace = font or Theme.fontMedium,
			TextWrapped = false,
			Parent = top,
		})
	end
	local moneyLabel = topLabel("Money", colors.good, Theme.fontBold)
	local buildLabel = topLabel("Build", colors.text)
	local progressLabel = topLabel("Progress", colors.muted)
	local jobLabel = topLabel("Job", colors.warn)

	local hintLabel = Kit.label("", {
		Name = "Hint",
		Position = UDim2.new(0, 84, 0, 50),
		Size = UDim2.new(0, 420, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = colors.background,
		BackgroundTransparency = 0.25,
		TextColor3 = colors.muted,
		TextSize = Theme.text.small,
		Visible = false,
		Parent = root,
	})
	Kit.corner(6).Parent = hintLabel
	Kit.padding(6, 10).Parent = hintLabel

	-- Toasts ----------------------------------------------------------------
	local toastHost = Kit.new("Frame", {
		Name = "Toasts",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 52),
		Size = UDim2.new(0, 380, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		Parent = root,
	}, { Kit.list("y", 6) })
	local toasts: { { frame: Frame, expires: number } } = {}

	-- Gauges ----------------------------------------------------------------
	local gauges = Kit.new("Frame", {
		Name = "Gauges",
		BackgroundColor3 = colors.panel,
		BackgroundTransparency = 0.06,
		BorderSizePixel = 0,
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -64),
		Size = UDim2.new(0, 460, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		Visible = false,
		Parent = root,
	}, { Kit.corner(), Kit.padding(10, 12), Kit.list("y", 5) })
	local header = Kit.new("Frame", {
		Name = "Header",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 18),
		LayoutOrder = 1,
		Parent = gauges,
	})
	local titleLabel = Kit.label("", {
		Name = "Title",
		Size = UDim2.new(0.6, 0, 1, 0),
		AutomaticSize = Enum.AutomaticSize.None,
		TextSize = Theme.text.small,
		TextColor3 = colors.muted,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Parent = header,
	})
	local statusLabel = Kit.label("", {
		Name = "Status",
		Position = UDim2.new(0.6, 0, 0, 0),
		Size = UDim2.new(0.4, 0, 1, 0),
		AutomaticSize = Enum.AutomaticSize.None,
		TextXAlignment = Enum.TextXAlignment.Right,
		TextSize = Theme.text.small,
		FontFace = Theme.fontBold,
		Parent = header,
	})
	local rpmRow = Kit.new("Frame", {
		Name = "Rpm",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 34),
		LayoutOrder = 2,
		Parent = gauges,
	})
	local rpmLabel = Kit.label("0", {
		Name = "Value",
		Size = UDim2.new(0, 110, 1, 0),
		AutomaticSize = Enum.AutomaticSize.None,
		TextSize = Theme.text.big,
		FontFace = Theme.fontMono,
		Parent = rpmRow,
	})
	local rpmTrack = Kit.new("Frame", {
		Name = "Track",
		BackgroundColor3 = colors.stroke,
		BorderSizePixel = 0,
		Position = UDim2.new(0, 116, 0.5, -7),
		Size = UDim2.new(1, -116, 0, 14),
		ClipsDescendants = true,
		Parent = rpmRow,
	}, { Kit.corner(4) })
	local rpmFill = Kit.new("Frame", {
		Name = "Fill",
		BackgroundColor3 = colors.accent,
		BorderSizePixel = 0,
		Size = UDim2.new(0, 0, 1, 0),
		Parent = rpmTrack,
	})
	local redZone = Kit.new("Frame", {
		Name = "Redline",
		BackgroundColor3 = colors.danger,
		BackgroundTransparency = 0.55,
		BorderSizePixel = 0,
		Size = UDim2.new(0, 0, 1, 0),
		Parent = rpmTrack,
	})
	local meters = Kit.new("Frame", {
		Name = "Meters",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 3,
		Parent = gauges,
	}, { Kit.list("y", 3) })
	local _, setThrottle = meter("Throttle", "Throttle", colors.info, meters)
	local boostRow, setBoost = meter("Boost", "Boost", colors.boost, meters)
	local readouts = Kit.new("Frame", {
		Name = "Readouts",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 4,
		Parent = gauges,
	})
	Kit.new("UIGridLayout", {
		CellSize = UDim2.new(1 / 3, -4, 0, 30),
		CellPadding = UDim2.new(0, 6, 0, 4),
		SortOrder = Enum.SortOrder.LayoutOrder,
		Parent = readouts,
	})
	local readoutValues: { [string]: TextLabel } = {}
	for i, key in { "Power", "Torque", "Coolant", "Oil", "EGT", "Mixture" } do
		local cell = Kit.new("Frame", {
			Name = key,
			BackgroundColor3 = colors.raised,
			BorderSizePixel = 0,
			LayoutOrder = i,
			Parent = readouts,
		}, { Kit.corner(6), Kit.padding(2, 6) })
		Kit.label(key:upper(), {
			Size = UDim2.new(1, 0, 0, 11),
			AutomaticSize = Enum.AutomaticSize.None,
			TextSize = 10,
			TextColor3 = colors.faint,
			Parent = cell,
		})
		readoutValues[key] = Kit.label("—", {
			Name = "Value",
			Position = UDim2.new(0, 0, 0, 12),
			Size = UDim2.new(1, 0, 0, 14),
			AutomaticSize = Enum.AutomaticSize.None,
			TextSize = Theme.text.small,
			FontFace = Theme.fontMono,
			Parent = cell,
		})
	end
	local lights = Kit.new("Frame", {
		Name = "Lights",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 20),
		LayoutOrder = 5,
		Parent = gauges,
	}, { Kit.list("x", 4) })

	-- Mode buttons ------------------------------------------------------------
	local modes = Kit.new("Frame", {
		Name = "Modes",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -12),
		Size = UDim2.new(0, 0, 0, 40),
		AutomaticSize = Enum.AutomaticSize.X,
		Parent = root,
	}, { Kit.list("x", 6, "center") })
	local function modeButton(name: string, text: string, onClick: () -> ()): TextButton
		return Kit.button(text, onClick, "secondary", {
			Name = name,
			Size = UDim2.new(0, 0, 0, 38),
			AutomaticSize = Enum.AutomaticSize.X,
			Parent = modes,
		})
	end
	local function ownTelemetry(): { [string]: any }?
		local own = app and app.stations and app.stations:ownStation()
		return own and own.feed:get()
	end
	local inspectButton = modeButton("Inspect", "Inspect (G)", function()
		if app then
			if app.modes.inspectBay then
				app:inspect(nil)
			else
				app:inspectOwn(nil)
			end
		end
	end)
	local startButton = modeButton("Start", "Start", function()
		local t = ownTelemetry()
		local running = t ~= nil and (t.running or t.cranking)
		options.request(if running then "StopEngine" else "StartEngine", nil)
	end)
	local controlButton = modeButton("Control", "Control (F)", function()
		if app then
			app:setEngineControl(not app.modes.engineControl)
		end
	end)
	local viewButtons: { [string]: TextButton } = {}
	for _, item in { { "exploded", "Exploded (X)" }, { "cutaway", "Cutaway (C)" }, { "slowMotion", "Slow-mo (Z)" } } do
		local key = item[1]
		viewButtons[key] = modeButton("View_" .. key, item[2], function()
			if app then
				app:setViewMode(key, not app.modes[key])
			end
		end)
	end

	-- Touch controls ------------------------------------------------------------
	local touchHost = Kit.new("Frame", {
		Name = "Touch",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, -16, 1, -64),
		Size = UDim2.new(0, 190, 0, 230),
		Visible = false,
		Parent = root,
	})
	local pedal = Kit.new("TextButton", {
		Name = "Pedal",
		Text = "",
		AutoButtonColor = false,
		BackgroundColor3 = colors.raised,
		BackgroundTransparency = 0.1,
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, 0, 1, 0),
		Size = UDim2.new(0, 96, 1, 0),
		Parent = touchHost,
	}, { Kit.corner(12), Kit.stroke(colors.stroke, 2) })
	local pedalFill = Kit.new("Frame", {
		Name = "Fill",
		BackgroundColor3 = colors.accent,
		BackgroundTransparency = 0.25,
		BorderSizePixel = 0,
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 0, 1, 0),
		Size = UDim2.new(1, 0, 0, 0),
		Parent = pedal,
	}, { Kit.corner(12) })
	Kit.label("THROTTLE", {
		Name = "Caption",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 8),
		Size = UDim2.new(1, 0, 0, 14),
		AutomaticSize = Enum.AutomaticSize.None,
		TextXAlignment = Enum.TextXAlignment.Center,
		TextSize = 11,
		TextColor3 = colors.muted,
		Parent = pedal,
	})
	local launch = Kit.new("TextButton", {
		Name = "Launch",
		Text = "LAUNCH",
		FontFace = Theme.fontBold,
		TextSize = Theme.text.small,
		TextColor3 = colors.text,
		AutoButtonColor = false,
		BackgroundColor3 = colors.raised,
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 0, 1, 0),
		Size = UDim2.new(0, 80, 0, 80),
		Parent = touchHost,
	}, { Kit.corner(40), Kit.stroke(colors.accent, 2) })

	local pedalValue = 0
	local function setPedal(v: number)
		pedalValue = v
		pedalFill.Size = UDim2.new(1, 0, v, 0)
		if app and app.input then
			app.input:setTouch(v)
		end
	end
	local function pedalFromY(y: number)
		local ok, top, height = pcall(function()
			return pedal.AbsolutePosition.Y, pedal.AbsoluteSize.Y
		end)
		if ok then
			setPedal(Hud.pedalValue(y, top, height))
		end
	end
	Kit.on(pedal, "InputBegan", function(input: InputObject)
		local kind = input.UserInputType
		if kind == Enum.UserInputType.Touch or kind == Enum.UserInputType.MouseButton1 then
			pedalFromY(input.Position.Y)
			Kit.beginDrag(if kind == Enum.UserInputType.Touch then input else nil, function(position: Vector3)
				pedalFromY(position.Y)
			end, function()
				setPedal(0)
			end)
		end
	end)
	local function setLaunch(on: boolean)
		launch.BackgroundColor3 = if on then colors.accent else colors.raised
		if app and app.input then
			app.input:setLaunch(on)
		end
	end
	Kit.on(launch, "InputBegan", function(input: InputObject)
		local kind = input.UserInputType
		if kind == Enum.UserInputType.Touch or kind == Enum.UserInputType.MouseButton1 then
			setLaunch(true)
		end
	end)
	Kit.on(launch, "InputEnded", function(input: InputObject)
		local kind = input.UserInputType
		if kind == Enum.UserInputType.Touch or kind == Enum.UserInputType.MouseButton1 then
			setLaunch(false)
		end
	end)

	local self = {
		root = root,
		topBar = top,
		hint = hintLabel,
		toastHost = toastHost,
		gauges = gauges,
		modes = modes,
		touch = touchHost,
		pedal = pedal,
		launch = launch,
		buttons = {
			inspect = inspectButton,
			start = startButton,
			control = controlButton,
			views = viewButtons,
		},
		refreshClock = 0,
		compact = false,
		sheetOpen = false,
	}

	-- Adds a toast. Old ones scroll away when more than MAX_TOASTS show.
	function self.toast(kind: string, text: string)
		local color = Theme.statusColor(kind)
		local frame = Kit.new("Frame", {
			Name = "Toast",
			BackgroundColor3 = colors.panel,
			BorderSizePixel = 0,
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			LayoutOrder = math.floor(clock() * 1000) % 1e9,
			Parent = toastHost,
		}, { Kit.corner(), Kit.padding(8, 12), Kit.stroke(color, 1) })
		Kit.label(text, { TextColor3 = colors.text, TextSize = Theme.text.small, Parent = frame })
		local life = if kind == "Error" or kind == "Failure" then Hud.ERROR_TOAST_SECONDS else Hud.TOAST_SECONDS
		table.insert(toasts, { frame = frame, expires = clock() + life })
		while #toasts > Hud.MAX_TOASTS do
			local oldest = table.remove(toasts, 1)
			if oldest then
				oldest.frame:Destroy()
			end
		end
	end

	function self.toastCount(): number
		return #toasts
	end

	-- Positions for desktop vs compact (phone) and an open bottom sheet.
	function self.layout(compact: boolean, sheetOpen: boolean)
		self.compact = compact
		self.sheetOpen = sheetOpen
		top.Position = if compact then UDim2.new(0, 8, 0, 8) else UDim2.new(0, 84, 0, 8)
		hintLabel.Position = if compact then UDim2.new(0, 8, 0, 50) else UDim2.new(0, 84, 0, 50)
		hintLabel.Size = UDim2.new(0, if compact then 300 else 420, 0, 0)
		-- The compact nav bar sits along the bottom edge.
		local bottom = if compact then 64 else 0
		modes.Position = UDim2.new(0.5, 0, 1, -12 - bottom)
		gauges.Position = UDim2.new(0.5, 0, 1, -64 - bottom)
		gauges.Size = UDim2.new(0, if compact then 340 else 460, 0, 0)
		touchHost.Position = UDim2.new(1, -16, 1, -64 - bottom)
	end

	-- Updates everything from state and telemetry (called every frame; the
	-- cheap parts every frame, text and buttons at REFRESH).
	function self.step(dt: number)
		local now = clock()
		for i = #toasts, 1, -1 do
			if now >= toasts[i].expires then
				toasts[i].frame:Destroy()
				table.remove(toasts, i)
			end
		end

		local appModes = if app then app.modes else { engineControl = false }
		local inspected = app and app:inspectedStation()
		local t = if inspected then inspected.feed:get() else nil
		local ownT = ownTelemetry()

		-- Gauges for the inspected engine while it turns.
		local turning = t ~= nil and (t.running or t.cranking or (t.rpm or 0) > 30)
		gauges.Visible = turning and not (self.compact and self.sheetOpen)
		if turning and t and inspected then
			local engineId = nil
			if inspected.own then
				local build = state:activeBuild()
				engineId = build and build.engineId
			else
				local view = state.stations[inspected.userId]
				engineId = view and view.build and view.build.engineId
			end
			local engine = engineId and EngineDefinitions.byId[engineId]
			local redline = if engine then engine.redline else 7000
			local diesel = engine ~= nil and engine.fuel == "Diesel"
			local units = options.units()
			local scale = Hud.rpmScale(redline)
			local rpm = t.rpm or 0
			rpmLabel.Text = string.format("%d", math.floor(rpm / 10 + 0.5) * 10)
			rpmFill.Size = UDim2.new(math.clamp(rpm / scale, 0, 1), 0, 1, 0)
			rpmFill.BackgroundColor3 = if rpm >= redline then colors.danger else colors.accent
			redZone.Position = UDim2.new(redline / scale, 0, 0, 0)
			redZone.Size = UDim2.new(1 - redline / scale, 0, 1, 0)
			setThrottle(t.throttle or 0, Fmt.percent(t.throttle or 0))
			boostRow.Visible = t.turbos ~= nil
			if t.turbos then
				local boost = math.max(0, (t.map or Units.P_ATM) - Units.P_ATM)
				setBoost(boost / Hud.boostScale(t.boostTarget or 0, boost), Fmt.boost(boost, units))
			end
			local torque = t.torque or 0
			local hp = if rpm > 0 then Units.hpFromTorque(math.max(torque, 0), rpm) else 0
			readoutValues.Power.Text = Fmt.power(hp, units)
			readoutValues.Torque.Text = Fmt.torque(torque, units)
			readoutValues.Coolant.Text = Fmt.temp(t.coolant or 20, units)
			readoutValues.Coolant.TextColor3 = if (t.coolant or 0) > 108 then colors.danger else colors.text
			readoutValues.Oil.Text = Fmt.temp(t.oil or 20, units)
			readoutValues.EGT.Text = Fmt.temp(t.egt or 20, units)
			readoutValues.EGT.TextColor3 = if (t.egt or 0) > 950 then colors.danger else colors.text
			readoutValues.Mixture.Text = Fmt.lambda(t.lambda or 1, diesel)
			if self.refreshClock <= 0 then
				local owner = if inspected.own then "Your engine" else (inspected.name or "Visitor")
				local dyno = if inspected.own then state.dyno else nil
				local status
				if dyno and dyno.active then
					status = "DYNO  " .. (Dyno.PHASES[dyno.phase] or dyno.phase)
					statusLabel.TextColor3 = colors.accent
				elseif t.cranking then
					status = "CRANKING"
					statusLabel.TextColor3 = colors.warn
				else
					status = if t.running then "RUNNING" else "SPINNING DOWN"
					statusLabel.TextColor3 = if t.running then colors.good else colors.muted
				end
				titleLabel.Text = string.format("%s  ·  %s", owner, if engine then engine.name else "?")
				statusLabel.Text = status
				Kit.clear(lights)
				for _, light in Hud.indicators(t) do
					local pill = Kit.pill(light.text, light.color)
					pill.Name = "Light_" .. light.key
					pill.Parent = lights
				end
			end
		end

		self.refreshClock -= dt
		if self.refreshClock > 0 then
			return
		end
		self.refreshClock = Hud.REFRESH

		local bar = Hud.topBar(state, if app and app.serverNow then app.serverNow() else os.time())
		moneyLabel.Text = bar.money
		buildLabel.Text = bar.build
		progressLabel.Text = bar.progress
		progressLabel.Visible = bar.progress ~= ""
		jobLabel.Text = bar.job
		jobLabel.Visible = bar.job ~= ""

		local showHints = state:settings().showHints ~= false
		local hint = if showHints then Hud.hint(state, appModes, options.touch, ownT) else nil
		hintLabel.Text = hint or ""
		hintLabel.Visible = hint ~= nil and not (self.compact and self.sheetOpen)

		local inspecting = app ~= nil and app.modes.inspectBay ~= nil
		inspectButton.Text = if inspecting then "Walk (G)" else "Inspect (G)"
		local label, enabled, reason = Hud.startState(state, ownT)
		startButton.Text = label
		Kit.setEnabled(startButton, enabled, reason)
		local controlOn = appModes.engineControl == true
		controlButton.Text = if controlOn then "Control: ON" else "Control (F)"
		controlButton.BackgroundColor3 = if controlOn then colors.accentDark else colors.raised
		for key, button in viewButtons do
			button.Visible = inspecting
			local on = app ~= nil and app.modes[key] == true
			button.BackgroundColor3 = if on then colors.accentDark else colors.raised
		end
		modes.Visible = not (self.compact and self.sheetOpen)

		local showTouch = options.touch and controlOn and not (self.compact and self.sheetOpen)
		if touchHost.Visible and not showTouch then
			setPedal(0)
			setLaunch(false)
		end
		touchHost.Visible = showTouch
	end

	function self.pedalValue(): number
		return pedalValue
	end

	function self.destroy()
		Kit.forget(root)
		root:Destroy()
	end

	return self
end

export type Hud = typeof(Hud.new(...))

return Hud
