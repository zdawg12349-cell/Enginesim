--!strict
-- Visual effects driven by the engine state and the server's engine events:
--   * exhaust flames for overrun pops and anti-lag / two-step bangs,
--   * exhaust smoke from the mixture (black diesel smoke when over-fuelled,
--     grey when a petrol engine runs very rich, white vapour when cold),
--   * coolant steam when the engine overheats,
--   * sparks and oil smoke when a component fails.
-- Everything is built from plain parts and Roblox's built-in Smoke effect,
-- so no texture or other asset is needed.

local EffectsController = {}
EffectsController.__index = EffectsController

EffectsController.MAX_TIPS = 4
EffectsController.MAX_FLAMES = 24
EffectsController.MAX_SPARKS = 48
EffectsController.FLAME_TIME = 0.14
EffectsController.POP_FLAME_TIME = 0.06
EffectsController.SPARK_TIME = 0.7
EffectsController.START_PUFF = 1.4

local FLAME_CORE = Color3.fromRGB(255, 196, 96)
local FLAME_OUTER = Color3.fromRGB(255, 110, 40)
local FLAME_LEAN = Color3.fromRGB(110, 150, 255)
local SPARK = Color3.fromRGB(255, 210, 120)

-- Smoke opacity/colour from the mixture (pure, unit tested).
-- Returns opacity 0..1 and a colour.
function EffectsController.exhaustSmoke(telemetry: { [string]: any }, diesel: boolean): (number, Color3)
	if not telemetry.running and not telemetry.cranking then
		return 0, Color3.new(1, 1, 1)
	end
	local lambda = telemetry.lambda or 1
	local load = math.clamp(telemetry.loadFraction or telemetry.throttle or 0, 0, 1)
	local rpm = telemetry.rpm or 0
	local flow = math.clamp(0.25 + rpm / 5000, 0.25, 1.4)
	if diesel then
		-- Diesels smoke when the fuel outruns the air (low boost, big step).
		local rich = math.clamp((1.35 - lambda) / 0.3, 0, 1)
		local opacity = rich * (0.25 + 0.75 * load) * 0.6 * flow
		if opacity > 0.02 then
			return math.min(opacity, 0.75), Color3.fromRGB(28, 28, 30)
		end
	else
		local rich = math.clamp((0.82 - lambda) / 0.15, 0, 1)
		local opacity = rich * 0.35 * flow
		if opacity > 0.02 then
			return opacity, Color3.fromRGB(90, 92, 96)
		end
	end
	-- Cold engine: condensation vapour.
	local coolant = telemetry.coolant or 80
	if coolant < 45 then
		return math.clamp((45 - coolant) / 25, 0, 1) * 0.18, Color3.fromRGB(235, 236, 240)
	end
	return 0, Color3.new(1, 1, 1)
end

-- Steam from the cooling system (0..1).
function EffectsController.steam(telemetry: { [string]: any }): number
	local coolant = telemetry.coolant or 0
	return math.clamp((coolant - 112) / 14, 0, 1)
end

type Flame = {
	parts: { BasePart },
	light: PointLight,
	age: number,
	life: number,
	size: number,
	cf: CFrame,
	inUse: boolean,
}
type Spark = { part: BasePart, velocity: Vector3, age: number, inUse: boolean }
type StationFx = {
	smoke: { [string]: Smoke? },
	steam: Smoke?,
	failureSmoke: number,
	puff: number,
}

export type Options = {
	stations: any, -- StationController
	parent: Instance,
	reducedMotion: (() -> boolean)?,
}

function EffectsController.new(options: Options)
	local folder = Instance.new("Folder")
	folder.Name = "EngineEffects"
	folder.Parent = options.parent
	local self = setmetatable({
		stations = options.stations,
		folder = folder,
		reducedMotion = options.reducedMotion,
		flames = {} :: { Flame },
		sparks = {} :: { Spark },
		fx = {} :: { [number]: StationFx },
		connections = {} :: { any },
	}, EffectsController)
	return self
end

export type Controller = typeof(EffectsController.new(...))

--------------------------------------------------------------------------------
-- Flames
--------------------------------------------------------------------------------

local function neon(parent: Instance, color: Color3, transparency: number): BasePart
	local p = Instance.new("Part")
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	p.Material = Enum.Material.Neon
	p.Shape = Enum.PartType.Cylinder
	p.Color = color
	p.Transparency = 1
	p:SetAttribute("BaseTransparency", transparency)
	p.Size = Vector3.new(0.1, 0.1, 0.1)
	p.Parent = parent
	return p
end

function EffectsController._flame(self: Controller): Flame?
	for _, flame in self.flames do
		if not flame.inUse then
			return flame
		end
	end
	if #self.flames >= EffectsController.MAX_FLAMES then
		return nil
	end
	local parts: { BasePart } = {
		neon(self.folder, FLAME_CORE, 0.05),
		neon(self.folder, FLAME_OUTER, 0.3),
		neon(self.folder, FLAME_LEAN, 0.55),
	}
	local light = Instance.new("PointLight")
	light.Color = FLAME_OUTER
	light.Range = 10
	light.Brightness = 0
	light.Shadows = false
	light.Parent = parts[1]
	local flame: Flame = {
		parts = parts,
		light = light,
		age = 0,
		life = 0,
		size = 1,
		cf = CFrame.new(),
		inUse = false,
	}
	table.insert(self.flames, flame)
	return flame
end

-- A flame out of an exhaust tip (cf: tip, LookVector out of the pipe).
function EffectsController.spawnFlame(self: Controller, cf: CFrame, size: number, life: number)
	local flame = self:_flame()
	if not flame then
		return
	end
	flame.inUse = true
	flame.age = 0
	flame.life = life
	flame.size = size
	flame.cf = cf
end

local function poseFlame(flame: Flame, t: number)
	-- Fast bloom, then the flame shortens and fades from the base outward.
	local grow = math.min(1, t / 0.25)
	local fade = math.clamp((t - 0.35) / 0.65, 0, 1)
	local length = flame.size * (0.5 + 1.1 * grow) * (1 - 0.4 * fade)
	local width = flame.size * 0.32 * (1 - 0.3 * fade)
	local axisTurn = CFrame.Angles(0, math.rad(90), 0) -- cylinder axis is X
	for i, part in flame.parts do
		local share = ({ 0.55, 0.8, 1 })[i]
		local w = width * ({ 0.55, 0.85, 1.05 })[i]
		local l = length * share
		part.Size = Vector3.new(l, w, w)
		part.CFrame = flame.cf * CFrame.new(0, 0, -l / 2) * axisTurn
		local base = part:GetAttribute("BaseTransparency")
		local b = if type(base) == "number" then base else 0
		part.Transparency = b + (1 - b) * fade
	end
	flame.light.Brightness = 4 * flame.size * (1 - fade)
end

--------------------------------------------------------------------------------
-- Sparks
--------------------------------------------------------------------------------

function EffectsController.spawnSparks(self: Controller, origin: Vector3, count: number)
	for _ = 1, count do
		local spark: Spark? = nil
		for _, s in self.sparks do
			if not s.inUse then
				spark = s
				break
			end
		end
		if not spark and #self.sparks < EffectsController.MAX_SPARKS then
			local p = Instance.new("Part")
			p.Anchored = true
			p.CanCollide = false
			p.CanQuery = false
			p.CanTouch = false
			p.CastShadow = false
			p.Material = Enum.Material.Neon
			p.Color = SPARK
			p.Size = Vector3.new(0.05, 0.05, 0.22)
			p.Transparency = 1
			p.Parent = self.folder
			local created: Spark = { part = p, velocity = Vector3.zero, age = 0, inUse = false }
			table.insert(self.sparks, created)
			spark = created
		end
		if spark then
			local theta = math.random() * math.pi * 2
			local up = 0.4 + math.random() * 0.8
			spark.velocity = Vector3.new(math.cos(theta), up, math.sin(theta)) * (8 + math.random() * 10)
			spark.age = 0
			spark.inUse = true
			spark.part.CFrame = CFrame.new(origin)
			spark.part.Transparency = 0
		end
	end
end

--------------------------------------------------------------------------------
-- Events
--------------------------------------------------------------------------------

local function tipCFrames(view: any): { CFrame }
	local list = {}
	for i = 1, EffectsController.MAX_TIPS do
		local cf = view:anchorWorld("ExhaustTip" .. i)
		if cf then
			table.insert(list, cf)
		end
	end
	return list
end

function EffectsController._onEvent(self: Controller, userId: number, event: any, station: any)
	local view = station.view
	local kind = event.t
	if kind == "Bang" or kind == "Pop" then
		local tips = tipCFrames(view)
		if #tips == 0 then
			return
		end
		local intensity = math.clamp(tonumber(event.i) or 0.5, 0.1, 1.5)
		if kind == "Bang" and event.flame then
			for _, cf in tips do
				self:spawnFlame(cf, 0.9 + 0.8 * intensity, EffectsController.FLAME_TIME * (0.8 + intensity * 0.4))
			end
		elseif kind == "Pop" and intensity > 0.6 then
			-- Only the hotter overrun pops show a lick of flame.
			local cf = tips[math.random(1, #tips)]
			self:spawnFlame(cf, 0.35 + 0.3 * intensity, EffectsController.POP_FLAME_TIME)
		end
	elseif kind == "Failure" then
		local fx = self:_station(userId)
		fx.failureSmoke = 8
		local cf = view:anchorWorld("Thermostat") or view.mount
		self:spawnSparks(cf.Position, if self.reducedMotion and self.reducedMotion() then 8 else 22)
	elseif kind == "Start" then
		local engine = view.engine
		if engine and engine.fuel == "Diesel" then
			-- A diesel clears its throat on start-up.
			self:_station(userId).puff = EffectsController.START_PUFF
		end
	end
end

--------------------------------------------------------------------------------
-- Per-station smoke
--------------------------------------------------------------------------------

function EffectsController._station(self: Controller, userId: number): StationFx
	local fx = self.fx[userId]
	if not fx then
		fx = { smoke = {}, steam = nil, failureSmoke = 0, puff = 0 }
		self.fx[userId] = fx
	end
	return fx :: StationFx
end

function EffectsController._dropStation(self: Controller, userId: number)
	local fx = self.fx[userId]
	if not fx then
		return
	end
	for _, smoke in fx.smoke do
		if smoke then
			smoke:Destroy()
		end
	end
	if fx.steam then
		fx.steam:Destroy()
	end
	self.fx[userId] = nil
end

local function ensureSmoke(existing: Smoke?, attachment: Attachment?): Smoke?
	if not attachment then
		if existing then
			existing:Destroy()
		end
		return nil
	end
	if existing and existing.Parent == attachment then
		return existing
	end
	if existing then
		existing:Destroy()
	end
	local smoke = Instance.new("Smoke")
	smoke.Enabled = false
	smoke.Size = 0.6
	smoke.RiseVelocity = 2.5
	smoke.TimeScale = 1
	smoke.Opacity = 0
	smoke.Parent = attachment
	return smoke
end

function EffectsController._updateSmoke(self: Controller, userId: number, station: any, dt: number)
	local view = station.view
	local telemetry = station.feed:get()
	local fx = self:_station(userId)
	local engine = view.engine
	local diesel = engine ~= nil and engine.fuel == "Diesel"
	local opacity, color = EffectsController.exhaustSmoke(telemetry, diesel)
	if fx.puff > 0 then
		fx.puff = math.max(0, fx.puff - dt)
		local puff = 0.55 * fx.puff / EffectsController.START_PUFF
		if puff > opacity then
			opacity, color = puff, Color3.fromRGB(60, 60, 64)
		end
	end
	if fx.failureSmoke > 0 then
		fx.failureSmoke = math.max(0, fx.failureSmoke - dt)
		opacity = math.max(opacity, 0.45 * math.min(1, fx.failureSmoke / 3))
		color = Color3.fromRGB(120, 124, 140)
	end
	for i = 1, EffectsController.MAX_TIPS do
		local name = "ExhaustTip" .. i
		local smoke = ensureSmoke(fx.smoke[name], view:attachment(name))
		fx.smoke[name] = smoke
		if smoke then
			smoke.Enabled = opacity > 0.02
			smoke.Opacity = opacity
			smoke.Color = color
			smoke.Size = 0.4 + 0.8 * math.clamp((telemetry.rpm or 0) / 6000, 0, 1)
		end
	end
	local steamAmount = EffectsController.steam(telemetry)
	local steam = ensureSmoke(fx.steam, view:attachment("Thermostat"))
	fx.steam = steam
	if steam then
		steam.Enabled = steamAmount > 0.02
		steam.Opacity = steamAmount * 0.5
		steam.Color = Color3.fromRGB(240, 242, 245)
		steam.RiseVelocity = 4
		steam.Size = 0.8
	end
end

--------------------------------------------------------------------------------
-- Frame update
--------------------------------------------------------------------------------

function EffectsController.step(self: Controller, dt: number)
	for _, flame in self.flames do
		if flame.inUse then
			flame.age += dt
			local t = flame.age / math.max(flame.life, 0.01)
			if t >= 1 then
				flame.inUse = false
				for _, part in flame.parts do
					part.Transparency = 1
				end
				flame.light.Brightness = 0
			else
				poseFlame(flame, t)
			end
		end
	end
	for _, spark in self.sparks do
		if spark.inUse then
			spark.age += dt
			if spark.age >= EffectsController.SPARK_TIME then
				spark.inUse = false
				spark.part.Transparency = 1
			else
				spark.velocity += Vector3.new(0, -60, 0) * dt
				local position = spark.part.CFrame.Position + spark.velocity * dt
				spark.part.CFrame = CFrame.lookAt(position, position + spark.velocity)
				spark.part.Transparency = spark.age / EffectsController.SPARK_TIME
			end
		end
	end
	for userId, station in self.stations.stations do
		self:_updateSmoke(userId, station, dt)
	end
end

function EffectsController.destroy(self: Controller)
	for _, connection in self.connections do
		connection:Disconnect()
	end
	for userId in table.clone(self.fx) do
		self:_dropStation(userId)
	end
	self.folder:Destroy()
end

-- Listens to the stations' engine events.
function EffectsController.bind(self: Controller)
	table.insert(
		self.connections,
		self.stations.EngineEvent:Connect(function(userId: number, event: any, station: any)
			if station then
				self:_onEvent(userId, event, station)
			end
		end)
	)
	table.insert(
		self.connections,
		self.stations.StationChanged:Connect(function(userId: number, station: any)
			if not station then
				self:_dropStation(userId)
			end
		end)
	)
end

return EffectsController
