--!strict
-- Orbit camera for inspecting an engine on its stand. While orbiting, the
-- camera circles a focus point: drag (right mouse, or left mouse / one finger
-- on empty screen) to rotate, wheel / pinch / D-pad to zoom, right stick to
-- rotate on a gamepad. Focus moves smoothly between targets (a whole engine,
-- one part, another player's bay). Leaving orbit returns the normal
-- character camera.

local UserInputService = game:GetService("UserInputService")

local CameraController = {}
CameraController.__index = CameraController

CameraController.MIN_DISTANCE = 3
CameraController.MAX_DISTANCE = 45
CameraController.MIN_PITCH = math.rad(-75)
CameraController.MAX_PITCH = math.rad(80)
CameraController.FLOOR_CLEARANCE = 0.6
CameraController.DRAG_SPEED = math.rad(0.35) -- per pixel
CameraController.STICK_SPEED = math.rad(140) -- per second at full deflection
CameraController.FOLLOW = 10 -- 1/s easing toward the target

-- Camera CFrame for an orbit (pure). yaw 0 looks along -Z of `frame`.
function CameraController.orbitCFrame(
	focus: Vector3,
	yaw: number,
	pitch: number,
	distance: number,
	floorY: number?
): CFrame
	local direction = Vector3.new(math.sin(yaw) * math.cos(pitch), math.sin(pitch), math.cos(yaw) * math.cos(pitch))
	local position = focus + direction * distance
	if floorY and position.Y < floorY + CameraController.FLOOR_CLEARANCE then
		position = Vector3.new(position.X, floorY + CameraController.FLOOR_CLEARANCE, position.Z)
	end
	return CFrame.lookAt(position, focus)
end

-- Yaw (about +Y) that puts the camera on the side a direction points to.
function CameraController.yawToward(direction: Vector3): number
	return math.atan2(direction.X, direction.Z)
end

export type Options = {
	camera: Camera,
	isOverGui: ((Vector2) -> boolean)?,
	reducedMotion: (() -> boolean)?,
}

function CameraController.new(options: Options)
	local self = setmetatable({
		camera = options.camera,
		isOverGui = options.isOverGui,
		reducedMotion = options.reducedMotion,
		orbiting = false,
		focus = Vector3.zero,
		focusGoal = Vector3.zero,
		yaw = 0,
		yawGoal = 0,
		pitch = math.rad(20),
		pitchGoal = math.rad(20),
		distance = 16,
		distanceGoal = 16,
		floorY = 0 :: number?,
		dragging = false,
		dragInput = nil :: InputObject?,
		pinchStart = nil :: number?,
		pinchDistance = 16,
		stick = Vector2.zero,
		zoomHeld = 0,
		shake = 0,
		shakeClock = 0,
		connections = {} :: { RBXScriptConnection },
		savedType = Enum.CameraType.Custom,
	}, CameraController)
	return self
end

export type Controller = typeof(CameraController.new(...))

function CameraController._overGui(self: Controller, position: Vector3): boolean
	local check = self.isOverGui
	return check ~= nil and check(Vector2.new(position.X, position.Y))
end

function CameraController.rotateBy(self: Controller, dx: number, dy: number)
	self.yawGoal -= dx * CameraController.DRAG_SPEED
	self.pitchGoal = math.clamp(
		self.pitchGoal + dy * CameraController.DRAG_SPEED,
		CameraController.MIN_PITCH,
		CameraController.MAX_PITCH
	)
end

-- Zoom by a fraction of the current distance (positive = out).
function CameraController.zoomBy(self: Controller, fraction: number)
	self.distanceGoal =
		math.clamp(self.distanceGoal * (1 + fraction), CameraController.MIN_DISTANCE, CameraController.MAX_DISTANCE)
end

-- Starts (or retargets) the orbit. yaw/pitch nil keep the current angles.
function CameraController.orbit(
	self: Controller,
	focus: Vector3,
	distance: number?,
	yaw: number?,
	pitch: number?,
	floorY: number?
)
	if not self.orbiting then
		self.orbiting = true
		self.savedType = self.camera.CameraType
		self.camera.CameraType = Enum.CameraType.Scriptable
		-- Start the ease from where the camera is now.
		local current = self.camera.CFrame
		local offset = current.Position - focus
		local d = offset.Magnitude
		if d > 0.01 then
			self.focus = focus
			self.distance = math.clamp(d, CameraController.MIN_DISTANCE, CameraController.MAX_DISTANCE)
			self.yaw = math.atan2(offset.X, offset.Z)
			self.pitch = math.clamp(math.asin(offset.Y / d), CameraController.MIN_PITCH, CameraController.MAX_PITCH)
		end
	end
	self.focusGoal = focus
	if distance then
		self.distanceGoal = math.clamp(distance, CameraController.MIN_DISTANCE, CameraController.MAX_DISTANCE)
	end
	if yaw then
		-- Turn the short way round.
		local delta = (yaw - self.yawGoal + math.pi) % (2 * math.pi) - math.pi
		self.yawGoal += delta
	end
	if pitch then
		self.pitchGoal = math.clamp(pitch, CameraController.MIN_PITCH, CameraController.MAX_PITCH)
	end
	self.floorY = floorY
end

-- Moves the orbit centre only (keeps distance and angles).
function CameraController.setFocus(self: Controller, focus: Vector3)
	self.focusGoal = focus
end

function CameraController.stopOrbit(self: Controller)
	if not self.orbiting then
		return
	end
	self.orbiting = false
	self.dragging = false
	self.dragInput = nil
	self.camera.CameraType = if self.savedType == Enum.CameraType.Scriptable
		then Enum.CameraType.Custom
		else self.savedType
end

function CameraController.isOrbiting(self: Controller): boolean
	return self.orbiting
end

-- Vibration of a nearby running engine (0..1); ignored with reduced motion.
function CameraController.setShake(self: Controller, amount: number)
	self.shake = math.clamp(amount, 0, 1)
end

function CameraController.step(self: Controller, dt: number)
	if not self.orbiting then
		return
	end
	if self.stick ~= Vector2.zero then
		self.yawGoal -= self.stick.X * CameraController.STICK_SPEED * dt
		self.pitchGoal = math.clamp(
			self.pitchGoal - self.stick.Y * CameraController.STICK_SPEED * dt,
			CameraController.MIN_PITCH,
			CameraController.MAX_PITCH
		)
	end
	if self.zoomHeld ~= 0 then
		self:zoomBy(self.zoomHeld * 1.2 * dt)
	end
	local k = 1 - math.exp(-CameraController.FOLLOW * dt)
	self.focus = self.focus:Lerp(self.focusGoal, k)
	self.yaw += (self.yawGoal - self.yaw) * k
	self.pitch += (self.pitchGoal - self.pitch) * k
	self.distance += (self.distanceGoal - self.distance) * k
	local cf = CameraController.orbitCFrame(self.focus, self.yaw, self.pitch, self.distance, self.floorY)
	local reduced = self.reducedMotion and self.reducedMotion()
	if self.shake > 0.01 and not reduced then
		self.shakeClock += dt
		local t = self.shakeClock
		local a = self.shake * 0.012
		cf = cf * CFrame.Angles(math.sin(t * 61) * a, math.sin(t * 47 + 1.3) * a, 0)
	end
	self.camera.CFrame = cf
	self.camera.Focus = CFrame.new(self.focus)
end

function CameraController.destroy(self: Controller)
	self:stopOrbit()
	for _, connection in self.connections do
		connection:Disconnect()
	end
	table.clear(self.connections)
end

-- Starts listening to drag, zoom, pinch and gamepad input.
function CameraController.bind(self: Controller)
	local function began(input: InputObject, processed: boolean)
		if not self.orbiting then
			return
		end
		local kind = input.UserInputType
		if kind == Enum.UserInputType.MouseButton2 then
			self.dragging = true
			self.dragInput = input
		elseif
			(kind == Enum.UserInputType.MouseButton1 or kind == Enum.UserInputType.Touch)
			and not processed
			and not self:_overGui(input.Position)
		then
			if not self.dragInput then
				self.dragging = true
				self.dragInput = input
			end
		elseif input.KeyCode == Enum.KeyCode.DPadUp then
			self.zoomHeld = -1
		elseif input.KeyCode == Enum.KeyCode.DPadDown then
			self.zoomHeld = 1
		end
	end
	local function ended(input: InputObject)
		if input == self.dragInput or input.UserInputType == Enum.UserInputType.MouseButton2 then
			self.dragging = false
			self.dragInput = nil
		elseif input.KeyCode == Enum.KeyCode.DPadUp or input.KeyCode == Enum.KeyCode.DPadDown then
			self.zoomHeld = 0
		elseif input.KeyCode == Enum.KeyCode.Thumbstick2 then
			self.stick = Vector2.zero
		end
	end
	local function changed(input: InputObject, processed: boolean)
		if not self.orbiting then
			return
		end
		local kind = input.UserInputType
		if kind == Enum.UserInputType.MouseWheel then
			if not processed then
				self:zoomBy(-input.Position.Z * 0.12)
			end
		elseif
			(kind == Enum.UserInputType.MouseMovement and self.dragging and self.dragInput ~= nil)
			or (kind == Enum.UserInputType.Touch and input == self.dragInput and self.pinchStart == nil)
		then
			self:rotateBy(input.Delta.X, input.Delta.Y)
		elseif input.KeyCode == Enum.KeyCode.Thumbstick2 then
			local v = Vector2.new(input.Position.X, input.Position.Y)
			self.stick = if v.Magnitude > 0.15 then v else Vector2.zero
		end
	end
	table.insert(self.connections, UserInputService.InputBegan:Connect(began))
	table.insert(self.connections, UserInputService.InputEnded:Connect(ended))
	table.insert(self.connections, UserInputService.InputChanged:Connect(changed))
	table.insert(
		self.connections,
		UserInputService.TouchPinch:Connect(function(_positions, scale, _velocity, state, processed)
			if not self.orbiting or processed then
				return
			end
			if state == Enum.UserInputState.Begin then
				self.pinchStart = self.distanceGoal
			elseif state == Enum.UserInputState.Change and self.pinchStart then
				self.distanceGoal = math.clamp(
					(self.pinchStart :: number) / math.max(scale, 0.05),
					CameraController.MIN_DISTANCE,
					CameraController.MAX_DISTANCE
				)
			else
				self.pinchStart = nil
			end
		end)
	)
end

return CameraController
