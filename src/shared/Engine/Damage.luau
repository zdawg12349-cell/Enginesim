--!strict
-- Deterministic component damage and live warnings.
--
-- Nothing here is random. Every damage mechanism is a rate (health points per
-- second) computed from the operating state, so the same build, tune and
-- driving always produce the same result, and every failure carries the cause
-- that produced it. Health is 0..100 per component (keyed by part slot so the
-- repair UI can point at the exact part). Wear accumulates very slowly and is
-- removed by a rebuild.

local Shared = script.Parent.Parent
local MathUtil = require(Shared.Util.MathUtil)
local PartSlots = require(Shared.Data.PartSlots)

local clamp = MathUtil.clamp

local Damage = {}

Damage.COMPONENTS = {
	"Block",
	"Crankshaft",
	"MainBearings",
	"ConnectingRods",
	"Pistons",
	"CylinderHead",
	"HeadGasket",
	"Valvetrain",
	"Timing",
	"Turbo",
}

-- Thresholds shared with the warning system and the UI.
Damage.COOLANT_DAMAGE_C = 115
Damage.COOLANT_SEVERE_C = 125
Damage.OIL_DAMAGE_C = 140
Damage.TURBO_EGT_LIMIT_C = 1050

function Damage.newHealth(): { [string]: number }
	local health = {}
	for _, key in Damage.COMPONENTS do
		health[key] = 100
	end
	return health
end

-- Sanitises stored health (server load path).
function Damage.sanitizeHealth(stored: any): { [string]: number }
	local health = Damage.newHealth()
	if type(stored) == "table" then
		for _, key in Damage.COMPONENTS do
			local v = stored[key]
			if MathUtil.isFinite(v) then
				health[key] = clamp(v, 0, 100)
			end
		end
	end
	return health
end

local function componentName(engine: any, key: string): string
	if key == "Turbo" then
		return "Turbocharger"
	end
	local slot = PartSlots.byKey[key]
	return slot and PartSlots.displayName(slot, engine) or key
end
Damage.componentName = componentName

-- Context fields (all computed by the simulation step):
--   rpm, specificTorque (indicated Nm/L), timingOverMbt (deg), knock (0..3),
--   coolant, oilTemp, oilPressure, oilRequired, egt, lambda, load,
--   turboSpeed (fastest unit fraction), surge (0..1), antiLag (bool),
--   airFiltered (bool), filtration (wear multiplier)
-- Applies damage for dt seconds. Returns the failed component key and the
-- failure message when a component reaches zero health.
function Damage.step(sim: any, ctx: any, dt: number): (string?, string?)
	local spec = sim.spec
	local engine = spec.engine
	local health = sim.health
	local causes = sim.damageCause
	local rates = sim.damageRate
	for _, key in Damage.COMPONENTS do
		rates[key] = 0
	end
	local function hit(key: string, rate: number, cause: string)
		if rate <= 0 then
			return
		end
		rates[key] += rate
		-- Remember the dominant cause for this component.
		local best = sim.damageCauseRate[key] or 0
		if rate >= best * 0.8 then
			causes[key] = cause
			sim.damageCauseRate[key] = rate
		end
	end

	local rpm = ctx.rpm
	local isRotary = spec.isRotary
	local isDiesel = spec.isDiesel

	-- 1. Cylinder pressure vs. structural capacity (specific indicated torque).
	-- Advance past best-torque timing raises peak pressure for the same torque.
	local stress = ctx.specificTorque * (1 + 0.025 * math.max(0, ctx.timingOverMbt)) * (1 + 0.15 * ctx.knock)
	local function overload(capacity: number): number
		local ratio = stress / capacity
		if ratio <= 1 then
			return 0
		end
		local over = ratio - 1
		return 40 * over * over + (ratio > 1.45 and 60 or 0)
	end
	local pressureText =
		string.format("cylinder pressure (%d Nm/L) exceeded what the part is rated for", math.floor(stress))
	hit(
		"Block",
		overload(spec.blockCapacity),
		pressureText .. string.format(" (%d Nm/L)", math.floor(spec.blockCapacity))
	)
	hit(
		"HeadGasket",
		overload(spec.gasketCapacity),
		pressureText .. string.format(" (%d Nm/L)", math.floor(spec.gasketCapacity))
	)
	hit(
		"Pistons",
		overload(spec.pistonCapacity),
		pressureText .. string.format(" (%d Nm/L)", math.floor(spec.pistonCapacity))
	)
	hit(
		"ConnectingRods",
		overload(spec.rodCapacity),
		pressureText .. string.format(" (%d Nm/L)", math.floor(spec.rodCapacity))
	)

	-- 2. Detonation (knock).
	if ctx.knock > 0 then
		local k = ctx.knock
		local rate = 6 * k * k * clamp(ctx.load, 0.3, 2.5)
		if isRotary then
			hit("Valvetrain", rate * 1.5 / spec.sealStrength, "sustained detonation (knock) cracked the apex seals")
		else
			hit("Pistons", rate, "sustained detonation (knock) eroded the piston crowns")
			hit("HeadGasket", rate * 0.35, "detonation shock loads hammered the head gasket")
		end
	end

	-- 3. Over-revving the bottom end.
	if rpm > spec.rodRpmLimit then
		local over = rpm / spec.rodRpmLimit - 1
		local text = string.format(
			"the engine ran at %d RPM, beyond the bottom end's safe limit of %d RPM",
			math.floor(rpm),
			math.floor(spec.rodRpmLimit)
		)
		hit("ConnectingRods", 220 * over, text)
		hit("MainBearings", 120 * over / spec.bearingLoad, text)
		hit("Crankshaft", 60 * over / spec.balance, text)
	end

	-- 4. Valve float (piston engines) or apex-seal speed limit (rotary).
	if isRotary then
		if rpm > spec.sealRpmLimit then
			local over = rpm / spec.sealRpmLimit - 1
			hit(
				"Valvetrain",
				180 * over / spec.sealStrength,
				string.format(
					"apex seals chattered at %d RPM (seal limit %d RPM)",
					math.floor(rpm),
					math.floor(spec.sealRpmLimit)
				)
			)
		end
	elseif rpm > spec.valveFloatRpm then
		local over = rpm / spec.valveFloatRpm - 1
		local text = string.format(
			"valve float at %d RPM (springs control the valves to %d RPM)",
			math.floor(rpm),
			math.floor(spec.valveFloatRpm)
		)
		hit("Valvetrain", 150 * over, text)
		if over > 0.06 then
			-- Severe float: valves meet pistons.
			local severe = string.format(
				"severe valve float at %d RPM let the valves strike the pistons (springs rated to %d RPM)",
				math.floor(rpm),
				math.floor(spec.valveFloatRpm)
			)
			hit("Valvetrain", 80, severe)
			hit("Pistons", 50, severe)
			hit("CylinderHead", 30, severe)
		end
	end

	-- 5. Timing drive.
	if rpm > spec.timingRpmLimit then
		local over = rpm / spec.timingRpmLimit - 1
		hit(
			"Timing",
			150 * over,
			string.format(
				"the timing drive was run to %d RPM (rated %d RPM)",
				math.floor(rpm),
				math.floor(spec.timingRpmLimit)
			)
		)
	end

	-- 6. Overheating.
	if ctx.coolant > Damage.COOLANT_DAMAGE_C then
		local over = ctx.coolant - Damage.COOLANT_DAMAGE_C
		local text = string.format("the engine overheated (coolant %d C)", math.floor(ctx.coolant))
		local tolerance = 1 + 0.15 * spec.heatTolerance
		hit("HeadGasket", 0.35 * over / tolerance, text)
		hit("CylinderHead", 0.2 * over, text)
		if ctx.coolant > Damage.COOLANT_SEVERE_C then
			hit("Block", 0.25 * (ctx.coolant - Damage.COOLANT_SEVERE_C), text)
			hit("Pistons", 0.3 * (ctx.coolant - Damage.COOLANT_SEVERE_C), "pistons scuffed in overheated bores")
		end
	end
	if ctx.oilTemp > Damage.OIL_DAMAGE_C then
		hit(
			"MainBearings",
			0.4 * (ctx.oilTemp - Damage.OIL_DAMAGE_C),
			string.format("oil overheated (%d C) and lost its film strength", math.floor(ctx.oilTemp))
		)
	end

	-- 7. Oil starvation.
	-- A 5% margin matches the low-oil-pressure warning threshold, so damage
	-- never starts before the warning is shown.
	if rpm > 300 and ctx.oilPressure < ctx.oilRequired * 0.95 then
		local deficit = (ctx.oilRequired * 0.95 - ctx.oilPressure) / ctx.oilRequired
		local text =
			string.format("oil pressure was %.1f bar where %.1f bar was needed", ctx.oilPressure, ctx.oilRequired)
		hit("MainBearings", 30 * deficit, text)
		hit("ConnectingRods", 18 * deficit, text)
		hit("Crankshaft", 6 * deficit, text)
	end

	-- 8. Exhaust gas temperature.
	if ctx.egt > spec.egtLimit then
		local over = ctx.egt - spec.egtLimit
		local text = string.format(
			"exhaust gas temperature reached %d C (limit %d C)",
			math.floor(ctx.egt),
			math.floor(spec.egtLimit)
		)
		if isRotary then
			hit("Valvetrain", 0.05 * over, text)
		else
			hit("Pistons", 0.06 * over, text)
			hit("CylinderHead", 0.02 * over, text)
		end
	end
	if spec.isTurbo and ctx.egt > Damage.TURBO_EGT_LIMIT_C then
		hit(
			"Turbo",
			0.05 * (ctx.egt - Damage.TURBO_EGT_LIMIT_C),
			string.format("turbine inlet temperature reached %d C", math.floor(ctx.egt))
		)
	end

	-- 9. Lean running under load (gasoline).
	if not isDiesel and ctx.load > 0.85 and ctx.lambda > 1.05 and ctx.lambda < 5 then
		hit(
			"Pistons",
			9 * (ctx.lambda - 1.05) * ctx.load,
			string.format("the mixture ran lean (lambda %.2f) under load", ctx.lambda)
		)
	end

	-- 10. Turbocharger.
	if spec.isTurbo then
		if ctx.turboSpeed > 1 then
			hit(
				"Turbo",
				320 * (ctx.turboSpeed - 1),
				string.format("the turbo over-sped to %d%% of its rated shaft speed", math.floor(ctx.turboSpeed * 100))
			)
		end
		if ctx.surge > 0.05 then
			hit("Turbo", 0.6 * ctx.surge, "repeated compressor surge hammered the thrust bearing")
		end
		if ctx.antiLag then
			hit("Turbo", 0.05, "anti-lag combustion in the exhaust manifold")
		end
	end

	-- Apply damage and slow wear.
	local failedKey: string? = nil
	for _, key in Damage.COMPONENTS do
		local rate = rates[key]
		if rate > 0 then
			health[key] = math.max(0, health[key] - rate * dt)
			if health[key] <= 0 and failedKey == nil then
				failedKey = key
			end
		end
		-- Let the remembered cause rate decay so newer causes can take over.
		local cr = sim.damageCauseRate[key]
		if cr then
			sim.damageCauseRate[key] = cr * math.exp(-dt / 4)
		end
	end
	if rpm > 200 then
		local r = rpm / engine.redline
		local wearRate = 4e-4 * r * r * (0.3 + clamp(ctx.load, 0, 2)) * ctx.filtration * (1 + ctx.knock)
		sim.wear = math.min(100, sim.wear + wearRate * dt)
	end
	if failedKey then
		local message = string.format(
			"%s failure: %s.",
			componentName(engine, failedKey),
			causes[failedKey] or "it was pushed beyond its limits"
		)
		return failedKey, message
	end
	return nil, nil
end

--------------------------------------------------------------------------------
-- Warnings
--------------------------------------------------------------------------------

Damage.WARNINGS = {
	OverTemp = {
		severity = 2,
		text = "Engine temperature is too high. Cooling performance is insufficient for the current load.",
	},
	OilTemp = { severity = 2, text = "Oil temperature is too high. Fit an oil cooler or reduce sustained load." },
	OilPressure = {
		severity = 3,
		text = "Oil pressure is too low for this RPM. Upgrade the oil pump or let the oil cool.",
	},
	Knock = { severity = 3, text = "Knock detected. Current tuning is too aggressive for this configuration." },
	KnockRetard = { severity = 1, text = "Knock control is pulling ignition timing to protect the engine." },
	Lean = {
		severity = 3,
		text = "Air-fuel mixture is dangerously lean under load. Add fuel or upgrade the fuel system.",
	},
	FuelLimit = {
		severity = 2,
		text = "Injectors are at maximum duty cycle: fuel delivery cannot keep up with airflow.",
	},
	Egt = { severity = 2, text = "Exhaust gas temperature is excessive. Richen the mixture or reduce ignition retard." },
	Overboost = { severity = 2, text = "Boost exceeded the overboost limit: the ECU cut fuel to protect the engine." },
	BoostCreep = {
		severity = 1,
		text = "Boost creep: the wastegate cannot bypass enough exhaust flow to hold the target.",
	},
	TurboOverspeed = { severity = 3, text = "Turbocharger overspeed: the compressor is being pushed past its map." },
	Surge = { severity = 1, text = "Compressor surge on lift-off. A blow-off valve would protect the turbo." },
	ValveFloat = { severity = 3, text = "Valve float: the valve springs cannot control the valves at this RPM." },
	SealSpeed = { severity = 3, text = "Apex seals are beyond their safe speed." },
	RodStress = { severity = 3, text = "Connecting rods are beyond their safe RPM limit." },
	TimingStress = { severity = 2, text = "The timing drive is beyond its rated RPM." },
	CylinderPressure = {
		severity = 3,
		text = "Cylinder pressure exceeds what the block, gasket, pistons or rods are built for.",
	},
	SparkBlowout = { severity = 2, text = "Ignition is misfiring under boost. A stronger ignition system is needed." },
	Smoke = { severity = 1, text = "Heavy smoke: fuelling is at the smoke limit for the available air." },
	Cold = { severity = 1, text = "Engine is cold. Avoid high RPM and load until it reaches operating temperature." },
	FuelIncompatible = {
		severity = 3,
		text = "E85 requires flex-fuel compatible injectors: the engine is running extremely lean.",
	},
	Damaged = { severity = 2, text = "A component is damaged. Repair it before pushing the engine." },
}

return Damage
