--!strict
-- Root of the interface: one ScreenGui with
--   * a navigation rail of the 13 panels (left on desktop, a scrolling bar
--     along the bottom on phones) with badges for claimable rewards and the
--     install queue,
--   * the panel host (a side panel on desktop, a bottom sheet on phones),
--   * the HUD (top bar, gauges, mode buttons, touch pedal, toasts).
-- State changes are routed to the open panel when it watches them, at most
-- every REFRESH seconds and never in the middle of a drag; the scroll
-- position survives the rebuild. Requests go through the app's Remote,
-- whose failures already arrive as toasts.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Progression = require(Shared.Data.Progression)
local UI = script.Parent
local Kit = require(UI.Kit)
local Theme = require(UI.Theme)
local Panel = require(UI.Panel)
local Hud = require(UI.Hud)
local Panels = UI.Panels

local colors = Theme.colors

local Interface = {}

Interface.REFRESH = 0.15
Interface.NAV_WIDTH = 76
Interface.NAV_HEIGHT = 58

export type Section = { id: string, label: string, module: any, inspect: boolean }

-- The panels in navigation order. inspect: opening it frames the own engine.
Interface.SECTIONS = {
	{ id = "builds", label = "Builds", module = require(Panels.Builds), inspect = false },
	{ id = "engines", label = "Engines", module = require(Panels.Engines), inspect = false },
	{ id = "checklist", label = "Checklist", module = require(Panels.Checklist), inspect = true },
	{ id = "parts", label = "Parts", module = require(Panels.Parts), inspect = true },
	{ id = "jobs", label = "Queue", module = require(Panels.Jobs), inspect = true },
	{ id = "engine", label = "Engine", module = require(Panels.EngineControl), inspect = true },
	{ id = "tune", label = "Tune", module = require(Panels.Tune), inspect = true },
	{ id = "dyno", label = "Dyno", module = require(Panels.Dyno), inspect = true },
	{ id = "turbo", label = "Airflow", module = require(Panels.Airflow), inspect = true },
	{ id = "paint", label = "Paint", module = require(Panels.Paint), inspect = true },
	{ id = "boards", label = "Boards", module = require(Panels.Leaderboards), inspect = false },
	{ id = "progress", label = "Progress", module = require(Panels.Progress), inspect = false },
	{ id = "settings", label = "Settings", module = require(Panels.Settings), inspect = false },
} :: { Section }

--------------------------------------------------------------------------------
-- Pure helpers (tested)
--------------------------------------------------------------------------------

-- Phones and small windows get the compact layout.
function Interface.isCompact(viewport: Vector2): boolean
	return viewport.X < 900 or viewport.Y < 540
end

-- Interface scale for a viewport (keeps the layout inside small screens).
function Interface.scaleFor(viewport: Vector2): number
	if viewport.X <= 0 or viewport.Y <= 0 then
		return 1
	end
	if Interface.isCompact(viewport) then
		return math.clamp(math.min(viewport.Y / 520, viewport.X / 760), 0.7, 1)
	end
	return math.clamp(viewport.Y / 760, 0.85, 1)
end

function Interface.pointIn(point: Vector2, position: Vector2, size: Vector2): boolean
	return point.X >= position.X
		and point.Y >= position.Y
		and point.X <= position.X + size.X
		and point.Y <= position.Y + size.Y
end

-- Badges on the navigation: install jobs in the queue and claimable rewards.
function Interface.badges(state: any, now: number): { [string]: string }
	local out: { [string]: string } = {}
	local jobs = state.jobs
	if jobs then
		local count = (if jobs.current then 1 else 0) + #(jobs.queued or {})
		if count > 0 then
			out.jobs = tostring(count)
		end
	end
	local profile = state.profile
	if profile then
		local claimable = 0
		if Progression.dailyStatus(profile, now).canClaim then
			claimable += 1
		end
		local c = profile.challenges
		if type(c) == "table" and c.day == Progression.dayNumber(now) then
			for id, done in c.completed or {} do
				if done and not (c.claimed and c.claimed[id]) then
					claimable += 1
				end
			end
		end
		if claimable > 0 then
			out.progress = tostring(claimable)
		end
	end
	local engine = state.engine
	if engine and (engine.failed or #(engine.warnings or {}) > 0) then
		out.engine = "!"
	end
	return out
end

-- Whether a panel must refresh for a set of changed keys.
function Interface.needsRefresh(watches: { [string]: boolean }, dirty: { [string]: boolean }): boolean
	for key in dirty do
		if watches[key] then
			return true
		end
	end
	return false
end

--------------------------------------------------------------------------------
-- Construction
--------------------------------------------------------------------------------

export type Options = {
	app: any,
	parent: Instance, -- PlayerGui
	touch: boolean?,
	-- Screen size (defaults to the app camera's viewport).
	viewport: (() -> Vector2)?,
	clock: (() -> number)?,
	-- Server time for daily resets (defaults to the app's).
	serverNow: (() -> number)?,
}

function Interface.new(options: Options)
	local app = options.app
	local state = app.state
	local touch = options.touch == true
	local clock = options.clock or os.clock
	local serverNow = options.serverNow or app.serverNow or os.time
	local function viewport(): Vector2
		if options.viewport then
			return options.viewport()
		end
		local ok, size = pcall(function()
			return app.camera.ViewportSize
		end)
		return if ok and typeof(size) == "Vector2" then size else Vector2.new(1280, 720)
	end

	local gui = Kit.new("ScreenGui", {
		Name = "Workshop",
		ResetOnSpawn = false,
		IgnoreGuiInset = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = options.parent,
	})
	local scale = Kit.new("UIScale", { Scale = 1, Parent = gui })

	Kit.sound = function(region: string)
		if app.audio then
			app.audio:playUi(region)
		end
	end
	Kit.blocked = function(reason: string)
		state:notify("Info", reason)
	end

	-- Navigation -------------------------------------------------------------
	local nav = Kit.new("ScrollingFrame", {
		Name = "Nav",
		BackgroundColor3 = colors.panel,
		BackgroundTransparency = 0.04,
		BorderSizePixel = 0,
		ScrollBarThickness = 0,
		CanvasSize = UDim2.new(0, 0, 0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		Parent = gui,
	})
	local navList = Kit.list("y", 4, "center")
	navList.Parent = nav
	Kit.padding(6, 4).Parent = nav
	local navButtons: { [string]: TextButton } = {}
	local navBadges: { [string]: TextLabel } = {}

	-- Panel host ---------------------------------------------------------------
	local host = Kit.new("Frame", {
		Name = "PanelHost",
		BackgroundColor3 = colors.panel,
		BackgroundTransparency = 0.02,
		BorderSizePixel = 0,
		Visible = false,
		Parent = gui,
	}, { Kit.corner(10), Kit.stroke(colors.stroke, 1) })
	local header = Kit.new("Frame", {
		Name = "Header",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 44),
		Parent = host,
	})
	local title = Kit.label("", {
		Name = "Title",
		Position = UDim2.new(0, 14, 0, 0),
		Size = UDim2.new(1, -70, 1, 0),
		AutomaticSize = Enum.AutomaticSize.None,
		FontFace = Theme.fontBold,
		TextSize = Theme.text.title,
		Parent = header,
	})
	local content = Kit.new("Frame", {
		Name = "Content",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 10, 0, 44),
		Size = UDim2.new(1, -20, 1, -52),
		Parent = host,
	})

	local hud: Hud.Hud
	local ctx: Panel.Ctx
	local built: { [string]: Panel.Panel } = {}
	local sections: { [string]: Section } = {}
	for _, section in Interface.SECTIONS do
		sections[section.id] = section
	end
	local current: Panel.Panel? = nil
	local dirty: { [string]: boolean } = {}
	local refreshClock = 0
	local layoutClock = 0
	local badgeClock = 0
	local compact = false

	local self = {
		gui = gui,
		nav = nav,
		host = host,
		content = content,
		navButtons = navButtons,
		built = built,
	}

	local function close()
		local panel = current
		if not panel then
			return
		end
		current = nil
		if panel.closed then
			panel.closed()
		end
		panel.frame.Parent = nil
		host.Visible = false
		local button = navButtons[panel.id]
		if button then
			button.BackgroundColor3 = colors.raised
		end
		hud.layout(compact, false)
	end

	-- Rebuilds a panel, keeping its list scrolled where it was.
	local function refreshPanel(panel: Panel.Panel)
		local body = panel.frame:FindFirstChild("Body")
		local canvas = if body and body:IsA("ScrollingFrame") then body.CanvasPosition else nil
		panel.refresh()
		if body and body:IsA("ScrollingFrame") and canvas then
			body.CanvasPosition = canvas
			-- The canvas grows on the next layout pass; restore again then.
			pcall(function()
				task.defer(function()
					if body.Parent then
						body.CanvasPosition = canvas
					end
				end)
			end)
		end
	end

	local function open(id: string, args: any?)
		local section = sections[id]
		if not section then
			return
		end
		local panel = built[id]
		if not panel then
			panel = section.module.new(ctx)
			built[id] = panel
		end
		assert(panel, "panel")
		if current and current ~= panel then
			close()
		end
		local wasOpen = current == panel
		current = panel
		title.Text = panel.title
		panel.frame.Parent = content
		host.Visible = true
		for otherId, button in navButtons do
			button.BackgroundColor3 = if otherId == id then colors.accentDark else colors.raised
		end
		hud.layout(compact, true)
		if section.inspect and app.ownBay and app:ownBay() and app.modes.inspectBay ~= app:ownBay() then
			app:inspectOwn(nil)
		end
		if panel.opened and (not wasOpen or args ~= nil) then
			panel.opened(args)
		end
		refreshPanel(panel)
		dirty = {}
	end

	ctx = {
		app = app,
		state = state,
		request = function(action: string, payload: { [string]: any }?, done: ((boolean, any) -> ())?)
			app.remote:send(action, payload, function(ok: boolean, value: any)
				if done then
					done(ok, value)
				end
			end)
		end,
		open = open,
		close = close,
		sound = function(region: string)
			Kit.sound(region)
		end,
		units = function(): string
			local units = state:settings().units
			return if units == "Imperial" then "Imperial" else "Metric"
		end,
		touch = touch,
	}

	hud = Hud.new({
		app = app,
		state = state,
		parent = gui,
		request = ctx.request,
		units = ctx.units,
		touch = touch,
		clock = clock,
	})
	self.hud = hud

	for i, section in Interface.SECTIONS do
		local button = Kit.button(
			section.label,
			function()
				if current and current.id == section.id then
					close()
				else
					open(section.id)
				end
			end,
			"secondary",
			{
				Name = "Nav_" .. section.id,
				LayoutOrder = i,
				AutomaticSize = Enum.AutomaticSize.None,
				Size = UDim2.new(0, 66, 0, 40),
				TextSize = Theme.text.small,
				Parent = nav,
			}
		)
		navButtons[section.id] = button
		navBadges[section.id] = Kit.label("", {
			Name = "Badge",
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, 2, 0, -2),
			Size = UDim2.new(0, 18, 0, 16),
			AutomaticSize = Enum.AutomaticSize.None,
			TextXAlignment = Enum.TextXAlignment.Center,
			BackgroundColor3 = colors.accent,
			BackgroundTransparency = 0,
			TextColor3 = colors.background,
			FontFace = Theme.fontBold,
			TextSize = 11,
			Visible = false,
			ZIndex = 3,
			Parent = button,
		})
		Kit.corner(8).Parent = navBadges[section.id]
	end

	local closeButton = Kit.new("TextButton", {
		Name = "Close",
		Text = "✕",
		FontFace = Theme.fontBold,
		TextSize = 18,
		TextColor3 = colors.muted,
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -8, 0, 6),
		Size = UDim2.new(0, 34, 0, 34),
		Parent = header,
	})
	Kit.on(closeButton, "Activated", function()
		Kit.sound("ui_click")
		close()
	end)

	-- Desktop: rail on the left, panel on the right. Phone: bar along the
	-- bottom, panel as a sheet above it.
	function self.layout(size: Vector2)
		compact = Interface.isCompact(size)
		scale.Scale = Interface.scaleFor(size)
		if compact then
			nav.Position = UDim2.new(0, 0, 1, -Interface.NAV_HEIGHT)
			nav.Size = UDim2.new(1, 0, 0, Interface.NAV_HEIGHT)
			nav.ScrollingDirection = Enum.ScrollingDirection.X
			nav.AutomaticCanvasSize = Enum.AutomaticSize.X
			nav.ScrollBarThickness = 0
			local list = navList :: UIListLayout
			list.FillDirection = Enum.FillDirection.Horizontal
			list.VerticalAlignment = Enum.VerticalAlignment.Center
			host.Position = UDim2.new(0, 6, 0.34, 0)
			host.Size = UDim2.new(1, -12, 0.66, -Interface.NAV_HEIGHT - 6)
		else
			nav.Position = UDim2.new(0, 0, 0, 0)
			nav.Size = UDim2.new(0, Interface.NAV_WIDTH, 1, 0)
			nav.ScrollingDirection = Enum.ScrollingDirection.Y
			nav.AutomaticCanvasSize = Enum.AutomaticSize.Y
			local list = navList :: UIListLayout
			list.FillDirection = Enum.FillDirection.Vertical
			list.VerticalAlignment = Enum.VerticalAlignment.Top
			host.Position = UDim2.new(1, -Theme.panelWidth - 8, 0, 8)
			host.Size = UDim2.new(0, Theme.panelWidth, 1, -16)
		end
		hud.layout(compact, current ~= nil)
	end

	-- Whether a screen point is over the interface (the camera ignores
	-- drags that start there).
	function self.hit(point: Vector2): boolean
		local frames: { GuiObject } = { nav, hud.topBar, hud.modes }
		if host.Visible then
			table.insert(frames, host)
		end
		if hud.gauges.Visible then
			table.insert(frames, hud.gauges)
		end
		if hud.touch.Visible then
			table.insert(frames, hud.touch)
		end
		for _, frame in frames do
			local ok, inside = pcall(function()
				return frame.Visible and Interface.pointIn(point, frame.AbsolutePosition, frame.AbsoluteSize)
			end)
			if ok and inside then
				return true
			end
		end
		return false
	end
	if app.guiHit then
		app.guiHit.fn = self.hit
	end

	function self.open(id: string, args: any?)
		open(id, args)
	end
	self.close = close
	function self.current(): Panel.Panel?
		return current
	end
	self.ctx = ctx
	self.closeButton = closeButton

	-- State routing ------------------------------------------------------------
	local connections = {}
	local function mark(key: string)
		dirty[key] = true
	end
	table.insert(
		connections,
		state.Changed:Connect(function(changed: { [string]: boolean }, builds: { [string]: boolean })
			for key in changed do
				mark(key)
			end
			if next(builds) ~= nil then
				mark("builds")
			end
			badgeClock = 0
		end)
	)
	table.insert(
		connections,
		state.JobsChanged:Connect(function()
			mark("jobs")
			badgeClock = 0
		end)
	)
	table.insert(
		connections,
		state.EngineChanged:Connect(function()
			mark("engine")
			badgeClock = 0
		end)
	)
	table.insert(
		connections,
		state.DynoMessage:Connect(function(message: any)
			-- Progress samples are drawn by the dyno panel's step.
			if type(message) == "table" and message.kind ~= "progress" then
				mark("dyno")
			end
		end)
	)
	table.insert(
		connections,
		state.StationChanged:Connect(function()
			mark("stations")
		end)
	)
	table.insert(
		connections,
		state.LeaderboardsChanged:Connect(function()
			mark("leaderboards")
		end)
	)
	table.insert(
		connections,
		state.Notified:Connect(function(kind: string, text: string)
			hud.toast(kind, text)
		end)
	)

	function self.step(dt: number)
		layoutClock -= dt
		if layoutClock <= 0 then
			layoutClock = 0.5
			local size = viewport()
			if Interface.isCompact(size) ~= compact or scale.Scale ~= Interface.scaleFor(size) then
				self.layout(size)
			end
		end
		badgeClock -= dt
		if badgeClock <= 0 then
			badgeClock = 1
			local badges = Interface.badges(state, serverNow())
			for id, badge in navBadges do
				local text = badges[id]
				badge.Text = text or ""
				badge.Visible = text ~= nil
			end
		end
		local panel = current
		refreshClock -= dt
		if panel and next(dirty) ~= nil and refreshClock <= 0 and not Kit.isDragging() then
			refreshClock = Interface.REFRESH
			if Interface.needsRefresh(panel.watches, dirty) then
				refreshPanel(panel)
			end
			dirty = {}
		elseif not panel then
			dirty = {}
		end
		if panel and panel.step then
			panel.step(dt)
		end
		hud.step(dt)
	end

	function self.destroy()
		close()
		for _, connection in connections do
			connection:Disconnect()
		end
		hud.destroy()
		-- Closed panels are not in the gui: destroy them too.
		for _, panel in built do
			Kit.forget(panel.frame)
			panel.frame:Destroy()
		end
		table.clear(built)
		Kit.forget(gui)
		gui:Destroy()
		if app.guiHit and app.guiHit.fn == self.hit then
			app.guiHit.fn = nil
		end
		Kit.sound = function(_region: string) end
		Kit.blocked = function(_reason: string) end
	end

	self.layout(viewport())
	return self
end

export type Interface = typeof(Interface.new(...))

return Interface
