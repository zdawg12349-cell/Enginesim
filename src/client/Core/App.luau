--!strict
-- Composition root of the client. Owns the client state, the request
-- channel and every controller, routes the server streams into them and
-- keeps the shared "modes" the interface and the keyboard both change:
--   * inspect: orbit camera around a bay's engine (own or visited),
--   * engine control: throttle input goes to the own engine,
--   * exploded / cutaway / slow motion views of the inspected engine.

local ContextActionService = game:GetService("ContextActionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local WorkshopLayout = require(Shared.Data.WorkshopLayout)
local Signal = require(Shared.Util.Signal)

local Client = script.Parent.Parent
local ClientState = require(Client.Core.ClientState)
local Remote = require(Client.Core.Remote)
local StationController = require(Client.Controllers.StationController)
local InputController = require(Client.Controllers.InputController)
local CameraController = require(Client.Controllers.CameraController)
local EffectsController = require(Client.Controllers.EffectsController)
local AudioController = require(Client.Audio.AudioController)

local App = {}
App.__index = App

export type Options = {
	player: Player,
	remotes: any,
	parent: Instance,
	camera: Camera,
	playerGui: PlayerGui,
	serverNow: () -> number,
	isStudio: boolean?,
}

export type Modes = {
	inspectBay: number?, -- bay being orbited, nil = walking
	focusSlot: string?,
	engineControl: boolean,
	exploded: boolean,
	cutaway: boolean,
	slowMotion: boolean,
}

function App.new(options: Options)
	local player = options.player
	local remotes = options.remotes
	local state = ClientState.new(player.UserId)
	local function reducedMotion(): boolean
		return state:settings().reducedMotion == true
	end
	local remote = Remote.fromRemoteFunction(remotes.request, function(_action: string, reason: string)
		state:notify("Error", reason)
	end)
	local input = InputController.new({
		send = function(throttle: number, launch: boolean)
			remotes.unreliable.EngineInput:FireServer(throttle, launch)
		end,
	})
	local stations = StationController.new({
		state = state,
		parent = options.parent,
		serverNow = options.serverNow,
		input = function()
			return input:current()
		end,
	})
	local effects = EffectsController.new({
		stations = stations,
		parent = options.parent,
		reducedMotion = reducedMotion,
	})
	local audio = AudioController.new({
		stations = stations,
		state = state,
		camera = options.camera,
		parent = options.parent,
		isStudio = options.isStudio,
	})
	-- Set by the interface: whether a screen point is over a panel (the
	-- orbit camera ignores drags that start there).
	local guiHit: { fn: ((Vector2) -> boolean)? } = { fn = nil }
	local cameraController = CameraController.new({
		camera = options.camera,
		isOverGui = function(position: Vector2): boolean
			local check = guiHit.fn
			return check ~= nil and check(position)
		end,
		reducedMotion = reducedMotion,
	})
	local self = setmetatable({
		player = player,
		remotes = remotes,
		state = state,
		remote = remote,
		input = input,
		stations = stations,
		effects = effects,
		audio = audio,
		cameraController = cameraController,
		guiHit = guiHit,
		camera = options.camera,
		playerGui = options.playerGui,
		serverNow = options.serverNow,
		modes = {
			inspectBay = nil,
			focusSlot = nil,
			engineControl = false,
			exploded = false,
			cutaway = false,
			slowMotion = false,
		} :: Modes,
		-- (modes): any mode changed.
		ModeChanged = Signal.new(),
		-- Per-frame hooks (audio, interface): fn(dt).
		steppers = {} :: { (number) -> () },
		connections = {} :: { any },
		focusClock = 0,
	}, App)
	return self
end

export type App = typeof(App.new(...))

--------------------------------------------------------------------------------
-- Server streams
--------------------------------------------------------------------------------

function App.connect(self: App)
	self.stations:bind()
	self.effects:bind()
	self.audio:bind()
	self.cameraController:bind()
	local events = self.remotes.events
	local state = self.state
	local function on(signal: any, fn: (...any) -> ())
		table.insert(self.connections, signal:Connect(fn))
	end
	on(events.Profile.OnClientEvent, function(message)
		state:applyProfile(message)
	end)
	on(events.Station.OnClientEvent, function(message)
		state:applyStation(message)
	end)
	on(events.Dyno.OnClientEvent, function(message)
		state:applyDyno(message)
	end)
	on(events.Leaderboards.OnClientEvent, function(data)
		state:applyLeaderboards(data)
	end)
	on(events.Notify.OnClientEvent, function(message)
		state:applyNotify(message)
	end)
	on(events.EngineEvents.OnClientEvent, function(message)
		self.stations:onEvents(message)
	end)
	on(self.remotes.unreliable.EngineState.OnClientEvent, function(packet)
		self.stations:onState(packet)
	end)
	-- Leaving the own station's dyno run or engine: release the pedal.
	on(state.DynoMessage, function(message)
		if message.userId == state.userId and message.kind == "start" then
			self.input:release()
		end
	end)
end

-- Initial data in case the first profile message was missed.
function App.start(self: App)
	self:_bindShortcuts()
	task.spawn(function()
		local ok, data = self.remote:request("GetProfile")
		if ok and type(data) == "table" and not self.state:isLoaded() then
			self.state:applyProfile({ kind = "full", data = data.profile, serverTime = data.serverTime })
			if type(data.jobs) == "table" then
				self.state:applyProfile({ kind = "jobs", data = { current = data.jobs, queued = {} } })
			end
		end
		local okBoards, boards = self.remote:request("GetLeaderboards")
		if okBoards then
			self.state:applyLeaderboards(boards)
		end
	end)
end

--------------------------------------------------------------------------------
-- Modes
--------------------------------------------------------------------------------

function App.ownBay(self: App): number?
	local bay = self.player:GetAttribute("Bay")
	return if type(bay) == "number" and WorkshopLayout.BAYS[bay] then bay else nil
end

function App.inspectedStation(self: App): any?
	local bay = self.modes.inspectBay
	return if bay then self.stations:stationAtBay(bay) else nil
end

function App._setControls(self: App, enabled: boolean)
	-- Character movement off while orbiting an engine.
	local scripts = self.player:FindFirstChild("PlayerScripts")
	local module = scripts and scripts:FindFirstChild("PlayerModule")
	if module and module:IsA("ModuleScript") then
		pcall(function()
			local controls = (require :: any)(module):GetControls()
			if enabled then
				controls:Enable()
			else
				controls:Disable()
			end
		end)
	end
end

function App._applyViewModes(self: App)
	local modes = self.modes
	for _, station in self.stations.stations do
		local inspected = modes.inspectBay ~= nil and station.bay == modes.inspectBay
		station.view:setExploded(inspected and modes.exploded)
		station.view:setCutaway(inspected and modes.cutaway)
		station.view:setSlowMotion(inspected and modes.slowMotion)
		station.view:setForceNear(inspected)
	end
end

-- Frames the inspected bay's engine (or one of its slots).
function App._frame(self: App, keepAngles: boolean)
	local bay = self.modes.inspectBay
	if not bay then
		return
	end
	local station = self.stations:stationAtBay(bay)
	local focus, radius
	if station then
		focus, radius = station.view:focusOf(self.modes.focusSlot)
		if not focus then
			focus, radius = station.view:focusOf(nil)
		end
	end
	if not focus then
		focus, radius = WorkshopLayout.cameraFocus(bay), 4
	end
	local distance = math.clamp((radius or 4) * 2.6, 5, 30)
	local yaw, pitch = nil, nil
	if not keepAngles then
		-- Face the engine from the aisle side (exhaust side, toward -Z of the bay).
		local bayCf = WorkshopLayout.BAYS[bay]
		yaw = CameraController.yawToward(bayCf.LookVector - bayCf.RightVector * 0.45)
		pitch = math.rad(22)
	end
	self.cameraController:orbit(focus :: Vector3, distance, yaw, pitch, WorkshopLayout.BAYS[bay].Position.Y)
end

-- Orbit a bay (nil returns to walking). slot focuses one part.
function App.inspect(self: App, bay: number?, slot: string?)
	local modes = self.modes
	local wasInspecting = modes.inspectBay ~= nil
	local sameBay = modes.inspectBay == bay
	modes.inspectBay = bay
	modes.focusSlot = if bay then slot else nil
	if not bay then
		modes.exploded = false
		modes.cutaway = false
		modes.slowMotion = false
		self.cameraController:stopOrbit()
		self:_setControls(true)
		self:setEngineControl(false)
	else
		if not wasInspecting then
			self:_setControls(false)
		end
		self:_frame(sameBay)
	end
	self:_applyViewModes()
	self.ModeChanged:Fire(modes)
end

function App.inspectOwn(self: App, slot: string?)
	local bay = self:ownBay()
	if bay then
		self:inspect(bay, slot)
	end
end

-- Visit another player's station.
function App.visit(self: App, userId: number)
	local station = self.stations:station(userId)
	if station then
		self:inspect(station.bay, nil)
	end
end

function App.setEngineControl(self: App, on: boolean)
	-- Only the own engine, and only from its bay.
	if on and self.modes.inspectBay ~= self:ownBay() then
		self:inspectOwn(nil)
	end
	if self.modes.engineControl == on then
		return
	end
	self.modes.engineControl = on
	self.input:setEnabled(on)
	self.ModeChanged:Fire(self.modes)
end

function App.setViewMode(self: App, key: string, on: boolean)
	local modes: any = self.modes
	if key ~= "exploded" and key ~= "cutaway" and key ~= "slowMotion" then
		return
	end
	modes[key] = on
	self:_applyViewModes()
	self.ModeChanged:Fire(self.modes)
end

function App._bindShortcuts(self: App)
	ContextActionService:BindAction("WorkshopShortcuts", function(_name, inputState, input)
		if inputState ~= Enum.UserInputState.Begin then
			return Enum.ContextActionResult.Pass
		end
		local key = input.KeyCode
		if key == Enum.KeyCode.G then
			if self.modes.inspectBay then
				self:inspect(nil)
			else
				self:inspectOwn(nil)
			end
		elseif key == Enum.KeyCode.F then
			self:setEngineControl(not self.modes.engineControl)
		elseif key == Enum.KeyCode.X and self.modes.inspectBay then
			self:setViewMode("exploded", not self.modes.exploded)
		elseif key == Enum.KeyCode.C and self.modes.inspectBay then
			self:setViewMode("cutaway", not self.modes.cutaway)
		elseif key == Enum.KeyCode.Z and self.modes.inspectBay then
			self:setViewMode("slowMotion", not self.modes.slowMotion)
		else
			return Enum.ContextActionResult.Pass
		end
		return Enum.ContextActionResult.Sink
	end, false, Enum.KeyCode.G, Enum.KeyCode.F, Enum.KeyCode.X, Enum.KeyCode.C, Enum.KeyCode.Z)
end

-- Registers a per-frame hook (audio, interface).
function App.onStep(self: App, fn: (number) -> ())
	table.insert(self.steppers, fn)
end

--------------------------------------------------------------------------------
-- Frame
--------------------------------------------------------------------------------

function App.step(self: App, dt: number)
	local own = self.stations:ownStation()
	local telemetry = own and own.feed:get()
	self.input:setRunning(telemetry ~= nil and (telemetry.running or telemetry.cranking))
	self.input:step(dt)
	local focus = self.camera.CFrame.Position
	self.stations:step(dt, focus)
	self.effects:step(dt)
	self.audio:step(dt)
	local inspected = self:inspectedStation()
	-- Keep following the focused part as the engine changes (rebuilt,
	-- exploded) without overriding the player's zoom and angle.
	self.focusClock += dt
	if inspected and self.focusClock > 0.3 then
		self.focusClock = 0
		local point = inspected.view:focusOf(self.modes.focusSlot)
		if point then
			self.cameraController:setFocus(point)
		end
	end
	local shake = 0
	if inspected then
		local t = inspected.feed:get()
		if t.running then
			shake = math.clamp((t.rpm or 0) / 9000, 0, 1) * 0.5 + (if t.limiter then 0.4 else 0)
		end
	end
	self.cameraController:setShake(shake)
	self.cameraController:step(dt)
	for _, fn in self.steppers do
		fn(dt)
	end
end

return App
