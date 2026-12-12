--!strict
-- ECU tune data: schema, safe default calibration, capability gating by ECU
-- tier, sanitising and patch validation. The server is the only writer of
-- tune data; the client sends patches that are validated here.

local Shared = script.Parent.Parent
local EngineDefinitions = require(Shared.Data.EngineDefinitions)
local Combustion = require(script.Parent.Combustion)
local BuildModel = require(script.Parent.BuildModel)
local MathUtil = require(Shared.Util.MathUtil)
local Validate = require(Shared.Util.Validate)

local Ecu = {}

Ecu.RPM_POINTS = 12
Ecu.LOAD_POINTS = 8
Ecu.GAS_LOAD_AXIS = { 0.2, 0.35, 0.5, 0.7, 0.9, 1.2, 1.6, 2.2 } -- manifold pressure ratio
Ecu.DIESEL_LOAD_AXIS = { 0.05, 0.15, 0.3, 0.45, 0.6, 0.75, 0.9, 1.0 } -- fuel demand fraction

Ecu.TIER_NAMES = { [0] = "Factory (locked)", [1] = "Piggyback", [2] = "Standalone", [3] = "Race" }

-- Which settings each ECU tier can change.
Ecu.CAPABILITIES = {
	[0] = { fuelType = true },
	[1] = {
		fuelType = true,
		timingOffset = true,
		fuelTrim = true,
		boostOffset = true,
		revLimit = true,
		idleRpm = true,
		launchEnabled = true,
		launchRpm = true,
	},
	[2] = {
		fuelType = true,
		timingOffset = true,
		fuelTrim = true,
		boostOffset = true,
		revLimit = true,
		idleRpm = true,
		launchEnabled = true,
		launchRpm = true,
		launchRetard = true,
		launchCut = true,
		limiterType = true,
		decelFuelCut = true,
		overrunPops = true,
		knockControl = true,
		overboostProtection = true,
		overboostLimit = true,
		throttleResponse = true,
		camCrossover = true,
		maps = true,
	},
	[3] = {
		fuelType = true,
		timingOffset = true,
		fuelTrim = true,
		boostOffset = true,
		revLimit = true,
		idleRpm = true,
		launchEnabled = true,
		launchRpm = true,
		launchRetard = true,
		launchCut = true,
		limiterType = true,
		decelFuelCut = true,
		overrunPops = true,
		knockControl = true,
		overboostProtection = true,
		overboostLimit = true,
		throttleResponse = true,
		camCrossover = true,
		maps = true,
		antiLag = true,
	},
}

local LIMITER_TYPES = { FuelCut = true, IgnitionCut = true, Soft = true }
local LAUNCH_CUTS = { Ignition = true, Fuel = true }

local function round(x: number, step: number): number
	return math.floor(x / step + 0.5) * step
end

function Ecu.rpmAxis(engine: any): { number }
	local top = round(engine.limiter + 700, 100)
	local axis = {}
	for i = 1, Ecu.RPM_POINTS do
		axis[i] = round(500 + (top - 500) * (i - 1) / (Ecu.RPM_POINTS - 1), 50)
	end
	return axis
end

function Ecu.loadAxis(engine: any): { number }
	return table.clone(engine.fuel == "Diesel" and Ecu.DIESEL_LOAD_AXIS or Ecu.GAS_LOAD_AXIS)
end

local function defaultLambda(load: number): number
	if load <= 0.7 then
		return 1.0
	elseif load <= 1.0 then
		return MathUtil.lerp(1.0, 0.88, (load - 0.7) / 0.3)
	elseif load <= 1.6 then
		return MathUtil.lerp(0.88, 0.8, (load - 1.0) / 0.6)
	end
	return MathUtil.lerp(0.8, 0.76, MathUtil.clamp((load - 1.6) / 0.6, 0, 1))
end

local defaultCache: { [string]: any } = {}

-- Safe factory calibration for an engine with its stock parts.
function Ecu.defaultTune(engineId: string): any
	local cached = defaultCache[engineId]
	if cached then
		return Ecu.copy(cached)
	end
	local engine = EngineDefinitions.byId[engineId]
	assert(engine, "unknown engine")
	local spec = BuildModel.derive(engineId, engine.stock)
	local diesel = engine.fuel == "Diesel"
	local rpmAxis = Ecu.rpmAxis(engine)
	local loadAxis = Ecu.loadAxis(engine)
	local fuel = diesel and Combustion.FUELS.Diesel or Combustion.FUELS.Pump95

	local ignition = {}
	local afr = {}
	for r, load in loadAxis do
		ignition[r] = {}
		afr[r] = {}
		for c, rpm in rpmAxis do
			if diesel then
				ignition[r][c] = round(Combustion.mbtTiming(spec, rpm, load) - 1, 0.5)
				afr[r][c] = round(MathUtil.lerp(1.45, 1.22, load), 0.01)
			else
				local lambda = defaultLambda(load)
				local iat = load > 1 and 48 or 35
				local mbt = Combustion.mbtTiming(spec, rpm, load)
				local knock = Combustion.knockLimit(spec, rpm, load, iat, 92, fuel.octane, lambda)
				local margin = 2.5
				ignition[r][c] = round(MathUtil.clamp(math.min(mbt, knock - margin), 0, 45), 0.5)
				afr[r][c] = round(lambda, 0.01)
			end
		end
	end

	-- Boost target table (kPa gauge). Gasoline turbo engines are calibrated to
	-- their wastegate spring; diesels have an ECU-governed boost curve that
	-- builds from low RPM to the engine's factory target.
	local boost = {}
	local defaultBoost = 0
	if spec.isTurbo then
		defaultBoost = diesel and (engine.stockBoost or 140) or spec.wastegate.spring
	end
	for c, rpm in rpmAxis do
		if diesel and spec.isTurbo then
			local build = MathUtil.smoothstep(engine.idleRpm, engine.flowPeakRpm * 0.85, rpm)
			local taper = 1 - 0.12 * MathUtil.smoothstep(engine.redline * 0.8, engine.limiter, rpm)
			boost[c] = round(defaultBoost * (0.25 + 0.75 * build) * taper, 1)
		else
			boost[c] = defaultBoost
		end
	end
	local dieselFuel = {}
	for c, rpm in rpmAxis do
		local x = rpm / engine.redline
		dieselFuel[c] = round(
			MathUtil.clamp(0.75 + 0.45 * math.min(x, 0.45) / 0.45 - 0.35 * math.max(0, x - 0.75) / 0.35, 0.4, 1.0),
			0.01
		)
	end

	local tune = {
		version = 1,
		fuelType = fuel.id,
		revLimit = engine.limiter,
		limiterType = "FuelCut",
		idleRpm = engine.idleRpm,
		throttleResponse = 0.5,
		fuelTrim = 0,
		timingOffset = 0,
		boostOffset = 0,
		launchEnabled = false,
		launchRpm = round(engine.redline * 0.55, 100),
		launchRetard = 12,
		launchCut = "Ignition",
		decelFuelCut = true,
		overrunPops = 0,
		antiLag = false,
		knockControl = true,
		overboostProtection = true,
		overboostLimit = defaultBoost + 40,
		camCrossover = engine.variableCam and 5800 or 0,
		rpmAxis = rpmAxis,
		loadAxis = loadAxis,
		ignition = ignition,
		afr = afr,
		boost = boost,
		dieselFuel = dieselFuel,
	}
	if engine.variableCam then
		tune.camCrossover = spec.variableCam and spec.variableCam.crossover or 5800
	end
	defaultCache[engineId] = tune
	return Ecu.copy(tune)
end

function Ecu.copy(tune: any): any
	local out = table.clone(tune)
	out.rpmAxis = table.clone(tune.rpmAxis)
	out.loadAxis = table.clone(tune.loadAxis)
	out.boost = table.clone(tune.boost)
	out.dieselFuel = table.clone(tune.dieselFuel)
	out.ignition = {}
	out.afr = {}
	for r = 1, #tune.ignition do
		out.ignition[r] = table.clone(tune.ignition[r])
		out.afr[r] = table.clone(tune.afr[r])
	end
	return out
end

-- Absolute limits for each scalar setting (independent of tier).
function Ecu.limits(engine: any): { [string]: { number } }
	return {
		revLimit = { engine.idleRpm + 1500, round(engine.mechanicalLimit * 1.25, 100) },
		idleRpm = { math.max(500, engine.idleRpm - 200), engine.idleRpm + 600 },
		throttleResponse = { 0, 1 },
		fuelTrim = { -15, 25 },
		timingOffset = { -10, 8 },
		boostOffset = { 0, 120 },
		launchRpm = { 2000, round(engine.redline * 0.9, 100) },
		launchRetard = { 0, 30 },
		overrunPops = { 0, 1 },
		overboostLimit = { 20, 400 },
		camCrossover = { 3500, 8000 },
		ignitionCell = engine.fuel == "Diesel" and { -5, 30 } or { -10, 50 },
		afrCell = engine.fuel == "Diesel" and { 1.0, 3.0 } or { 0.65, 1.2 },
		boostCell = { 0, 300 },
		dieselFuelCell = { 0, 1.3 },
	}
end

-- Tier-dependent ceiling for the rev limiter.
function Ecu.maxRevLimit(engine: any, tier: number): number
	if tier <= 0 then
		return engine.limiter
	elseif tier == 1 then
		return engine.limiter + 500
	elseif tier == 2 then
		return round(engine.mechanicalLimit * 1.15, 100)
	end
	return round(engine.mechanicalLimit * 1.25, 100)
end

local function validFuel(engine: any, id: any): boolean
	local fuel = Combustion.FUELS[id]
	if not fuel then
		return false
	end
	return fuel.diesel == (engine.fuel == "Diesel")
end

-- Repairs any tune table into a valid one for this engine (used on load and
-- after migrations). Never trusts stored data blindly.
function Ecu.sanitize(engineId: string, tune: any): any
	local engine = EngineDefinitions.byId[engineId]
	local defaults = Ecu.defaultTune(engineId)
	if type(tune) ~= "table" then
		return defaults
	end
	local limits = Ecu.limits(engine)
	local out = Ecu.copy(defaults)
	local function num(key: string)
		local lim = limits[key]
		local v = tune[key]
		if Validate.finite(v) and lim then
			out[key] = MathUtil.clamp(v, lim[1], lim[2])
		end
	end
	for _, key in
		{
			"revLimit",
			"idleRpm",
			"throttleResponse",
			"fuelTrim",
			"timingOffset",
			"boostOffset",
			"launchRpm",
			"launchRetard",
			"overrunPops",
			"overboostLimit",
			"camCrossover",
		}
	do
		num(key)
	end
	if not engine.variableCam then
		out.camCrossover = 0
	end
	for _, key in { "launchEnabled", "decelFuelCut", "antiLag", "knockControl", "overboostProtection" } do
		if type(tune[key]) == "boolean" then
			out[key] = tune[key]
		end
	end
	if validFuel(engine, tune.fuelType) then
		out.fuelType = tune.fuelType
	end
	if LIMITER_TYPES[tune.limiterType] then
		out.limiterType = tune.limiterType
	end
	if LAUNCH_CUTS[tune.launchCut] then
		out.launchCut = tune.launchCut
	end
	local function copyMap(name: string, lim: { number })
		local src = tune[name]
		if type(src) ~= "table" then
			return
		end
		for r = 1, Ecu.LOAD_POINTS do
			local row = src[r]
			if type(row) == "table" then
				for c = 1, Ecu.RPM_POINTS do
					local v = row[c]
					if Validate.finite(v) then
						out[name][r][c] = MathUtil.clamp(v, lim[1], lim[2])
					end
				end
			end
		end
	end
	copyMap("ignition", limits.ignitionCell)
	copyMap("afr", limits.afrCell)
	local function copyRow(name: string, lim: { number })
		local src = tune[name]
		if type(src) ~= "table" then
			return
		end
		for c = 1, Ecu.RPM_POINTS do
			if Validate.finite(src[c]) then
				out[name][c] = MathUtil.clamp(src[c], lim[1], lim[2])
			end
		end
	end
	copyRow("boost", limits.boostCell)
	copyRow("dieselFuel", limits.dieselFuelCell)
	return out
end

-- Validates and applies a client patch. Returns ok, newTuneOrReason.
-- Patch shapes:
--   { kind = "set", key = <scalar key>, value = <number|boolean|string> }
--   { kind = "cells", map = "ignition"|"afr", cells = { {row, col, value}, ... } }
--   { kind = "row", map = "boost"|"dieselFuel", values = { 12 numbers } }
--   { kind = "reset" }
function Ecu.applyPatch(engineId: string, tier: number, tune: any, patch: any): (boolean, any)
	local engine = EngineDefinitions.byId[engineId]
	local caps = Ecu.CAPABILITIES[tier] or Ecu.CAPABILITIES[0]
	local limits = Ecu.limits(engine)
	local ok, reason = Validate.plainTable(patch, 8)
	if not ok then
		return false, reason
	end
	local kind = patch.kind
	local out = Ecu.copy(tune)
	if kind == "reset" then
		local fresh = Ecu.defaultTune(engineId)
		fresh.fuelType = tune.fuelType
		return true, fresh
	elseif kind == "set" then
		local key = patch.key
		if type(key) ~= "string" or not caps[key] then
			return false, "Your ECU cannot change this setting. Upgrade the ECU to unlock it."
		end
		local value = patch.value
		if key == "fuelType" then
			if not validFuel(engine, value) then
				return false, "That fuel is not suitable for this engine."
			end
			out.fuelType = value
		elseif key == "limiterType" then
			if not LIMITER_TYPES[value] then
				return false, "Unknown limiter type."
			end
			out.limiterType = value
		elseif key == "launchCut" then
			if not LAUNCH_CUTS[value] then
				return false, "Unknown launch cut type."
			end
			if value == "Ignition" and tier < 2 then
				return false, "Ignition-cut launch control needs a standalone ECU."
			end
			out.launchCut = value
		elseif type(out[key]) == "boolean" then
			local okB = Validate.boolean(value)
			if not okB then
				return false, "Expected on/off."
			end
			out[key] = value
		else
			local lim = limits[key]
			if not lim then
				return false, "Unknown setting."
			end
			local okN, why = Validate.number(value, lim[1], lim[2])
			if not okN then
				return false, why
			end
			if key == "revLimit" and value > Ecu.maxRevLimit(engine, tier) then
				return false, string.format("This ECU allows a rev limit up to %d RPM.", Ecu.maxRevLimit(engine, tier))
			end
			if key == "timingOffset" and tier == 1 then
				value = MathUtil.clamp(value, -6, 4)
			end
			if key == "boostOffset" and tier == 1 then
				value = MathUtil.clamp(value, 0, 60)
			end
			if key == "camCrossover" and not engine.variableCam then
				return false, "This engine has no variable cam."
			end
			out[key] = value
		end
		return true, out
	elseif kind == "cells" then
		if not caps.maps then
			return false, "Map editing needs a standalone or race ECU."
		end
		local map = patch.map
		if map ~= "ignition" and map ~= "afr" then
			return false, "Unknown map."
		end
		local okT = Validate.plainTable(patch.cells, Ecu.RPM_POINTS * Ecu.LOAD_POINTS)
		if not okT then
			return false, "Invalid cell list."
		end
		local lim = map == "ignition" and limits.ignitionCell or limits.afrCell
		for _, cell in patch.cells do
			if type(cell) ~= "table" then
				return false, "Invalid cell."
			end
			local okR = Validate.integer(cell[1], 1, Ecu.LOAD_POINTS)
			local okC = Validate.integer(cell[2], 1, Ecu.RPM_POINTS)
			if not (okR and okC) then
				return false, "Invalid cell coordinates."
			end
			local okV, why = Validate.number(cell[3], lim[1], lim[2])
			if not okV then
				return false, "Cell value " .. tostring(why)
			end
			out[map][cell[1]][cell[2]] = cell[3]
		end
		return true, out
	elseif kind == "row" then
		local map = patch.map
		if map == "boost" then
			if tier < 2 then
				return false, "Boost-by-RPM tables need a standalone or race ECU."
			end
		elseif map == "dieselFuel" then
			if tier < 2 or engine.fuel ~= "Diesel" then
				return false, "Fuel delivery tables need a standalone or race ECU on a diesel."
			end
		else
			return false, "Unknown table."
		end
		local lim = map == "boost" and limits.boostCell or limits.dieselFuelCell
		local okA, why = Validate.numberArray(patch.values, Ecu.RPM_POINTS, lim[1], lim[2])
		if not okA then
			return false, why
		end
		for c = 1, Ecu.RPM_POINTS do
			out[map][c] = patch.values[c]
		end
		return true, out
	end
	return false, "Unknown patch."
end

-- Control values the simulation actually uses, with tier gating applied.
-- A downgraded ECU silently falls back to the factory calibration.
function Ecu.resolve(spec: any, tune: any): any
	local engine = spec.engine
	local tier = spec.ecuTier
	local defaults = Ecu.defaultTune(spec.engineId)
	local caps = Ecu.CAPABILITIES[tier] or Ecu.CAPABILITIES[0]
	local function pick(key: string): any
		if caps[key] then
			return tune[key]
		end
		return defaults[key]
	end
	local fuel = Combustion.FUELS[tune.fuelType] or Combustion.FUELS[defaults.fuelType]
	local resolved = {
		fuel = fuel,
		revLimit = math.min(pick("revLimit"), Ecu.maxRevLimit(engine, tier)),
		idleRpm = pick("idleRpm"),
		throttleResponse = pick("throttleResponse"),
		fuelTrim = pick("fuelTrim"),
		timingOffset = pick("timingOffset"),
		boostOffset = pick("boostOffset"),
		limiterType = caps.limiterType and tune.limiterType or "FuelCut",
		launchEnabled = caps.launchEnabled and tune.launchEnabled or false,
		launchRpm = pick("launchRpm"),
		launchRetard = caps.launchRetard and tune.launchRetard or 4,
		launchCut = (caps.launchCut and tune.launchCut) or "Fuel",
		decelFuelCut = if caps.decelFuelCut then tune.decelFuelCut else true,
		overrunPops = caps.overrunPops and tune.overrunPops or 0,
		antiLag = caps.antiLag and tune.antiLag or false,
		knockControl = if caps.knockControl then tune.knockControl else true,
		overboostProtection = if caps.overboostProtection then tune.overboostProtection else true,
		-- ECUs that cannot edit the overboost limit protect relative to their
		-- own boost target (nil = automatic: target + 35 kPa).
		overboostLimit = if caps.overboostLimit then tune.overboostLimit else nil,
		camCrossover = caps.camCrossover and tune.camCrossover
			or (spec.variableCam and spec.variableCam.crossover or 0),
		rpmAxis = defaults.rpmAxis,
		loadAxis = defaults.loadAxis,
		ignition = caps.maps and tune.ignition or defaults.ignition,
		afr = caps.maps and tune.afr or defaults.afr,
		boost = caps.maps and tune.boost or defaults.boost,
		dieselFuel = caps.maps and tune.dieselFuel or defaults.dieselFuel,
	}
	-- Fuel that the injectors cannot handle (E85 without flex injectors) is
	-- treated as a hard fuelling limit by the simulation (very lean).
	resolved.fuelIncompatible = fuel.requiresE85Injectors and not spec.e85Capable
	return resolved
end

function Ecu.lookupMap(resolved: any, map: string, rpm: number, load: number): number
	return MathUtil.bilinear(resolved.loadAxis, resolved.rpmAxis, resolved[map], load, rpm)
end

function Ecu.lookupRow(resolved: any, row: string, rpm: number): number
	return MathUtil.interp1(resolved.rpmAxis, resolved[row], rpm)
end

return Ecu
