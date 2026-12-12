--!strict
-- Turbocharger physics for the engine simulation.
--
-- Each unit is a compressor + turbine on a shared shaft. The shaft is
-- integrated as rotational kinetic energy (E = 1/2 J w^2), so spool-up and
-- spool-down come directly from the power balance:
--     dE/dt = P_turbine - P_compressor - P_bearing - P_windage
--
-- Compressor map (simplified, smooth):
--   * speed fraction s = w / w_max
--   * zero-flow pressure ratio  PR0(s) = 1 + (PRmax - 1) * s^2
--   * choke (corrected) flow    m_choke(s) = flowMax * (0.25 + 0.75 s)
--   * PR(s, m) = 1 + (PR0 - 1) * (1 - (m/m_choke)^3); beyond choke the stage
--     becomes a restriction (PR < 1), which is what a lagging turbo feels like
--   * efficiency island peaks around 62% of choke flow
--   * surge when flow is very low while the stage holds a high pressure ratio
--
-- Turbine: expansion ratio ER = 1 + (m_t / cap)^2 and power
--   P_t = m_t * cp_exh * T3 * eta_t * (1 - ER^-0.25)
-- Variable-geometry turbines change the effective `cap` with vane position.
--
-- Configurations: Single, Twin (parallel; each unit sees half the flow) and
-- Compound (low-pressure stage feeds the high-pressure stage in series; the
-- HP turbine and compressor are progressively bypassed at high exhaust flow).

local Shared = script.Parent.Parent
local MathUtil = require(Shared.Util.MathUtil)
local Units = require(script.Parent.Units)

local clamp = MathUtil.clamp

local Turbo = {}

Turbo.J_PER_INERTIA = 2.4e-5 -- kg m^2 of shaft inertia per unit of `inertia`
Turbo.TURBINE_EFFICIENCY = 0.70
-- Converts a part's turbineCap rating into the flow at which the turbine
-- expansion ratio reaches 2.0 (kg/s).
Turbo.TURBINE_CAP_SCALE = 0.75
Turbo.TWIN_SCROLL_BONUS = 1.08 -- pulse separation recovers exhaust energy
Turbo.BEARING_LOSS_W = 700 -- journal-bearing loss at 100% speed
Turbo.BALL_BEARING_FACTOR = 0.6
Turbo.WINDAGE_LOSS_W = 2400 -- churning loss at 100% speed per 0.3 kg/s of flowMax
Turbo.MAX_SPEED = 1.18 -- physical overspeed cap (damage starts above 1.0)
Turbo.AIR_EXP = 0.2857 -- (gamma - 1) / gamma for air
Turbo.EXH_EXP = 0.25 -- (gamma - 1) / gamma for exhaust gas
Turbo.BOV_CRACK_KPA = 28 -- differential (charge - manifold) that opens a BOV
Turbo.IC_DROP_KPA = 6 -- intercooler pressure drop at the reference airflow per unit `pressureDrop`

local CP_AIR = Units.CP_AIR
local CP_EXH = Units.CP_EXHAUST
local P_ATM = Units.P_ATM

export type Unit = {
	def: { [string]: any },
	J: number,
	omegaMax: number,
	energy: number,
	speed: number,
	rpm: number,
	pr: number,
	flow: number,
	x: number,
	eff: number,
	er: number,
	inletTemp: number,
	compressorPower: number,
	turbinePower: number,
	surge: number,
}

local function newUnit(def: { [string]: any }): Unit
	return {
		def = def,
		J = Turbo.J_PER_INERTIA * def.inertia,
		omegaMax = def.maxRpm * math.pi / 30,
		energy = 0,
		speed = 0,
		rpm = 0,
		pr = 1,
		flow = 0,
		x = 0,
		eff = def.effPeak * 0.6,
		er = 1,
		inletTemp = Units.kelvin(Units.T_AMBIENT),
		compressorPower = 0,
		turbinePower = 0,
		surge = 0,
	}
end

function Turbo.new(spec: any, ambientC: number?): any
	local units = {}
	local flowMaxTotal = 0
	for i, def in spec.turbos do
		units[i] = newUnit(def)
		flowMaxTotal += def.flowMax
	end
	local ambient = ambientC or Units.T_AMBIENT
	local state = {
		config = spec.turboConfig,
		units = units,
		hp = nil :: Unit?,
		lp = nil :: Unit?,
		wastegate = 0, -- fraction of exhaust flow bypassing the turbine(s)
		wastegateOpen = 0, -- actuator position 0..1
		vane = 1, -- VGT vane opening 0 (closed, max drive) .. 1 (open)
		bypass = 0, -- compound HP-stage bypass 0..1
		integ = 0, -- boost controller integrator
		lastMap = 0, -- previous manifold boost (rate estimate)
		boostRate = 0, -- filtered boost rise rate (kPa/s)
		lastSpeed = 0, -- previous fastest shaft speed (rate estimate)
		speedRate = 0, -- filtered shaft acceleration (fraction/s)
		pressure = P_ATM, -- charge pressure after the intercooler (kPa abs)
		target = 0, -- current boost target (kPa gauge)
		outletTemp = Units.kelvin(ambient),
		chargeTemp = Units.kelvin(ambient),
		flow = 0,
		bovOpen = 0,
		bovFlow = 0,
		surge = 0,
		creep = 0,
		flowMaxTotal = flowMaxTotal,
		p3 = P_ATM,
	}
	if state.config == "Compound" then
		for _, unit in units do
			if unit.def.stage == "HP" then
				state.hp = unit
			else
				state.lp = unit
			end
		end
		assert(state.hp and state.lp, "compound turbo needs HP and LP stages")
	end
	return state
end

-- Effective turbine flow capacity multiplier for a VGT vane opening
-- (0 = vanes closed: small nozzle area, high drive; 1 = fully open).
function Turbo.vgtFactor(vane: number): number
	return 0.3 + 0.9 * vane
end

-- Pressure ratio delivered by one stage at speed fraction s and corrected flow.
local function stagePR(def: { [string]: any }, s: number, flow: number): (number, number)
	local pr0 = 1 + (def.prMax - 1) * s * s
	local choke = def.flowMax * (0.25 + 0.75 * s)
	local x = flow / choke
	if x < 1 then
		return 1 + (pr0 - 1) * (1 - x * x * x), x
	end
	local over = x - 1
	return 1 / (1 + 0.1 * over + 0.35 * over * over), x
end
Turbo.stagePR = stagePR

local function stageEff(def: { [string]: any }, s: number, x: number): number
	local dx = x - 0.62
	local ds = s - 0.75
	return def.effPeak * clamp(1 - 1.4 * dx * dx - 0.25 * ds * ds, 0.45, 1)
end
Turbo.stageEff = stageEff

-- Total pressure ratio for a given mass flow through the compressor system.
-- When `commit` is true the per-stage operating points are stored.
local function totalPR(ts: any, flow: number, t1: number, p1: number, commit: boolean): number
	local corr = math.sqrt(t1 / 298.15) * (P_ATM / p1)
	local config = ts.config
	if config == "Compound" then
		local lp: Unit = ts.lp
		local hp: Unit = ts.hp
		local prL, xL = stagePR(lp.def, lp.speed, flow * corr)
		local effL = stageEff(lp.def, lp.speed, xL)
		local tMid = t1 * (1 + (math.max(prL, 1) ^ Turbo.AIR_EXP - 1) / effL)
		local pMid = p1 * prL
		local corrH = flow * math.sqrt(tMid / 298.15) * (P_ATM / pMid)
		local prH, xH = stagePR(hp.def, hp.speed, corrH)
		-- The HP bypass valve routes air around the HP compressor.
		prH += (1 - prH) * ts.bypass
		if commit then
			lp.pr, lp.flow, lp.x, lp.eff, lp.inletTemp = prL, flow, xL, effL, t1
			hp.pr, hp.flow, hp.x, hp.inletTemp = prH, flow * (1 - ts.bypass), xH, tMid
			hp.eff = stageEff(hp.def, hp.speed, xH)
		end
		return prL * prH
	end
	local units = ts.units
	local n = #units
	local sum = 0
	for _, unit in units do
		local pr, x = stagePR(unit.def, unit.speed, flow / n * corr)
		if commit then
			unit.pr, unit.flow, unit.x, unit.inletTemp = pr, flow / n, x, t1
			unit.eff = stageEff(unit.def, unit.speed, x)
		end
		sum += pr
	end
	return sum / n
end
Turbo.totalPR = totalPR

-- Flow through an open blow-off valve for a given pressure differential.
local function bovFlow(ts: any, capacity: number, dp: number): number
	if capacity <= 0 or dp <= Turbo.BOV_CRACK_KPA then
		return 0
	end
	local open = clamp((dp - Turbo.BOV_CRACK_KPA) / 25, 0, 1)
	return open * capacity * 0.5 * ts.flowMaxTotal * math.sqrt(dp / 100)
end

-- Solves the charge-air node: the compressor flow m at which the system's
-- delivered pressure exactly feeds the downstream demand
--     demand(p2) = kd * p2 + bov((1 - r) * p2)
-- where kd (kg/s per kPa) already includes the throttle ratio r = MAP / p2.
-- Returns the equilibrium charge pressure (kPa abs) and compressor flow.
function Turbo.solveCharge(
	ts: any,
	p1: number,
	t1: number,
	kd: number,
	r: number,
	icDrop: number,
	airflowRef: number,
	bovCapacity: number
): (number, number)
	local function demand(p2: number): number
		return kd * p2 + bovFlow(ts, bovCapacity, (1 - r) * p2)
	end
	local function drop(flow: number): number
		local q = flow / airflowRef
		return icDrop * q * q
	end
	local hi = demand(p1 * totalPR(ts, 0, t1, p1, false)) + 1e-6
	local lo = 0
	for _ = 1, 22 do
		local mid = (lo + hi) * 0.5
		local p2 = p1 * totalPR(ts, mid, t1, p1, false) - drop(mid)
		if mid - demand(p2) > 0 then
			hi = mid
		else
			lo = mid
		end
	end
	local flow = (lo + hi) * 0.5
	local p2 = p1 * totalPR(ts, flow, t1, p1, true) - drop(flow)
	ts.flow = flow
	ts.bovFlow = bovFlow(ts, bovCapacity, (1 - r) * p2)
	ts.bovOpen = bovCapacity > 0 and clamp(((1 - r) * p2 - Turbo.BOV_CRACK_KPA) / 25, 0, 1) or 0
	return math.max(p2, 1), flow
end

-- Compressor outlet temperature (K) for the committed operating point.
function Turbo.outletTemperature(ts: any, t1: number): number
	if ts.config == "Compound" then
		local hp: Unit = ts.hp
		local prH = math.max(hp.pr, 1)
		return hp.inletTemp * (1 + (prH ^ Turbo.AIR_EXP - 1) / hp.eff)
	end
	local sum = 0
	for _, unit in ts.units do
		sum += t1 * (1 + (math.max(unit.pr, 1) ^ Turbo.AIR_EXP - 1) / unit.eff)
	end
	return sum / #ts.units
end

-- Turbine side: distributes the exhaust flow, computes turbine power and the
-- exhaust manifold pressure (p3, kPa abs) seen by the engine.
function Turbo.exhaust(ts: any, spec: any, mExh: number, t3: number, p4: number): number
	local etaT = Turbo.TURBINE_EFFICIENCY * (spec.twinScroll and Turbo.TWIN_SCROLL_BONUS or 1)
	if ts.config == "Compound" then
		local hp: Unit = ts.hp
		local lp: Unit = ts.lp
		local mHp = mExh * (1 - ts.bypass)
		local erH = 1 + (mHp / (hp.def.turbineCap * Turbo.TURBINE_CAP_SCALE)) ^ 2
		hp.er = erH
		hp.turbinePower = mHp * CP_EXH * t3 * etaT * (1 - erH ^ -Turbo.EXH_EXP)
		local tAfterHp = t3 * (1 - etaT * (1 - erH ^ -Turbo.EXH_EXP))
		local tLp = tAfterHp * (1 - ts.bypass) + t3 * ts.bypass
		local mLp = mExh * (1 - ts.wastegate)
		local capL = lp.def.turbineCap * Turbo.TURBINE_CAP_SCALE * (if lp.def.vgt then Turbo.vgtFactor(ts.vane) else 1)
		local erL = 1 + (mLp / capL) ^ 2
		lp.er = erL
		lp.turbinePower = mLp * CP_EXH * tLp * etaT * (1 - erL ^ -Turbo.EXH_EXP)
		ts.p3 = p4 * erL * erH
		return ts.p3
	end
	local units = ts.units
	local n = #units
	local mT = mExh * (1 - ts.wastegate) / n
	local maxEr = 1
	for _, unit in units do
		local cap = unit.def.turbineCap
			* Turbo.TURBINE_CAP_SCALE
			* (if unit.def.vgt then Turbo.vgtFactor(ts.vane) else 1)
		local er = 1 + (mT / cap) ^ 2
		unit.er = er
		unit.turbinePower = mT * CP_EXH * t3 * etaT * (1 - er ^ -Turbo.EXH_EXP)
		maxEr = math.max(maxEr, er)
	end
	ts.p3 = p4 * maxEr
	return ts.p3
end

-- Integrates shaft speed from the power balance. Returns the strongest surge
-- intensity (0..1) among the stages.
function Turbo.integrate(ts: any, dt: number): number
	local strongest = 0
	for _, unit in ts.units do
		local def = unit.def
		local pr = unit.pr
		local compressorPower
		if pr >= 1 then
			compressorPower = unit.flow * CP_AIR * unit.inletTemp * (pr ^ Turbo.AIR_EXP - 1) / unit.eff
		else
			-- Air forced through a slow compressor windmills it slightly.
			compressorPower = unit.flow * CP_AIR * unit.inletTemp * (pr ^ Turbo.AIR_EXP - 1) * unit.eff
		end
		local s = unit.speed
		local bearing = Turbo.BEARING_LOSS_W * (def.bearing == "Ball" and Turbo.BALL_BEARING_FACTOR or 1) * s * s
		local windage = Turbo.WINDAGE_LOSS_W * (def.flowMax / 0.3) * s * s * s
		-- Surge: high pressure ratio at very low flow -> flow reversal.
		local xSurge = 0.1 + 0.14 * s
		local surge = 0
		if unit.x < xSurge and pr > 1.2 then
			surge = clamp((xSurge - unit.x) / xSurge, 0, 1) * clamp((pr - 1.2) / 0.5, 0, 1)
		end
		unit.surge = surge
		strongest = math.max(strongest, surge)
		local surgeBrake = surge * 0.6 * unit.energy -- reversing flow brakes the wheel hard
		unit.compressorPower = compressorPower
		local net = unit.turbinePower - compressorPower - bearing - windage - surgeBrake
		local maxEnergy = 0.5 * unit.J * (unit.omegaMax * Turbo.MAX_SPEED) ^ 2
		unit.energy = clamp(unit.energy + net * dt, 0, maxEnergy)
		local omega = math.sqrt(2 * unit.energy / unit.J)
		unit.speed = omega / unit.omegaMax
		unit.rpm = omega * 30 / math.pi
	end
	ts.surge = strongest
	return strongest
end

-- Boost control. Gasoline: pneumatic wastegate opening from its spring, or
-- an electronic boost controller (solenoid + ECU) holding the target. Diesel:
-- the ECU governs vane position (VGT) and an electronic wastegate.
-- `mapGauge` is manifold boost; `chargeGauge` is the actuator reference.
function Turbo.control(
	ts: any,
	spec: any,
	targetGauge: number,
	mapGauge: number,
	chargeGauge: number,
	throttle: number,
	dt: number
)
	ts.target = targetGauge
	local wg = spec.wastegate
	local capacity = wg.capacity
	local err = mapGauge - targetGauge
	local hasVgt = false
	for _, unit in ts.units do
		if unit.def.vgt then
			hasVgt = true
		end
	end
	-- Shaft-speed trend: guards act on where the shaft is heading (0.15 s
	-- lead) so they catch a fast transient before it overspeeds.
	local fastest = Turbo.maxSpeed(ts)
	local speedRate = (fastest - (ts.lastSpeed or fastest)) / math.max(dt, 1e-4)
	ts.lastSpeed = fastest
	ts.speedRate = MathUtil.expApproach(ts.speedRate or 0, speedRate, 0.08, dt)
	local speedLead = clamp(ts.speedRate, 0, 2) * 0.15
	local openCmd
	if spec.isDiesel then
		-- Diesel ECUs model turbo speed and open the vanes/wastegate before
		-- the shaft overspeeds.
		-- (Compound: the wastegate serves the LP turbine; the HP stage is
		-- protected by its own bypass below.)
		local guarded = (if ts.config == "Compound" then ts.lp.speed else fastest) + speedLead
		local speedGuard = clamp((guarded - 0.93) / 0.06, 0, 1)
		if hasVgt then
			-- Vanes close (more drive) below target and open above it.
			local integ = ts.integ
			if math.abs(err) < 40 then
				integ = clamp(integ + err * dt * 0.01, -0.35, 0.35)
			end
			ts.integ = integ
			local vane = clamp(0.5 + err * 0.012 + integ, 0.05, 1)
			if throttle < 0.05 then
				vane = 1 -- no load: vanes open, minimal pumping loss
			end
			vane = math.max(vane, speedGuard)
			ts.vane = MathUtil.expApproach(ts.vane, vane, 0.1, dt)
			openCmd = math.max(if ts.vane > 0.97 and err > 8 then clamp((err - 8) / 25, 0, 1) else 0, speedGuard)
		else
			local integ = ts.integ
			if math.abs(err) < 40 then
				integ = clamp(integ + err * dt * 0.015, 0, 1)
			end
			ts.integ = integ
			openCmd = math.max(clamp(err * 0.02 + integ, 0, 1), speedGuard)
		end
	elseif wg.solenoid then
		-- The solenoid bleeds actuator pressure, so it can only hold the valve
		-- shut beyond the spring pressure, never open it earlier: the spring
		-- curve is the physical ceiling on the opening. Within that, the ECU
		-- runs PI control on a predicted boost (rate lead) so a fast-spooling
		-- turbo does not overshoot the target, plus a shaft-speed guard.
		local rate = (mapGauge - (ts.lastMap or mapGauge)) / math.max(dt, 1e-4)
		ts.lastMap = mapGauge
		ts.boostRate = MathUtil.expApproach(ts.boostRate or 0, rate, 0.05, dt)
		local predicted = mapGauge + clamp(ts.boostRate, -200, 400) * 0.18
		local errP = predicted - targetGauge
		local physicalMax = clamp((chargeGauge - wg.spring) / (0.15 * wg.spring + 6), 0, 1)
		if errP < -25 then
			ts.integ = math.max(ts.integ - dt * 0.5, 0)
			openCmd = 0
		else
			if math.abs(err) < 25 then
				ts.integ = clamp(ts.integ + err * dt * 0.02, 0, 1)
			end
			openCmd = clamp(errP * 0.03 + ts.integ, 0, 1)
		end
		local speedGuard = clamp((fastest + speedLead - 0.95) / 0.07, 0, 1)
		openCmd = math.max(openCmd, speedGuard)
		-- Below its spring pressure the valve cannot open at all.
		if chargeGauge < wg.spring then
			openCmd = math.min(openCmd, physicalMax)
		end
	else
		openCmd = clamp((chargeGauge - wg.spring) / (0.15 * wg.spring + 6), 0, 1)
	end
	ts.wastegateOpen = MathUtil.expApproach(ts.wastegateOpen, openCmd, 0.06, dt)
	ts.wastegate = ts.wastegateOpen * capacity
	-- Compound: the HP-turbine bypass is the primary boost actuator. Closed,
	-- all exhaust drives the small HP stage (fast response); opening it hands
	-- the work to the large LP stage. It is forced open as the HP compressor
	-- nears choke, its turbine chokes, or its shaft nears maximum speed.
	if ts.config == "Compound" then
		local hp: Unit = ts.hp
		local integ = ts.bypassInteg or 0
		if math.abs(err) < 40 then
			integ = clamp(integ + err * dt * 0.012, -0.5, 0.5)
		end
		ts.bypassInteg = integ
		local cmd = clamp(0.35 + err * 0.012 + integ, 0, 1)
		if throttle < 0.05 then
			cmd = 1
		end
		local forced = math.max(
			MathUtil.smoothstep(0.82, 1.02, hp.x),
			clamp((hp.speed - 0.93) / 0.06, 0, 1),
			MathUtil.smoothstep(2.4, 3.2, hp.er)
		)
		ts.bypass = MathUtil.expApproach(ts.bypass, math.max(cmd, forced), 0.12, dt)
		-- The LP wastegate only trims boost once the HP stage is bypassed.
		if ts.bypass < 0.9 then
			ts.wastegateOpen = MathUtil.expApproach(ts.wastegateOpen, 0, 0.06, dt)
			ts.wastegate = ts.wastegateOpen * capacity
		end
	end
	-- Boost creep: wastegate fully open and still well over target.
	ts.creep = (ts.wastegateOpen > 0.95 and err > 12) and clamp((err - 12) / 30, 0, 1) or 0
end

-- Speed of the fastest unit (fraction of rated maximum).
function Turbo.maxSpeed(ts: any): number
	local s = 0
	for _, unit in ts.units do
		s = math.max(s, unit.speed)
	end
	return s
end

return Turbo
