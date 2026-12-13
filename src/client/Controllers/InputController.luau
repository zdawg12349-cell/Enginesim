--!strict
-- Throttle and launch control for the player's own engine.
--
-- Inputs only drive the engine while engine control is on (the UI's engine
-- panel or the control toggle key); otherwise W is plain walking. Sources:
--   keyboard: W / Up = full throttle, hold Shift for half throttle,
--             1..9 set a held part-throttle, 0 releases it, Space = launch;
--   gamepad:  right trigger = analog throttle, X = launch;
--   touch:    the on-screen pedal sets an analog value (setTouch).
-- The pedal value eases at a finite rate like a real foot (and so the BOV
-- and wastegate have something to react to). The server owns everything
-- else: it rate-limits, validates and times the stream out.

local ContextActionService = game:GetService("ContextActionService")
local UserInputService = game:GetService("UserInputService")

local InputController = {}
InputController.__index = InputController

InputController.RISE_RATE = 7 -- throttle fraction per second (pedal down)
InputController.FALL_RATE = 10 -- pedal released
InputController.SEND_HZ = 20 -- while the value changes
InputController.KEEPALIVE = 0.2 -- seconds between unchanged sends
InputController.PRIORITY = 3000 -- above the character controls

export type Sources = {
	key: number, -- 0, 0.5 or 1 from W/Up(+Shift)
	hold: number, -- number-key held throttle
	trigger: number, -- gamepad analog
	touch: number, -- on-screen pedal
	launch: boolean,
}

export type Pedal = {
	value: number,
	launch: boolean,
	lastSent: number,
	sentValue: number,
	sentLaunch: boolean,
}

-- Pure pedal logic (unit tested). Target is the strongest active source.
function InputController.target(sources: Sources): number
	return math.clamp(math.max(sources.key, sources.hold, sources.trigger, sources.touch), 0, 1)
end

function InputController.advance(value: number, target: number, dt: number): number
	if target > value then
		return math.min(target, value + InputController.RISE_RATE * dt)
	end
	return math.max(target, value - InputController.FALL_RATE * dt)
end

-- Whether a new value should go to the server now.
function InputController.shouldSend(pedal: Pedal, now: number, running: boolean): boolean
	local since = now - pedal.lastSent
	local changed = math.abs(pedal.value - pedal.sentValue) > 0.004 or pedal.launch ~= pedal.sentLaunch
	if changed then
		return since >= 1 / InputController.SEND_HZ
	end
	-- Keep the server's input timeout from closing the throttle while held,
	-- and send the final zero once after release.
	return running and (pedal.value > 0 or pedal.launch) and since >= InputController.KEEPALIVE
end

export type Options = {
	send: (throttle: number, launch: boolean) -> (),
	clock: (() -> number)?,
}

function InputController.new(options: Options)
	local self = setmetatable({
		send = options.send,
		clock = options.clock or os.clock,
		enabled = false,
		sources = { key = 0, hold = 0, trigger = 0, touch = 0, launch = false } :: Sources,
		keys = { w = false, up = false, shift = false, space = false, gamepadLaunch = false },
		pedal = { value = 0, launch = false, lastSent = -math.huge, sentValue = 0, sentLaunch = false } :: Pedal,
		output = { throttle = 0, launch = false },
		running = false,
		bound = false,
		connections = {} :: { RBXScriptConnection },
	}, InputController)
	return self
end

export type Controller = typeof(InputController.new(...))

local THROTTLE_ACTION = "EngineThrottle"
local LAUNCH_ACTION = "EngineLaunch"
local HOLD_ACTION = "EngineHold"

local HOLD_KEYS: { [Enum.KeyCode]: number } = {
	[Enum.KeyCode.One] = 0.1,
	[Enum.KeyCode.Two] = 0.2,
	[Enum.KeyCode.Three] = 0.3,
	[Enum.KeyCode.Four] = 0.4,
	[Enum.KeyCode.Five] = 0.5,
	[Enum.KeyCode.Six] = 0.6,
	[Enum.KeyCode.Seven] = 0.7,
	[Enum.KeyCode.Eight] = 0.8,
	[Enum.KeyCode.Nine] = 0.9,
	[Enum.KeyCode.Zero] = 0,
}

function InputController._refreshKey(self: Controller)
	local keys = self.keys
	local pressed = keys.w or keys.up
	local shift = UserInputService:IsKeyDown(Enum.KeyCode.LeftShift)
		or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)
	self.sources.key = if pressed then (if shift then 0.5 else 1) else 0
	self.sources.launch = keys.space or keys.gamepadLaunch
end

function InputController._bind(self: Controller)
	if self.bound then
		return
	end
	self.bound = true
	ContextActionService:BindActionAtPriority(THROTTLE_ACTION, function(_name, inputState, input)
		local down = inputState == Enum.UserInputState.Begin or inputState == Enum.UserInputState.Change
		if input.KeyCode == Enum.KeyCode.ButtonR2 then
			self.sources.trigger = if inputState == Enum.UserInputState.End
				then 0
				else math.clamp(input.Position.Z, 0, 1)
		elseif input.KeyCode == Enum.KeyCode.W then
			self.keys.w = down
		elseif input.KeyCode == Enum.KeyCode.Up then
			self.keys.up = down
		end
		self:_refreshKey()
		return Enum.ContextActionResult.Sink
	end, false, InputController.PRIORITY, Enum.KeyCode.W, Enum.KeyCode.Up, Enum.KeyCode.ButtonR2)
	ContextActionService:BindActionAtPriority(LAUNCH_ACTION, function(_name, inputState, input)
		local down = inputState == Enum.UserInputState.Begin
		if input.KeyCode == Enum.KeyCode.Space then
			self.keys.space = down
		else
			self.keys.gamepadLaunch = down
		end
		self:_refreshKey()
		return Enum.ContextActionResult.Sink
	end, false, InputController.PRIORITY, Enum.KeyCode.Space, Enum.KeyCode.ButtonX)
	local holdKeys = {}
	for key in HOLD_KEYS do
		table.insert(holdKeys, key)
	end
	ContextActionService:BindActionAtPriority(HOLD_ACTION, function(_name, inputState, input)
		if inputState == Enum.UserInputState.Begin then
			local value = HOLD_KEYS[input.KeyCode]
			if value then
				self.sources.hold = value
			end
		end
		return Enum.ContextActionResult.Sink
	end, false, InputController.PRIORITY, table.unpack(holdKeys))
	-- Shift changes W between half and full while held.
	table.insert(
		self.connections,
		UserInputService.InputBegan:Connect(function(input)
			if input.KeyCode == Enum.KeyCode.LeftShift or input.KeyCode == Enum.KeyCode.RightShift then
				self:_refreshKey()
			end
		end)
	)
	table.insert(
		self.connections,
		UserInputService.InputEnded:Connect(function(input)
			if input.KeyCode == Enum.KeyCode.LeftShift or input.KeyCode == Enum.KeyCode.RightShift then
				self:_refreshKey()
			end
		end)
	)
end

function InputController._unbind(self: Controller)
	if not self.bound then
		return
	end
	self.bound = false
	ContextActionService:UnbindAction(THROTTLE_ACTION)
	ContextActionService:UnbindAction(LAUNCH_ACTION)
	ContextActionService:UnbindAction(HOLD_ACTION)
	for _, connection in self.connections do
		connection:Disconnect()
	end
	table.clear(self.connections)
end

-- Turns engine control on or off. Off releases everything.
function InputController.setEnabled(self: Controller, on: boolean)
	if self.enabled == on then
		return
	end
	self.enabled = on
	if on then
		self:_bind()
	else
		self:_unbind()
		self:release()
	end
end

-- Releases every source (pedal returns to idle).
function InputController.release(self: Controller)
	self.sources.key = 0
	self.sources.hold = 0
	self.sources.trigger = 0
	self.sources.touch = 0
	self.sources.launch = false
	self.keys.w = false
	self.keys.up = false
	self.keys.space = false
	self.keys.gamepadLaunch = false
end

-- On-screen pedal (0..1) and launch button.
function InputController.setTouch(self: Controller, value: number)
	if self.enabled and value == value then
		self.sources.touch = math.clamp(value, 0, 1)
	end
end

function InputController.setLaunch(self: Controller, on: boolean)
	if self.enabled then
		self.keys.space = on
		self:_refreshKey()
	end
end

function InputController.setHold(self: Controller, value: number)
	if self.enabled and value == value then
		self.sources.hold = math.clamp(value, 0, 1)
	end
end

-- Whether the own engine is turning (keep-alive sends only then).
function InputController.setRunning(self: Controller, running: boolean)
	self.running = running
end

function InputController.step(self: Controller, dt: number)
	local pedal = self.pedal
	local target = if self.enabled then InputController.target(self.sources) else 0
	pedal.value = InputController.advance(pedal.value, target, dt)
	pedal.launch = self.enabled and self.sources.launch
	local now = self.clock()
	if InputController.shouldSend(pedal, now, self.running) then
		pedal.lastSent = now
		pedal.sentValue = pedal.value
		pedal.sentLaunch = pedal.launch
		self.send(pedal.value, pedal.launch)
	end
end

-- Current pedal for local prediction and the HUD.
function InputController.current(self: Controller): { throttle: number, launch: boolean }
	local output = self.output
	output.throttle = self.pedal.value
	output.launch = self.pedal.launch
	return output
end

function InputController.destroy(self: Controller)
	self:_unbind()
end

return InputController
