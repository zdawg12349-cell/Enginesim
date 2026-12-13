--!strict
-- Turns the 12 Hz engine state stream into smooth per-frame telemetry for
-- animation, audio, gauges and effects.
--
-- Two modes:
--   * predicted (the player's own engine, when not on the dyno): a local,
--     non-authoritative EngineSimulation runs every frame with the player's
--     own throttle, so revs and sound answer the pedal without network delay.
--     Each server snapshot pulls it back toward the authoritative state
--     (EngineSimulation.applySnapshot). Its discrete events are dropped: the
--     server's events are the ones that count.
--   * smoothed (other players' engines and dyno runs): snapshot fields are
--     eased toward the latest packet, with RPM extrapolated along its recent
--     slope so a dyno sweep or a rev climbs smoothly between packets.
--
-- The server only streams engines that are turning; when packets stop the
-- feed winds down to a stopped engine.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local EngineSimulation = require(Shared.Engine.EngineSimulation)
local StateCodec = require(Shared.Net.StateCodec)
local Units = require(Shared.Engine.Units)

local TelemetryFeed = {}
TelemetryFeed.__index = TelemetryFeed

-- Seconds without a packet before the engine is treated as stopped.
TelemetryFeed.STALE = 1.2
-- Pull of each snapshot on the predicted simulation.
TelemetryFeed.PREDICT_STRENGTH = 0.35
-- Longest extrapolation of RPM past the last packet.
TelemetryFeed.MAX_EXTRAPOLATE = 0.15
TelemetryFeed.MAX_RPM_RATE = 25000

-- Easing time constants (s) for smoothed fields; default for the rest.
local TAU: { [string]: number } = {
	rpm = 0.05,
	throttle = 0.04,
	map = 0.07,
	boostTarget = 0.1,
	torque = 0.07,
	egt = 0.4,
	coolant = 0.6,
	oil = 0.6,
	chargeTemp = 0.4,
	oilPressure = 0.15,
	cutFraction = 0.03,
	surge = 0.03,
	fan = 0.3,
}
local DEFAULT_TAU = 0.08

local FIELD_NAMES: { string } = {}
for _, field in StateCodec.FIELDS do
	table.insert(FIELD_NAMES, field[1])
end
TelemetryFeed.FIELD_NAMES = FIELD_NAMES

export type Input = { throttle: number, launch: boolean? }

type Fields = {
	snap: { [string]: any }?,
	out: { [string]: any },
	arrival: number,
	clock: number,
	rpmRate: number,
	sim: any?,
	predicting: boolean,
	buildKey: string?,
}

local function finite(v: any): boolean
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function stoppedState(ambient: number): { [string]: any }
	local out: { [string]: any } = {}
	for _, name in FIELD_NAMES do
		out[name] = 0
	end
	out.map = Units.P_ATM
	out.lambda = 1
	out.egt = ambient
	out.coolant = ambient
	out.oil = ambient
	out.chargeTemp = ambient
	out.boost = 0
	out.running = false
	out.cranking = false
	out.limiter = false
	out.launch = false
	out.failed = false
	out.turbos = nil
	out.wastegate = 0
	out.bov = 0
	return out
end

export type Feed = typeof(setmetatable({} :: Fields, TelemetryFeed))

function TelemetryFeed.new(): Feed
	local self: Fields = {
		snap = nil,
		out = stoppedState(Units.T_AMBIENT),
		arrival = -math.huge,
		clock = 0,
		rpmRate = 0,
		sim = nil,
		predicting = false,
		buildKey = nil,
	}
	return setmetatable(self, TelemetryFeed)
end

-- Stable key of a build's parts (prediction is rebuilt only when it changes).
function TelemetryFeed.buildKey(engineId: string, installed: { [string]: string }): string
	local slots = {}
	for slot, partId in installed do
		table.insert(slots, slot .. "=" .. partId)
	end
	table.sort(slots)
	return engineId .. ":" .. table.concat(slots, ",")
end

-- Enables prediction with the build's derived spec and active tune (nil
-- disables it). health/wear scale the predicted engine like the server's.
function TelemetryFeed.setPrediction(self: Feed, key: string?, spec: any?, tune: any?, health: any?, wear: number?)
	if not key or not spec or not tune then
		self.sim = nil
		self.buildKey = nil
		self.predicting = false
		return
	end
	local sim = self.sim
	if sim and self.buildKey == key then
		sim:setTune(tune)
	elseif sim then
		sim:setBuild(spec, tune)
	else
		sim = EngineSimulation.new(spec, tune, { authoritative = false, health = health, wear = wear })
		self.sim = sim
		self.predicting = false
	end
	self.buildKey = key
	if sim and health then
		sim:setHealth(health, wear)
	end
end

function TelemetryFeed.hasPrediction(self: Feed): boolean
	return self.sim ~= nil
end

-- A packet arrived for this engine.
function TelemetryFeed.push(self: Feed, snap: { [string]: any })
	local now = self.clock
	local prev = self.snap
	if prev and finite(snap.rpm) and finite(prev.rpm) then
		local gap = now - self.arrival
		if gap > 0.02 and gap < 0.6 then
			local rate = (snap.rpm - prev.rpm) / gap
			rate = math.clamp(rate, -TelemetryFeed.MAX_RPM_RATE, TelemetryFeed.MAX_RPM_RATE)
			self.rpmRate += (rate - self.rpmRate) * 0.6
		else
			self.rpmRate = 0
		end
	else
		self.rpmRate = 0
	end
	self.snap = snap
	self.arrival = now
	local sim = self.sim
	if sim and self.predicting then
		sim:applySnapshot(snap, TelemetryFeed.PREDICT_STRENGTH)
	end
end

function TelemetryFeed.age(self: Feed): number
	return self.clock - self.arrival
end

function TelemetryFeed.isStale(self: Feed): boolean
	return self.clock - self.arrival > TelemetryFeed.STALE
end

local function copyFlags(out: { [string]: any }, snap: { [string]: any })
	out.running = snap.running == true
	out.cranking = snap.cranking == true
	out.limiter = snap.limiter == true
	out.launch = snap.launch == true
	out.failed = snap.failed == true
end

function TelemetryFeed._stepPredicted(self: Feed, dt: number, input: Input)
	local sim = self.sim :: any
	local snap = self.snap
	if not self.predicting then
		-- (Re)entering prediction: start from the authoritative state.
		self.predicting = true
		if snap then
			sim:applySnapshot(snap, 1)
		end
	end
	if self:isStale() then
		-- The server stopped streaming: the engine is at rest.
		sim:applySnapshot({ running = false, cranking = false }, 1)
	end
	local throttle = if finite(input.throttle) then math.clamp(input.throttle, 0, 1) else 0
	sim:update(dt, { throttle = throttle, launch = input.launch == true })
	sim:drainEvents()
	local s = sim:snapshot()
	local out = self.out
	for _, name in FIELD_NAMES do
		local v = s[name]
		if finite(v) then
			out[name] = v
		end
	end
	out.boost = out.map - Units.P_ATM
	copyFlags(out, s)
	if snap then
		-- The server decides whether the engine has failed or is launching.
		out.failed = snap.failed == true
	end
	out.turbos = s.turbos
	out.wastegate = s.wastegate or 0
	out.bov = s.bov or 0
end

function TelemetryFeed._stepSmoothed(self: Feed, dt: number)
	local out = self.out
	local snap = self.snap
	local target: { [string]: any }
	if not snap or self:isStale() then
		target = if snap then table.clone(snap) else stoppedState(out.coolant or 20)
		target.rpm = 0
		target.throttle = 0
		target.torque = 0
		target.map = Units.P_ATM
		target.running = false
		target.cranking = false
		target.limiter = false
		target.cutFraction = 0
		if target.turbos then
			local spun = {}
			for i in target.turbos do
				spun[i] = 0
			end
			target.turbos = spun
		end
		self.rpmRate = 0
	else
		target = snap
	end
	for _, name in FIELD_NAMES do
		local goal = target[name]
		if finite(goal) then
			if name == "rpm" then
				local ahead = math.min(math.max(self:age(), 0), TelemetryFeed.MAX_EXTRAPOLATE)
				goal = math.max(0, goal + self.rpmRate * ahead)
			end
			local k = 1 - math.exp(-dt / (TAU[name] or DEFAULT_TAU))
			local current = out[name]
			out[name] = if finite(current) then current + (goal - current) * k else goal
		end
	end
	out.boost = out.map - Units.P_ATM
	copyFlags(out, target)
	local turbos = target.turbos
	if type(turbos) == "table" then
		local current = out.turbos or {}
		local k = 1 - math.exp(-dt / 0.12)
		local smoothed = {}
		for i, v in turbos do
			local c = current[i] or 0
			smoothed[i] = if finite(v) then c + (v - c) * k else c
		end
		out.turbos = smoothed
		local kv = 1 - math.exp(-dt / 0.05)
		out.wastegate = (out.wastegate or 0) + ((target.wastegate or 0) - (out.wastegate or 0)) * kv
		out.bov = (out.bov or 0) + ((target.bov or 0) - (out.bov or 0)) * kv
	else
		out.turbos = nil
		out.wastegate = 0
		out.bov = 0
	end
end

-- Advances the feed by dt. input (the local player's throttle) selects
-- prediction when a predicted simulation exists; nil uses smoothing.
function TelemetryFeed.step(self: Feed, dt: number, input: Input?): { [string]: any }
	if not finite(dt) or dt <= 0 then
		return self.out
	end
	dt = math.min(dt, 0.25)
	self.clock += dt
	if self.sim and input then
		self:_stepPredicted(dt, input)
	else
		self.predicting = false
		self:_stepSmoothed(dt)
	end
	return self.out
end

function TelemetryFeed.get(self: Feed): { [string]: any }
	return self.out
end

-- Ambient temperatures for a feed that has never received a packet.
TelemetryFeed._stoppedState = stoppedState

return TelemetryFeed
