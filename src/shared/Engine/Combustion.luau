--!strict
-- Combustion relationships shared by the simulation, the default ECU
-- calibration generator and the tuning UI's safety indicators.
--
-- These are simplified, smooth engineering fits (not CFD): they reproduce the
-- well-known trends of spark-ignition and compression-ignition engines:
--   * best torque timing (MBT) advances with RPM and retards with load;
--   * the knock-limited spark advance drops with load/boost, compression,
--     intake temperature and coolant temperature, and rises with octane,
--     RPM and richer mixtures;
--   * power peaks slightly rich of stoichiometric (lambda ~0.88).

local MathUtil = require(script.Parent.Parent.Util.MathUtil)

local Combustion = {}

export type FuelType = {
	id: string,
	name: string,
	octane: number,
	stoich: number,
	lhv: number, -- MJ/kg
	chargeCooling: number, -- C of intake cooling from evaporation
	diesel: boolean,
	requiresE85Injectors: boolean,
}

Combustion.FUELS = {
	Pump91 = {
		id = "Pump91",
		name = "Pump 91 RON",
		octane = 91,
		stoich = 14.7,
		lhv = 43.4,
		chargeCooling = 0,
		diesel = false,
		requiresE85Injectors = false,
	},
	Pump95 = {
		id = "Pump95",
		name = "Pump 95 RON",
		octane = 95,
		stoich = 14.7,
		lhv = 43.4,
		chargeCooling = 0,
		diesel = false,
		requiresE85Injectors = false,
	},
	Pump98 = {
		id = "Pump98",
		name = "Pump 98 RON",
		octane = 98,
		stoich = 14.7,
		lhv = 43.2,
		chargeCooling = 0,
		diesel = false,
		requiresE85Injectors = false,
	},
	Race104 = {
		id = "Race104",
		name = "Race 104 Unleaded",
		octane = 104,
		stoich = 14.4,
		lhv = 43.0,
		chargeCooling = 1,
		diesel = false,
		requiresE85Injectors = false,
	},
	E85 = {
		id = "E85",
		name = "E85 Ethanol",
		octane = 108,
		stoich = 9.8,
		lhv = 29.2,
		chargeCooling = 9,
		diesel = false,
		requiresE85Injectors = true,
	},
	Diesel = {
		id = "Diesel",
		name = "Diesel (EN 590)",
		octane = 0,
		stoich = 14.5,
		lhv = 42.8,
		chargeCooling = 0,
		diesel = true,
		requiresE85Injectors = false,
	},
	DieselPremium = {
		id = "DieselPremium",
		name = "Premium Diesel (high cetane)",
		octane = 0,
		stoich = 14.5,
		lhv = 43.0,
		chargeCooling = 0,
		diesel = true,
		requiresE85Injectors = false,
	},
} :: { [string]: FuelType }

Combustion.GAS_FUEL_ORDER = { "Pump91", "Pump95", "Pump98", "Race104", "E85" }
Combustion.DIESEL_FUEL_ORDER = { "Diesel", "DieselPremium" }

-- Gross indicated efficiency for a given compression ratio.
function Combustion.indicatedEfficiency(spec: any, cr: number): number
	if spec.fuel == "Diesel" then
		-- Ideal diesel-cycle trend, scaled to real indicated efficiency.
		return 0.47 * (1 - cr ^ -0.3) / (1 - 16.5 ^ -0.3)
	end
	-- Otto cycle with gamma ~1.3, scaled to typical real indicated values.
	local otto = 1 - cr ^ -0.3
	local scale = spec.architecture == "Rotary" and 0.76 or 0.84
	return otto * scale
end

-- Best-torque spark timing (degrees BTDC). `load` is manifold pressure ratio.
function Combustion.mbtTiming(spec: any, rpm: number, load: number): number
	if spec.fuel == "Diesel" then
		-- Start of injection for best torque (diesels need little advance).
		return 3 + 9 * MathUtil.clamp(rpm / 4000, 0.1, 1.3) + 2.5 * MathUtil.clamp(load, 0, 1.2)
	end
	local rpmTerm = MathUtil.clamp(rpm / 6000, 0.15, 1.35) ^ 0.55
	local loadTerm = 1.25 - 0.35 * math.min(load, 2.6)
	local mbt = 14 + 20 * rpmTerm * loadTerm
	if spec.architecture == "Rotary" then
		mbt *= 0.8
	end
	return math.max(mbt, 6)
end

-- Knock-limited spark advance (degrees BTDC) for gasoline engines.
function Combustion.knockLimit(
	spec: any,
	rpm: number,
	load: number,
	iat: number,
	coolant: number,
	octane: number,
	lambda: number,
	cr: number?
): number
	local compression = cr or spec.compression
	local base = 46 - 3.2 * (compression - 9.5)
	local loadTerm = -21 * math.max(load, 0.05) ^ 0.8
	local rpmTerm = 6 * MathUtil.clamp((rpm - 1500) / 5000, 0, 1.2)
	local octaneTerm = 1.6 * (octane - 95)
	local iatTerm = -0.1 * (iat - 30)
	local coolantTerm = -0.12 * math.max(0, coolant - 92)
	local lambdaTerm = 9 * (1 - MathUtil.clamp(lambda, 0.65, 1.4))
	local limit = base + loadTerm + rpmTerm + octaneTerm + iatTerm + coolantTerm + lambdaTerm + (spec.knockResist or 0)
	if spec.architecture == "Rotary" then
		-- Long, moving combustion chamber: less advance tolerated.
		limit -= 4
	end
	return limit
end

-- Efficiency multiplier for spark/injection timing relative to MBT.
function Combustion.timingEfficiency(timing: number, mbt: number): number
	local delta = timing - mbt
	local factor
	if delta < 0 then
		factor = 1 - 0.00055 * delta * delta
	else
		factor = 1 - 0.0009 * delta * delta
	end
	return MathUtil.clamp(factor, 0.2, 1)
end

-- Gasoline power multiplier vs. lambda, applied to air-limited fuel energy.
-- Peak (1.04) at ~0.88; misfire at the extremes.
local LAMBDA_AXIS = { 0.5, 0.6, 0.7, 0.8, 0.88, 0.95, 1.0, 1.1, 1.2, 1.3, 1.45, 1.6 }
local LAMBDA_GAIN = { 0.35, 0.72, 0.94, 1.02, 1.04, 1.025, 1.0, 0.965, 0.92, 0.85, 0.65, 0.3 }
function Combustion.lambdaGain(lambda: number): number
	return MathUtil.interp1(LAMBDA_AXIS, LAMBDA_GAIN, lambda)
end

-- Diesel combustion completeness vs. lambda (smoke-limited below ~1.2).
function Combustion.dieselLambdaGain(lambda: number): number
	if lambda >= 1.25 then
		return 1
	end
	return MathUtil.clamp(0.55 + 0.45 * (lambda - 0.85) / 0.4, 0.4, 1)
end

-- Steady-state exhaust gas temperature estimate (C) used as a target.
function Combustion.egtTarget(
	spec: any,
	lambda: number,
	load: number,
	timing: number,
	mbt: number,
	cutFraction: number
): number
	if spec.fuel == "Diesel" then
		local base = 120 + 760 / MathUtil.clamp(lambda, 0.9, 6)
		return base + 6 * math.max(0, mbt - timing)
	end
	local base = 430 + 330 * MathUtil.clamp(load, 0, 2.6) ^ 0.6
	local retard = 9 * math.max(0, mbt - timing)
	local lean = 380 * MathUtil.clamp(lambda - 0.92, 0, 0.5)
	local rich = -450 * MathUtil.clamp(0.9 - lambda, 0, 0.3)
	local afterburn = 260 * cutFraction
	local egt = base + retard + lean + rich + afterburn
	if spec.architecture == "Rotary" then
		egt += 90 -- long expansion path: rotaries run notoriously hot exhaust
	end
	return MathUtil.clamp(egt, 250, 1150)
end

return Combustion
