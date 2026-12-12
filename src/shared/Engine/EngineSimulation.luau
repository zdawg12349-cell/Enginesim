--!strict
-- The single engine model shared by the dyno, sound, animation, tuning and
-- multiplayer viewing.
--
-- A mean-value engine model integrated at a fixed sub-step. Per step:
--   1. pedal -> drive-by-wire throttle plate (ECU throttle response)
--   2. air path: filter drop, compressor/intercooler charge node (Turbo),
--      throttle orifice (compressible flow), manifold filling lag
--   3. fuelling: ECU lambda map + trims, injector/pump limits, cuts
--      (limiter, launch/two-step, decel fuel cut, overboost), diesel governor
--      and smoke limit
--   4. combustion: ignition/injection timing vs. MBT and the knock limit,
--      knock control, spark blow-out, indicated work from air or fuel energy
--   5. losses: friction (FMEP), pumping (exhaust vs. manifold pressure),
--      accessories; crankshaft dynamics with starter and external load
--   6. exhaust & turbo: backpressure, turbine power, boost control, shaft
--      speed, surge, blow-off and wastegate behaviour
--   7. thermal: coolant, oil, exhaust gas and charge temperatures; oil pressure
--   8. damage & wear (authoritative instance only), warnings, sound events
--
-- The server runs the authoritative instance (damage, dyno results). Clients
-- run an identical predicted instance for responsive audio and animation and
-- are corrected by replicated snapshots.

local Shared = script.Parent.Parent
local MathUtil = require(Shared.Util.MathUtil)
local Units = require(script.Parent.Units)
local Combustion = require(script.Parent.Combustion)
local BuildModel = require(script.Parent.BuildModel)
local Ecu = require(script.Parent.Ecu)
local Turbo = require(script.Parent.Turbo)
local Damage = require(script.Parent.Damage)

local clamp = MathUtil.clamp
local lerp = MathUtil.lerp
local smoothstep = MathUtil.smoothstep
local expApproach = MathUtil.expApproach
local isFinite = MathUtil.isFinite

local P_ATM = Units.P_ATM
local R_AIR = Units.R_AIR
local CP_AIR = Units.CP_AIR
local FOUR_PI = 4 * math.pi
local TWO_PI = 2 * math.pi
local RPM_TO_RADS = Units.RPM_TO_RADS

local EngineSimulation = {}
EngineSimulation.__index = EngineSimulation

--------------------------------------------------------------------------------
-- Calibration constants (documented, shared by every engine)
--------------------------------------------------------------------------------
EngineSimulation.SUBSTEP = 1 / 120 -- seconds per physics step
EngineSimulation.MAX_STEPS_PER_UPDATE = 40

-- Friction mean effective pressure (kPa) = (C0 + C1*N + C2*N^2) * frictionScale,
-- N in thousands of RPM. Pumping work is modelled separately.
EngineSimulation.FMEP_C0 = 75
EngineSimulation.FMEP_C1 = 8
EngineSimulation.FMEP_C2 = 1.6
-- Fraction of fuel energy rejected to the coolant.
EngineSimulation.HEAT_TO_COOLANT = { Gasoline = 0.28, Diesel = 0.24, Rotary = 0.33 }
-- Game-paced warm-up: heat input is multiplied while below thermostat
-- temperature so players do not wait minutes at idle.
EngineSimulation.WARMUP_ASSIST = 2.5
-- Starter motor stall torque (Nm per litre^0.85); diesels get 1.5x.
EngineSimulation.STARTER_TORQUE = 52
-- Cranking time before the ECU has crank/cam sync and fires (seconds).
EngineSimulation.SYNC_TIME = { Gasoline = 0.55, Diesel = 0.8 }
-- Throttle plate minimum leakage (fraction of full area) and idle air
-- bypass size (fraction of full area).
EngineSimulation.THROTTLE_LEAK = 0.0015
EngineSimulation.IDLE_BYPASS = 0.05

local C = EngineSimulation

local HEALTH_EFFECTS = {
	-- component -> how strongly damage reduces combustion efficiency
	Pistons = 0.12,
	HeadGasket = 0.1,
	Valvetrain = 0.08,
	CylinderHead = 0.06,
}

local SEIZE_COMPONENTS = { MainBearings = true, ConnectingRods = true, Crankshaft = true, Pistons = true }

--------------------------------------------------------------------------------
-- Construction
--------------------------------------------------------------------------------

local function newState(ambient: number): { [string]: any }
	return {
		time = 0,
		rpm = 0,
		omega = 0,
		crank = 0,
		running = false,
		ignition = false,
		cranking = false,
		starterTimer = 0,
		glowTimer = 0,
		pedal = 0,
		throttle = 0,
		idleBypass = 0.3,
		idleInteg = 0,
		dieselIdleInteg = 0,
		map = P_ATM,
		pIc = P_ATM,
		pExh = P_ATM,
		boost = 0,
		load = 1,
		chargeTemp = ambient,
		airflow = 0,
		fuelFlow = 0,
		lambda = 1,
		lambdaTarget = 1,
		afr = 14.7,
		timing = 10,
		mbt = 20,
		knockLimit = 40,
		knock = 0,
		knockRetard = 0,
		torque = 0,
		indicatedTorque = 0,
		frictionTorque = 0,
		pumpingTorque = 0,
		power = 0,
		hp = 0,
		loadFraction = 0,
		egt = ambient,
		coolant = ambient,
		oil = ambient,
		oilPressure = 0,
		oilRequired = 0.6,
		fan = 0,
		ve = 0,
		injectorDuty = 0,
		fuelLimited = false,
		smokeLimited = false,
		cutFraction = 0,
		fuelCut = 0,
		ignitionCut = 0,
		misfire = 0,
		unburnt = 0,
		limiterLatch = false,
		limiter = false,
		launchLatch = false,
		launchActive = false,
		dfcoTimer = 0,
		dfco = false,
		overboostTimer = 0,
		antiLag = false,
		camHigh = false,
		popAccum = 0,
		bangAccum = 0,
		surgeAccum = 0,
		wastegateEdge = false,
		bovEdge = false,
		knockEdge = false,
		failed = false,
		failure = nil :: string?,
		failedComponent = nil :: string?,
		warn = {} :: { [string]: number },
		boostTarget = 0,
		turboSpeed = 0,
		surge = 0,
		externalLoad = 0,
		runTime = 0,
	}
end

function EngineSimulation.new(spec: any, tune: any, opts: { [string]: any }?): any
	local o: { [string]: any } = opts or {}
	local ambient = if isFinite(o.ambient) then clamp(o.ambient, -20, 45) else Units.T_AMBIENT
	local self = setmetatable({}, EngineSimulation) :: any
	self.authoritative = o.authoritative == true
	self.ambient = ambient
	self.health = Damage.sanitizeHealth(o.health)
	self.wear = if isFinite(o.wear) then clamp(o.wear, 0, 100) else 0
	self.damageCause = {}
	self.damageCauseRate = {}
	self.damageRate = {}
	self.events = {}
	self.accumulator = 0
	self.time = 0
	self.thermalScale = 1
	self.substep = o.substep or C.SUBSTEP
	self.ctx = {}
	self.s = newState(ambient)
	self:setBuild(spec, tune)
	return self
end

-- Applies a (possibly changed) build. The engine must be stopped to change
-- parts; temperatures and health carry over.
function EngineSimulation.setBuild(self: any, spec: any, tune: any)
	self.spec = spec
	self.tune = tune
	self.ctl = Ecu.resolve(spec, tune)
	self.turbo = if spec.isTurbo then Turbo.new(spec, self.ambient) else nil
	local disp = spec.displacement
	self.vd = disp / 1000
	self.etaBase = Combustion.indicatedEfficiency(spec, spec.compression) * (spec.efficiencyMult or 1)
	self.idleArea = spec.throttleAreaMax * C.IDLE_BYPASS
	self.chargeVolume = 0.001 * (1.0 + 1.2 * spec.intercooler.volume) * math.max(1, disp / 2.5)
	self.starterTorque = C.STARTER_TORQUE * disp ^ 0.85 * (spec.isDiesel and 1.5 or 1)
	self.oilCoolantUA = 450 * disp ^ 0.6
	self.convectionUA = 25 * disp ^ 0.6
	self.heatToCoolant = C.HEAT_TO_COOLANT[spec.isRotary and "Rotary" or spec.fuel] or 0.28
	self.lopeAmp = (1 - spec.idleQuality) * 0.25 + spec.sound.idleLope * 0.5
end

-- Live tuning: maps and settings take effect immediately.
function EngineSimulation.setTune(self: any, tune: any)
	self.tune = tune
	self.ctl = Ecu.resolve(self.spec, tune)
end

function EngineSimulation.setHealth(self: any, health: any, wear: number?)
	self.health = Damage.sanitizeHealth(health)
	if wear and isFinite(wear) then
		self.wear = clamp(wear, 0, 100)
	end
end

function EngineSimulation.isDamaged(self: any): boolean
	for _, v in self.health do
		if v < 100 then
			return true
		end
	end
	return false
end

-- Restores components to full health and clears a failure. Repairs are
-- done with the engine stopped, so the rotating state is reset too.
function EngineSimulation.repair(self: any, keys: { string }?)
	local s = self.s
	s.rpm = 0
	s.omega = 0
	s.running = false
	s.cranking = false
	s.ignition = false
	s.runTime = 0
	for _, key in keys or Damage.COMPONENTS do
		self.health[key] = 100
		self.damageCause[key] = nil
		self.damageCauseRate[key] = nil
	end
	local stillBroken = false
	for _, v in self.health do
		if v <= 0 then
			stillBroken = true
		end
	end
	if not stillBroken then
		self.s.failed = false
		self.s.failure = nil
		self.s.failedComponent = nil
	end
end

-- Cheap thermal decay for an engine standing still (used instead of the
-- full step when nothing is moving). Returns true if it applied.
function EngineSimulation.restCool(self: any, dt: number): boolean
	local s = self.s
	if s.running or s.cranking or s.rpm > 1 or not isFinite(dt) or dt <= 0 then
		return false
	end
	local ambient = self.ambient
	local function decay(value: number, tau: number): number
		return ambient + (value - ambient) * math.exp(-dt / tau)
	end
	s.coolant = decay(s.coolant, 900)
	s.oil = decay(s.oil, 1100)
	s.egt = decay(s.egt, 90)
	s.chargeTemp = decay(s.chargeTemp, 150)
	s.oilPressure = 0
	s.rpm = 0
	s.omega = 0
	s.torque = 0
	s.map = P_ATM
	s.boost = 0
	local ts = self.turbo
	if ts then
		for _, unit in ts.units do
			unit.speed *= math.exp(-dt / 6)
			local omega = unit.speed * unit.omegaMax
			unit.energy = 0.5 * unit.J * omega * omega
		end
		s.turboSpeed = Turbo.maxSpeed(ts)
	end
	local warn = s.warn
	for code, remaining in warn do
		local left = remaining - dt
		warn[code] = if left > 0 then left else nil
	end
	return true
end

-- Puts the engine at a given temperature (dyno preparation, tests).
function EngineSimulation.setTemperatures(self: any, coolant: number, oil: number)
	self.s.coolant = coolant
	self.s.oil = oil
end

local function pushEvent(self: any, event: { [string]: any })
	local events = self.events
	if #events < 96 then
		event.time = self.time
		table.insert(events, event)
	end
end

function EngineSimulation.drainEvents(self: any): { { [string]: any } }
	local events = self.events
	self.events = {}
	return events
end

--------------------------------------------------------------------------------
-- Commands
--------------------------------------------------------------------------------

-- Returns ok, reason.
function EngineSimulation.start(self: any): (boolean, string?)
	local s = self.s
	local spec = self.spec
	if s.failed then
		return false, "The engine is broken: " .. (s.failure or "repair it first.")
	end
	if not spec.canStart then
		return false, spec.blockers[1] or "The engine is not fully assembled."
	end
	if s.running then
		return false, "The engine is already running."
	end
	if s.cranking then
		return false, "Already cranking."
	end
	s.ignition = true
	s.cranking = true
	s.starterTimer = 0
	if spec.isDiesel then
		s.glowTimer = spec.glowPreheat * clamp((50 - s.coolant) / 40, 0.15, 1)
		pushEvent(self, { t = "Glow", d = s.glowTimer })
	else
		s.glowTimer = 0
	end
	pushEvent(self, { t = "Crank" })
	return true, nil
end

function EngineSimulation.stop(self: any)
	local s = self.s
	if s.ignition or s.cranking then
		s.ignition = false
		s.cranking = false
		pushEvent(self, { t = "Stop" })
	end
end

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------

-- Throttle flow function for air (gamma = 1.4).
local CRITICAL_RATIO = 0.528
local PSI_CHOKED = 0.6847
local function psi(r: number): number
	if r <= CRITICAL_RATIO then
		return PSI_CHOKED
	end
	local v = 7 * (r ^ 1.4285714 - r ^ 1.7142857)
	return if v > 0 then math.sqrt(v) else 0
end
EngineSimulation.psi = psi

-- Equilibrium manifold/upstream pressure ratio for a throttle of effective
-- area `area` (m^2, includes discharge coefficient) feeding an engine that
-- swallows `kEng` kg/s per kPa of manifold pressure. Independent of the
-- upstream pressure (both flows scale linearly with it).
local function throttleRatio(area: number, kEng: number, tempK: number): number
	if kEng <= 1e-12 then
		return 1
	end
	local a = area * 1000 / math.sqrt(R_AIR * tempK)
	local lo, hi = 0.005, 1
	for _ = 1, 22 do
		local mid = (lo + hi) * 0.5
		if a * psi(mid) - kEng * mid > 0 then
			lo = mid
		else
			hi = mid
		end
	end
	return (lo + hi) * 0.5
end
EngineSimulation.throttleRatio = throttleRatio

-- Hysteresis limiter. Returns cut fraction and the new latch state.
local function limiterCut(kind: string, rpm: number, limit: number, latch: boolean): (number, boolean)
	if kind == "Soft" then
		return smoothstep(limit - 220, limit + 40, rpm), rpm > limit - 220
	end
	local band = kind == "IgnitionCut" and 70 or 160
	if rpm >= limit then
		latch = true
	elseif rpm < limit - band then
		latch = false
	end
	if not latch then
		return 0, false
	end
	if kind == "IgnitionCut" then
		-- Progressive cylinder cut: the ECU cuts more cylinders the further
		-- the engine overshoots, so boost building on a two-step cannot drag
		-- the engine past its limit.
		return clamp(0.85 + (rpm - limit) / 400, 0.85, 1), true
	end
	return 1, true
end

local function setWarning(s: any, code: string, active: boolean, hold: number?)
	if active then
		s.warn[code] = hold or 1.5
	end
end

--------------------------------------------------------------------------------
-- Main update
--------------------------------------------------------------------------------

-- inputs: { throttle: number (0..1), launch: boolean?, load: number? (Nm of
-- external absorber torque, >= 0), extraInertia: number? (kg m^2) }
function EngineSimulation.update(self: any, dt: number, inputs: any)
	if not isFinite(dt) or dt <= 0 then
		return
	end
	self.accumulator += math.min(dt, 0.5)
	local h = self.substep
	local steps = 0
	while self.accumulator >= h do
		self:_step(h, inputs)
		self.accumulator -= h
		steps += 1
		if steps >= C.MAX_STEPS_PER_UPDATE then
			self.accumulator = 0
			break
		end
	end
	-- Warning hold timers tick at frame rate.
	local warn = self.s.warn
	for code, remaining in warn do
		local left = remaining - dt
		if left <= 0 then
			warn[code] = nil
		else
			warn[code] = left
		end
	end
end

function EngineSimulation._step(self: any, dt: number, inputs: any)
	local spec = self.spec
	local ctl = self.ctl
	local s = self.s
	local engine = spec.engine
	local diesel = spec.isDiesel
	local fuel = ctl.fuel
	local health = self.health
	local ambient = self.ambient
	self.time += dt
	s.time = self.time

	----------------------------------------------------------------------------
	-- 1. Inputs
	----------------------------------------------------------------------------
	local pedal = if inputs and isFinite(inputs.throttle) then clamp(inputs.throttle, 0, 1) else 0
	local launchHeld = inputs ~= nil and inputs.launch == true
	local externalLoad = if inputs and isFinite(inputs.load) then clamp(inputs.load, 0, 20000) else 0
	local extraInertia = if inputs and isFinite(inputs.extraInertia) then clamp(inputs.extraInertia, 0, 50) else 0
	s.pedal = pedal
	s.externalLoad = externalLoad
	s.throttle = expApproach(s.throttle, pedal, lerp(0.12, 0.02, ctl.throttleResponse), dt)

	local rpm = s.rpm
	local coolant = s.coolant
	local coldness = clamp((70 - coolant) / 50, 0, 1)
	local idleTarget = ctl.idleRpm + 280 * coldness * (1 - (spec.coldIdle or 0) * 0.5)

	-- Starter, glow plugs and combustion enable.
	if s.glowTimer > 0 then
		s.glowTimer -= dt
	end
	local starterOn = s.cranking and s.glowTimer <= 0
	local synced = not s.cranking or s.starterTimer >= C.SYNC_TIME[if diesel then "Diesel" else "Gasoline"]
	local combustionOn = s.ignition
		and not s.failed
		and synced
		and rpm >= (if diesel then 160 else 130)
		and (not diesel or s.glowTimer <= 0)

	----------------------------------------------------------------------------
	-- 2. Air path
	----------------------------------------------------------------------------
	local vd = self.vd
	local nCyc = rpm / 120 -- complete 720-degree cycles per second
	local variable = spec.variableCam
	local ve = BuildModel.ve(spec, rpm, if variable then ctl.camCrossover else nil)
	if variable then
		local high = rpm >= ctl.camCrossover
		if high ~= s.camHigh then
			s.camHigh = high
			if s.running then
				pushEvent(self, { t = "Cam", high = high })
			end
		end
	end
	local backRatio = s.pExh / math.max(s.map, 5)
	local veEff = ve * clamp(1.04 - 0.04 * backRatio, 0.75, 1.03)
	-- Damaged valvetrain/head leak and breathe badly.
	veEff *= 0.85 + 0.15 * math.min(health.Valvetrain, health.CylinderHead) / 100
	s.ve = veEff

	-- Intake temperature (C). Turbo charge temperature is computed below.
	local tIntake = ambient + spec.iatDelta + 0.06 * math.max(0, coolant - 60) - fuel.chargeCooling
	local ts = self.turbo
	local tChargeC = if ts then s.chargeTemp else tIntake
	local tChargeK = tChargeC + 273.15
	local kEng = veEff * vd * nCyc * 1000 / (R_AIR * tChargeK) -- kg/s per kPa of MAP

	local filterQ = s.airflow / spec.airflowRef
	local filterDrop = spec.filterRestriction * filterQ * filterQ
	local p1 = P_ATM - filterDrop

	-- Anti-lag: the race ECU keeps the throttle cracked and burns fuel in the
	-- exhaust manifold while off-throttle so the turbo keeps spinning.
	local antiLag = ts ~= nil and ctl.antiLag and s.running and pedal < 0.1 and rpm > 2500
	s.antiLag = antiLag

	local r
	local throttleArea = 0
	if diesel then
		r = 0.995
	else
		local plate = s.throttle
		local e = idleTarget - rpm
		if pedal < 0.03 and (s.running or s.cranking) then
			s.idleInteg = clamp(s.idleInteg + e * dt * 0.0006, -0.4, 0.8)
		end
		local bypass = clamp(0.25 + e * 0.0012 + s.idleInteg, 0, 1)
		if s.cranking then
			bypass = 0.6
		end
		if antiLag then
			bypass = 1
			plate = math.max(plate, 0.12)
		end
		s.idleBypass = bypass
		throttleArea = spec.throttleAreaMax * (C.THROTTLE_LEAK + (1 - C.THROTTLE_LEAK) * plate ^ 1.8)
			+ self.idleArea * bypass
		r = throttleRatio(throttleArea, kEng, tChargeK)
	end

	if ts then
		local icDrop = Turbo.IC_DROP_KPA * spec.intercooler.pressureDrop
		local t1 = tIntake + 273.15
		local pEq, compFlow = Turbo.solveCharge(ts, p1, t1, kEng * r, r, icDrop, spec.airflowRef, spec.bov.capacity)
		if ts.surge > 0 then
			-- Flow reversal unloads the dead-headed compressor.
			pEq = p1 + (pEq - p1) * (1 - 0.35 * ts.surge)
		end
		local rho = s.pIc * 1000 / (R_AIR * tChargeK)
		local tau = clamp(self.chargeVolume * rho / math.max(compFlow, 1e-3), 0.02, 0.5)
		s.pIc = expApproach(s.pIc, pEq, tau, dt)
		-- Charge temperature: compressor heating, intercooler, heat soak.
		local t2 = Turbo.outletTemperature(ts, t1) - 273.15
		local ic = spec.intercooler
		local eff = ic.effectiveness * (1 - 0.25 * clamp(compFlow / spec.airflowRef - 1, 0, 1))
		local sink = if ic.airToWater then ambient + 12 + 0.1 * (coolant - ambient) else ambient
		local tIc = t2 - eff * (t2 - sink) + 0.04 * math.max(0, coolant - 60) - fuel.chargeCooling
		s.chargeTemp = expApproach(s.chargeTemp, math.max(tIc, tIntake), 0.5, dt)
		s.a2wHeat = if ic.airToWater then compFlow * CP_AIR * math.max(0, t2 - tIc) else 0
	else
		s.pIc = p1
		s.chargeTemp = tIntake
		s.a2wHeat = 0
	end

	local mapEq = r * s.pIc
	local volFlow = veEff * vd * nCyc
	local tauMap = clamp(spec.plenumVolume / (volFlow + throttleArea * 90 + 1e-4), 0.006, 0.3)
	if diesel then
		tauMap = 0.02
	end
	s.map = expApproach(s.map, mapEq, tauMap, dt)
	local map = s.map
	local load = map / P_ATM
	s.load = load
	s.boost = map - P_ATM

	local airCycle = veEff * vd * map * 1000 / (R_AIR * tChargeK) -- kg of air per cycle
	local airflow = airCycle * nCyc
	s.airflow = airflow

	----------------------------------------------------------------------------
	-- 3. Fuelling and cuts
	----------------------------------------------------------------------------
	local fuelCut, ignCut = 0, 0
	local timingAdjust = 0
	-- Rev limiter
	local limitCut
	limitCut, s.limiterLatch = limiterCut(if diesel then "Soft" else ctl.limiterType, rpm, ctl.revLimit, s.limiterLatch)
	local wasLimiting = s.limiter
	s.limiter = limitCut > 0.5
	if s.limiter and not wasLimiting then
		pushEvent(self, { t = "Limiter", kind = ctl.limiterType })
	end
	if ctl.limiterType == "IgnitionCut" and not diesel then
		ignCut = math.max(ignCut, limitCut)
	elseif ctl.limiterType == "Soft" and not diesel then
		fuelCut = math.max(fuelCut, limitCut * 0.9)
		timingAdjust -= 10 * limitCut
	elseif not diesel then
		fuelCut = math.max(fuelCut, limitCut)
	end

	-- Launch control / two-step: a lower limiter while the launch button is held.
	local launchActive = ctl.launchEnabled and launchHeld and s.running
	s.launchActive = launchActive
	if launchActive then
		local cutKind = if ctl.launchCut == "Ignition" then "IgnitionCut" else "FuelCut"
		local lc
		lc, s.launchLatch = limiterCut(cutKind, rpm, ctl.launchRpm, s.launchLatch)
		if cutKind == "IgnitionCut" and not diesel then
			-- Two-step: ignition cut plus retard keeps fuel flowing into a hot
			-- exhaust (bangs, flames, turbo spool).
			ignCut = math.max(ignCut, lc)
			if rpm > ctl.launchRpm - 400 then
				timingAdjust -= ctl.launchRetard
			end
		else
			fuelCut = math.max(fuelCut, lc)
		end
	else
		s.launchLatch = false
	end

	-- Decel fuel cut (with optional "pops & bangs" overrun fuelling instead).
	local overrun = s.running and pedal < 0.02 and rpm > idleTarget + 600
	if overrun then
		s.dfcoTimer += dt
	else
		s.dfcoTimer = 0
	end
	local overrunFuel = false
	s.dfco = false
	if overrun and not diesel then
		if ctl.overrunPops > 0 then
			overrunFuel = true
			timingAdjust -= 18 * ctl.overrunPops
			ignCut = math.max(ignCut, 0.3 * ctl.overrunPops)
		elseif ctl.decelFuelCut and s.dfcoTimer > 0.3 then
			fuelCut = 1
			s.dfco = true
		end
	end

	-- Overboost protection.
	if ts then
		local limit = ctl.overboostLimit or (s.boostTarget + 35)
		if ctl.overboostProtection and s.boost > limit and s.overboostTimer <= 0 then
			s.overboostTimer = 0.7
			pushEvent(self, { t = "Overboost", boost = s.boost })
		end
	end
	if s.overboostTimer > 0 then
		s.overboostTimer -= dt
		fuelCut = 1
		setWarning(s, "Overboost", true, 3)
	end

	if not combustionOn then
		fuelCut = 1
	end

	local fuelCycle -- kg per cycle injected
	local lambda
	local injectorDuty
	local fuelLimited = false
	local smokeLimited = false
	local lambdaTarget = 1
	if diesel then
		local fullMg = Ecu.lookupRow(ctl, "dieselFuel", rpm) * spec.injectorMgMax
		local e = idleTarget - rpm
		if s.running or s.cranking then
			if e > -250 then
				s.dieselIdleInteg = clamp(s.dieselIdleInteg + e * dt * 0.00025, -0.2, 0.4)
			else
				-- Anti-windup: well above idle the governor is not in control,
				-- so the integrator relaxes to neutral instead of winding down
				-- (which made the engine dip far below idle after a lift-off).
				s.dieselIdleInteg = expApproach(s.dieselIdleInteg, 0, 0.5, dt)
			end
		end
		local idleFrac = clamp(0.06 + e * 0.0006 + s.dieselIdleInteg, 0, 0.45)
		local demandFrac = s.throttle ^ 1.15
		local fraction = math.max(demandFrac, idleFrac)
		if s.cranking then
			fraction = math.max(fraction, 0.35)
		end
		local mg = fraction * fullMg * (1 + ctl.fuelTrim / 100)
		-- Governor droop at the limiter.
		mg *= clamp((ctl.revLimit + 60 - rpm) / 260, 0, 1)
		fuelCycle = mg * 1e-6 * engine.cylinders
		local smokeLambda = Ecu.lookupMap(ctl, "afr", rpm, s.throttle) * (1 - (spec.railBar - 1800) / 12000)
		lambdaTarget = smokeLambda
		local maxFuel = airCycle / (fuel.stoich * smokeLambda)
		if fuelCycle > maxFuel then
			fuelCycle = maxFuel
			smokeLimited = demandFrac > 0.3
		end
		if fuelCycle * nCyc > spec.pumpKgs then
			fuelCycle = spec.pumpKgs / math.max(nCyc, 1e-6)
			fuelLimited = true
		end
		injectorDuty = mg / spec.injectorMgMax
		fuelCycle *= 1 - fuelCut
		lambda = if fuelCycle > 1e-9 then airCycle / (fuel.stoich * fuelCycle) else 99
	else
		local lambdaMap = Ecu.lookupMap(ctl, "afr", rpm, load)
		lambdaTarget = lambdaMap / (1 + ctl.fuelTrim / 100) * (1 - 0.1 * coldness)
		if s.cranking then
			lambdaTarget = 0.8
		end
		if overrunFuel then
			lambdaTarget = math.min(lambdaTarget, 0.9)
		end
		local cmdCycle = airCycle / (fuel.stoich * lambdaTarget)
		local injMax = spec.injectorKgsMax * (if ctl.fuelIncompatible then 0.7 else 1)
		local capKgs = math.min(injMax, spec.pumpKgs)
		local capCycle = capKgs / math.max(nCyc, 1e-6)
		injectorDuty = cmdCycle * nCyc / (spec.injectorKgsMax / BuildModel.INJECTOR_DUTY_MAX)
		if cmdCycle > capCycle then
			fuelLimited = true
			cmdCycle = capCycle
		end
		lambda = if cmdCycle > 1e-12 then airCycle / (fuel.stoich * cmdCycle) else 99
		fuelCycle = cmdCycle * (1 - fuelCut)
	end
	s.fuelLimited = fuelLimited and s.running and pedal > 0.5
	s.smokeLimited = smokeLimited
	s.injectorDuty = clamp(injectorDuty, 0, 1.5)
	s.lambdaTarget = lambdaTarget
	s.fuelFlow = fuelCycle * nCyc

	----------------------------------------------------------------------------
	-- 4. Combustion
	----------------------------------------------------------------------------
	local timingMap = Ecu.lookupMap(ctl, "ignition", rpm, if diesel then s.throttle else load)
	local mbt = Combustion.mbtTiming(spec, rpm, load)
	local knock = 0
	local misfire = 0
	local timing
	if diesel then
		timing = timingMap + ctl.timingOffset + timingAdjust
		s.knockLimit = 99
	else
		local q = spec.knockControl
		local penalty = s.knockRetard * (1 - q) * 0.8
		timing = timingMap + ctl.timingOffset + timingAdjust - s.knockRetard - penalty
		local kl = Combustion.knockLimit(spec, rpm, load, s.chargeTemp, coolant, fuel.octane, math.min(lambda, 1.4))
		s.knockLimit = kl
		if fuelCycle > 0 and load > 0.45 then
			knock = clamp((timing - kl) / 4, 0, 3) * smoothstep(0.45, 0.85, load)
		end
		if ctl.knockControl then
			if knock > 0.02 then
				s.knockRetard = math.min(s.knockRetard + dt * 35 * knock * (0.6 + 0.4 * q), 18)
			else
				s.knockRetard = math.max(s.knockRetard - dt * 1.5 * q, 0)
			end
		else
			s.knockRetard = math.max(s.knockRetard - dt * 3, 0)
		end
		-- Spark blow-out: dense charge resists the spark.
		local blowoutAt = 2.0 * spec.coilEnergy * (if spec.isRotary then 0.9 else 1)
		misfire = clamp((load - blowoutAt) / 0.5, 0, 0.7)
	end
	timing = clamp(timing, -20, 60)
	s.timing = timing
	s.mbt = mbt
	s.knock = knock
	s.misfire = misfire
	if knock > 0.25 then
		if not s.knockEdge then
			s.knockEdge = true
			pushEvent(self, { t = "Knock", i = knock })
		end
	elseif knock < 0.1 then
		s.knockEdge = false
	end

	local burnFrac = (1 - ignCut) * (1 - misfire)
	local unburnt = if fuelCycle > 0 then 1 - burnFrac else 0
	s.fuelCut = fuelCut
	s.ignitionCut = ignCut
	s.cutFraction = 1 - (1 - fuelCut) * burnFrac
	s.unburnt = unburnt

	local damageEff = 1
	for key, weight in HEALTH_EFFECTS do
		damageEff *= 1 - weight * (1 - health[key] / 100)
	end
	local eta = self.etaBase
		* (0.9 + 0.1 * clamp(rpm / 3000, 0, 1))
		* (1 - 0.08 * self.wear / 100)
		* (1 - 0.05 * coldness)
		* damageEff
	local timingEff = Combustion.timingEfficiency(timing, mbt)
	local work = 0
	if fuelCycle > 0 then
		if diesel then
			work = fuelCycle * fuel.lhv * 1e6 * eta * timingEff * Combustion.dieselLambdaGain(lambda) * burnFrac
		else
			-- Air-limited energy at stoichiometric, scaled by the mixture.
			local stoichFuel = airCycle / fuel.stoich
			work = stoichFuel * fuel.lhv * 1e6 * eta * timingEff * Combustion.lambdaGain(lambda) * burnFrac
		end
	end
	-- Idle lope: cam overlap and idle quality make the idle hunt rhythmically.
	if s.running and pedal < 0.1 and rpm < idleTarget + 600 then
		local t = self.time
		work *= 1 + self.lopeAmp * (0.7 * math.sin(TWO_PI * 1.6 * t) + 0.3 * math.sin(TWO_PI * 0.7 * t + 1.3))
	end
	local tInd = work / FOUR_PI
	s.lambda = if fuelCycle > 0 then lambda else s.lambda
	s.afr = s.lambda * fuel.stoich

	----------------------------------------------------------------------------
	-- 5. Losses and crankshaft dynamics
	----------------------------------------------------------------------------
	local nk = rpm / 1000
	local oilFriction = 1 + 0.5 * clamp((80 - s.oil) / 60, 0, 1)
	local bearingDrag = 1 + 0.4 * (1 - health.MainBearings / 100)
	local fmep = (C.FMEP_C0 + C.FMEP_C1 * nk + C.FMEP_C2 * nk * nk) * spec.frictionScale * oilFriction * bearingDrag
	local tFric = if rpm > 0.5 then fmep * 1000 * vd / FOUR_PI else 0
	local tPump = if rpm > 0.5 then (s.pExh - map) * 1000 * vd / FOUR_PI else 0
	local tAcc = if rpm > 0.5 then (1.5 + 0.0006 * rpm) * spec.displacement ^ 0.6 + 1.2 * s.fan else 0
	local tStarter = if starterOn then self.starterTorque * clamp(1 - rpm / 420, 0, 1) else 0
	local tBrake = tInd - tFric - tPump - tAcc
	local tSeize = 0
	if s.failed and s.failedComponent and SEIZE_COMPONENTS[s.failedComponent] then
		tSeize = 600
	end
	local net = tBrake + tStarter - externalLoad - tSeize
	local inertia = spec.inertia + extraInertia
	local omega = s.omega + net / inertia * dt
	if omega < 0 then
		omega = 0
	end
	s.omega = omega
	rpm = omega / RPM_TO_RADS
	s.rpm = rpm
	s.crank = (s.crank + omega * dt) % FOUR_PI
	s.indicatedTorque = tInd
	s.frictionTorque = tFric
	s.pumpingTorque = tPump
	s.torque = tBrake
	s.power = Units.powerKw(tBrake, rpm)
	s.hp = Units.hpFromTorque(tBrake, rpm)
	s.loadFraction = clamp(tInd / math.max(1, spec.displacement * 120), 0, 1.6)

	-- Running / cranking state machine.
	if s.running then
		s.runTime += dt
	else
		s.runTime = 0
	end
	if s.cranking then
		if starterOn then
			s.starterTimer += dt
		end
		if combustionOn and tInd > tFric and rpm > idleTarget * 0.7 then
			s.cranking = false
			s.running = true
			pushEvent(self, { t = "Start" })
		elseif s.starterTimer > 6 then
			s.cranking = false
			s.ignition = false
			pushEvent(self, { t = "StartFailed", reason = "The engine cranked but did not fire." })
		end
	elseif s.running then
		if not s.ignition then
			if rpm < 60 then
				s.running = false
			end
		elseif rpm < math.max(220, idleTarget * 0.38) then
			s.running = false
			s.ignition = false
			pushEvent(self, { t = "Stall" })
		end
	end

	----------------------------------------------------------------------------
	-- 6. Exhaust, turbocharger and boost control
	----------------------------------------------------------------------------
	local antiLagAir = if antiLag then 0.15 * kEng * s.pIc else 0
	local mExh = airflow + s.fuelFlow + antiLagAir
	local q = mExh / spec.airflowRef
	local q2 = q * q
	local pExh
	if ts then
		local target
		if diesel then
			target = Ecu.lookupRow(ctl, "boost", rpm) + ctl.boostOffset
		elseif spec.wastegate.solenoid then
			target = math.max(spec.wastegate.spring, Ecu.lookupRow(ctl, "boost", rpm)) + ctl.boostOffset
		else
			target = spec.wastegate.spring
		end
		s.boostTarget = target
		local p4 = P_ATM + spec.exhaustDownstreamBp * q2
		local t3 = (s.egt + 273.15) * spec.heatRetention ^ 0.5
		pExh = Turbo.exhaust(ts, spec, mExh, t3, p4) + spec.exhaustManifoldBp * q2
		Turbo.control(ts, spec, target, s.boost, s.pIc - P_ATM, s.throttle, dt)
		local surge = Turbo.integrate(ts, dt)
		s.surge = surge
		s.turboSpeed = Turbo.maxSpeed(ts)
		-- Blow-off valve opening edge.
		if ts.bovOpen > 0.3 then
			if not s.bovEdge then
				s.bovEdge = true
				pushEvent(self, { t = "Bov", kind = spec.bov.kind, i = clamp((s.pIc - map) / 120, 0.1, 1.5) })
			end
		elseif ts.bovOpen < 0.05 then
			s.bovEdge = false
		end
		-- Compressor surge flutter (no or undersized BOV).
		if surge > 0.05 then
			s.surgeAccum += surge * 14 * dt
			while s.surgeAccum >= 1 do
				s.surgeAccum -= 1
				pushEvent(self, { t = "Surge", i = surge })
			end
			setWarning(s, "Surge", true, 3)
		else
			s.surgeAccum = 0
		end
		-- External / vented wastegate opening under boost.
		if ts.wastegateOpen > 0.45 and s.boost > 25 then
			if not s.wastegateEdge then
				s.wastegateEdge = true
				pushEvent(self, { t = "Wastegate", i = clamp(ts.wastegateOpen, 0, 1), vented = spec.wastegate.vented })
			end
		elseif ts.wastegateOpen < 0.2 then
			s.wastegateEdge = false
		end
		setWarning(s, "BoostCreep", ts.creep > 0.2)
		setWarning(s, "TurboOverspeed", s.turboSpeed > 1)
	else
		pExh = P_ATM + spec.exhaustBackpressure * q2
		s.boostTarget = 0
		s.turboSpeed = 0
		s.surge = 0
	end
	s.pExh = expApproach(s.pExh, pExh, 0.03, dt)

	-- Exhaust gas temperature.
	local egtTarget
	if fuelCycle > 0 and s.running then
		egtTarget =
			Combustion.egtTarget(spec, if diesel then lambda else math.min(lambda, 1.6), load, timing, mbt, unburnt)
	elseif fuelCycle > 0 then
		egtTarget = 300 + 0.04 * rpm
	else
		egtTarget = math.max(coolant, ambient) + 60 + 0.02 * rpm
	end
	if antiLag then
		egtTarget = math.max(egtTarget, 980)
	end
	if launchActive and ignCut > 0 then
		egtTarget += 120 * ignCut
	end
	s.egt = expApproach(s.egt, egtTarget, if fuelCycle > 0 then 0.6 else 2.5, dt)

	-- Pops, bangs and flames: unburnt fuel meeting hot exhaust.
	if not diesel and s.running then
		local heat = clamp((s.egt - 380) / 420, 0, 1)
		local popRate = 0
		if overrun then
			if ctl.overrunPops > 0 then
				popRate += 14 * ctl.overrunPops * heat
			elseif s.dfcoTimer < 0.45 then
				-- Natural burst while the fuel cut engages.
				popRate += 5 * heat * spec.sound.popPropensity
			end
		end
		local bangRate = 0
		if unburnt > 0.05 and not overrun then
			bangRate = unburnt * 16 * heat * spec.sound.popPropensity
		end
		if antiLag then
			bangRate += 9
		end
		popRate *= spec.popAudibility
		bangRate *= spec.popAudibility
		s.popAccum += popRate * dt
		while s.popAccum >= 1 do
			s.popAccum -= 1
			pushEvent(self, { t = "Pop", i = clamp(0.35 + 0.65 * heat * (0.5 + ctl.overrunPops), 0.2, 1.2) })
		end
		s.bangAccum += bangRate * dt
		while s.bangAccum >= 1 do
			s.bangAccum -= 1
			local intensity = clamp(0.5 + 0.7 * heat, 0.3, 1.3)
			pushEvent(self, { t = "Bang", i = intensity, flame = intensity > 0.85 and spec.popAudibility >= 1 })
		end
	else
		s.popAccum = 0
		s.bangAccum = 0
	end

	----------------------------------------------------------------------------
	-- 7. Thermal model and oil pressure
	----------------------------------------------------------------------------
	local burnedFuel = s.fuelFlow * burnFrac
	local fuelPower = burnedFuel * fuel.lhv * 1e6 -- W
	local frictionPower = math.max(0, tFric) * omega
	local thermostat = spec.thermostat
	local opening = math.max(0.04, smoothstep(thermostat - 3, thermostat + 10, coolant))
	local fan = smoothstep(thermostat + 8, thermostat + 14, coolant)
	s.fan = fan
	local airflowFactor = 0.45 + 0.55 * fan * spec.fanCapacity
	local qCoolIn = fuelPower * self.heatToCoolant + 0.4 * frictionPower + (s.a2wHeat or 0)
	local qOilIn = 0.3 * frictionPower + 0.02 * fuelPower
	local qRad = spec.radiatorUA * 1000 * opening * airflowFactor * (coolant - ambient)
	local qOilCoolant = self.oilCoolantUA * (s.oil - coolant)
	local qOilCooler = spec.oilCooler * 1200 * airflowFactor * (s.oil - ambient)
	local conv = self.convectionUA
	local assist = if coolant < thermostat - 5 then C.WARMUP_ASSIST else 1
	local scale = self.thermalScale
	local cCool = spec.coolantMass * 1000
	local cOil = spec.oilMass * 1000
	s.coolant = coolant + (qCoolIn * assist - qRad - conv * (coolant - ambient) + qOilCoolant) / cCool * dt * scale
	s.oil = s.oil + (qOilIn * assist - qOilCoolant - qOilCooler - 0.5 * conv * (s.oil - ambient)) / cOil * dt * scale

	local visc = clamp(2.2 * math.exp(-0.012 * (s.oil - 20)), 0.35, 2.6)
	local relief = 5.2 * spec.oilPump ^ 0.35
	local pumpPressure = 1.1 * spec.oilPump * math.max(nk, 0) ^ 0.75 * visc
	local oilPressure = math.min(relief, pumpPressure) * (0.55 + 0.45 * health.MainBearings / 100)
	s.oilPressure = expApproach(s.oilPressure, oilPressure, 0.15, dt)
	-- Bearing loads (and the oil film they need) fall with speed, so the
	-- minimum requirement tapers below idle instead of a fixed floor.
	local idleFloor = 0.6 * clamp(rpm / engine.idleRpm, 0.4, 1)
	s.oilRequired = math.max(idleFloor, (0.25 + 0.38 * nk) * spec.oilDemand)

	----------------------------------------------------------------------------
	-- 8. Damage (authoritative only), warnings
	----------------------------------------------------------------------------
	if self.authoritative and not s.failed and rpm > 1 then
		local ctx = self.ctx
		ctx.rpm = rpm
		ctx.specificTorque = math.max(0, tInd) / spec.displacement
		ctx.timingOverMbt = timing - mbt
		ctx.knock = knock
		ctx.coolant = s.coolant
		ctx.oilTemp = s.oil
		ctx.oilPressure = s.oilPressure
		-- Oil pressure takes a moment to build after start-up.
		ctx.oilRequired = if s.runTime > 2.5 then s.oilRequired else 0
		ctx.egt = s.egt
		ctx.lambda = if fuelCycle > 0 then lambda else 1
		ctx.load = load
		ctx.turboSpeed = s.turboSpeed
		ctx.surge = s.surge
		ctx.antiLag = antiLag
		ctx.filtration = spec.filtration
		local failedKey, message = Damage.step(self, ctx, dt)
		if failedKey then
			s.failed = true
			s.failedComponent = failedKey
			s.failure = message
			s.running = false
			s.cranking = false
			s.ignition = false
			pushEvent(self, { t = "Failure", component = failedKey, message = message })
		end
	end

	-- Live warnings (both instances; the UI shows the server's copy).
	if s.running then
		setWarning(s, "OverTemp", s.coolant > 108)
		setWarning(s, "OilTemp", s.oil > 132)
		setWarning(s, "OilPressure", rpm > 400 and s.oilPressure < s.oilRequired * 0.95)
		setWarning(s, "Knock", knock > 0.15 and (not ctl.knockControl or knock > 0.4))
		setWarning(s, "KnockRetard", s.knockRetard > 3)
		setWarning(s, "Lean", not diesel and load > 0.85 and lambda > 1.03 and lambda < 5)
		setWarning(s, "FuelLimit", s.fuelLimited)
		setWarning(s, "Egt", s.egt > spec.egtLimit - 30)
		setWarning(s, "ValveFloat", not spec.isRotary and rpm > spec.valveFloatRpm)
		setWarning(s, "SealSpeed", spec.isRotary and rpm > spec.sealRpmLimit)
		setWarning(s, "RodStress", rpm > spec.rodRpmLimit)
		setWarning(s, "TimingStress", rpm > spec.timingRpmLimit)
		local specific = math.max(0, tInd) / spec.displacement
		local weakest = math.min(spec.blockCapacity, spec.gasketCapacity, spec.pistonCapacity, spec.rodCapacity)
		setWarning(s, "CylinderPressure", specific > weakest)
		setWarning(s, "SparkBlowout", misfire > 0.05)
		setWarning(s, "Smoke", smokeLimited and pedal > 0.6)
		setWarning(s, "Cold", coldness > 0.5 and rpm > engine.redline * 0.6)
		setWarning(s, "FuelIncompatible", ctl.fuelIncompatible == true)
	end
end

--------------------------------------------------------------------------------
-- Replication
--------------------------------------------------------------------------------

-- Compact state for replication and UI (numbers only).
EngineSimulation.SNAPSHOT_FIELDS = {
	"rpm",
	"throttle",
	"map",
	"boost",
	"boostTarget",
	"torque",
	"power",
	"lambda",
	"timing",
	"knock",
	"knockRetard",
	"egt",
	"coolant",
	"oil",
	"oilPressure",
	"chargeTemp",
	"turboSpeed",
	"surge",
	"cutFraction",
	"injectorDuty",
	"fan",
	"loadFraction",
}

function EngineSimulation.snapshot(self: any): { [string]: any }
	local s = self.s
	local snap = {}
	for _, field in EngineSimulation.SNAPSHOT_FIELDS do
		snap[field] = s[field]
	end
	snap.running = s.running
	snap.cranking = s.cranking
	snap.limiter = s.limiter
	snap.launch = s.launchActive
	snap.failed = s.failed
	local ts = self.turbo
	if ts then
		local speeds = {}
		for i, unit in ts.units do
			speeds[i] = unit.speed
		end
		snap.turbos = speeds
		snap.wastegate = ts.wastegateOpen
		snap.bov = ts.bovOpen
	end
	return snap
end

-- Soft correction of a predicted instance toward an authoritative snapshot.
-- Slow variables are blended strongly; fast ones gently to avoid audio jumps.
function EngineSimulation.applySnapshot(self: any, snap: any, strength: number?)
	local s = self.s
	local k = strength or 0.25
	local function blend(field: string, weight: number)
		local v = snap[field]
		if isFinite(v) then
			s[field] = s[field] + (v - s[field]) * weight
		end
	end
	blend("coolant", 0.6)
	blend("oil", 0.6)
	blend("egt", 0.4)
	blend("chargeTemp", 0.5)
	blend("rpm", k)
	s.omega = s.rpm * RPM_TO_RADS
	blend("map", k)
	if snap.running ~= nil then
		s.running = snap.running == true
		s.ignition = s.running or snap.cranking == true
		s.cranking = snap.cranking == true
	end
	if snap.failed ~= nil then
		s.failed = snap.failed == true
	end
	local ts = self.turbo
	if ts and type(snap.turbos) == "table" then
		for i, unit in ts.units do
			local v = snap.turbos[i]
			if isFinite(v) then
				local speed = unit.speed + (v - unit.speed) * k
				unit.speed = clamp(speed, 0, Turbo.MAX_SPEED)
				local omega = unit.speed * unit.omegaMax
				unit.energy = 0.5 * unit.J * omega * omega
			end
		end
	end
end

-- Active warning codes, most severe first.
function EngineSimulation.activeWarnings(self: any): { string }
	local list = {}
	for code in self.s.warn do
		table.insert(list, code)
	end
	table.sort(list, function(a: string, b: string): boolean
		local sa = (Damage.WARNINGS[a] and Damage.WARNINGS[a].severity) or 0
		local sb = (Damage.WARNINGS[b] and Damage.WARNINGS[b].severity) or 0
		if sa == sb then
			return a < b
		end
		return sa > sb
	end)
	return list
end

return EngineSimulation
