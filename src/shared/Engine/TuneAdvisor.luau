--!strict
-- ECU tuning analysis: warnings, suggestions and tune comparisons.
--
-- Uses the same combustion relationships as the simulation (knock limit,
-- best-torque timing, injector and pump limits, structural ratings) so the
-- advice matches what will actually happen on the dyno.

local Units = require(script.Parent.Units)
local Combustion = require(script.Parent.Combustion)
local BuildModel = require(script.Parent.BuildModel)
local Ecu = require(script.Parent.Ecu)

local TuneAdvisor = {}

export type Finding = {
	level: string, -- "Danger" | "Warning" | "Info"
	code: string,
	text: string,
	cells: { { number } }?, -- { row, col } map cells involved
	map: string?,
}

local SCALAR_LABELS = {
	fuelType = "Fuel",
	revLimit = "Rev limit",
	limiterType = "Limiter type",
	idleRpm = "Idle RPM",
	throttleResponse = "Throttle response",
	fuelTrim = "Fuel trim",
	timingOffset = "Timing offset",
	boostOffset = "Boost offset",
	launchEnabled = "Launch control",
	launchRpm = "Launch RPM",
	launchRetard = "Launch retard",
	launchCut = "Launch cut type",
	decelFuelCut = "Decel fuel cut",
	overrunPops = "Overrun pops",
	antiLag = "Anti-lag",
	knockControl = "Knock control",
	overboostProtection = "Overboost protection",
	overboostLimit = "Overboost limit",
	camCrossover = "Cam crossover",
}
TuneAdvisor.SCALAR_LABELS = SCALAR_LABELS

-- Charge-air temperature estimate (C) at a given manifold load for analysis.
local function chargeTempEstimate(spec: any, load: number): number
	local base = 25 + spec.iatDelta
	if load <= 1 or not spec.isTurbo then
		return base
	end
	local pr = load
	local t2 = (base + 273.15) * (1 + (pr ^ 0.2857 - 1) / 0.7) - 273.15
	return t2 - spec.intercooler.effectiveness * (t2 - 25)
end
TuneAdvisor.chargeTempEstimate = chargeTempEstimate

local function push(list: { Finding }, level: string, code: string, text: string, cells: { { number } }?, map: string?)
	table.insert(list, { level = level, code = code, text = text, cells = cells, map = map })
end

-- Analyse a tune for a built engine. Returns findings sorted by severity.
function TuneAdvisor.analyze(spec: any, tune: any): { Finding }
	local findings: { Finding } = {}
	local ctl = Ecu.resolve(spec, tune)
	local engine = spec.engine
	local fuel = ctl.fuel
	local rpmAxis = ctl.rpmAxis
	local loadAxis = ctl.loadAxis
	local tier = spec.ecuTier

	if ctl.fuelIncompatible then
		push(
			findings,
			"Danger",
			"E85Injectors",
			"E85 selected but the fuel system is not flex-fuel compatible: the engine will run dangerously lean."
		)
	end

	-- Highest load the engine can actually reach with this setup.
	-- The boost table is searched over the usable rev range so a spike at
	-- any RPM is caught, not just the value near peak power.
	local maxLoad = 1.0
	local maxBoostTarget = 0
	if spec.isTurbo then
		local tablePeak = 0
		for c, rpm in rpmAxis do
			if rpm >= engine.idleRpm + 500 and rpm <= ctl.revLimit + 200 then
				tablePeak = math.max(tablePeak, ctl.boost[c])
			end
		end
		local target = if spec.isDiesel or spec.wastegate.solenoid
			then math.max(spec.wastegate.spring, tablePeak) + ctl.boostOffset
			else spec.wastegate.spring
		maxBoostTarget = target
		maxLoad = (Units.P_ATM + target) / Units.P_ATM
	end

	if not spec.isDiesel then
		-- Ignition vs. predicted knock limit and best-torque timing.
		local knockCells, worst, worstRpm, worstLoad = {}, 0, 0, 0
		local slowCells = {}
		for r, load in loadAxis do
			if load <= maxLoad + 0.15 and load >= 0.45 then
				for c, rpm in rpmAxis do
					local timing = ctl.ignition[r][c] + ctl.timingOffset
					local lambda = ctl.afr[r][c] / (1 + ctl.fuelTrim / 100)
					local kl = Combustion.knockLimit(
						spec,
						rpm,
						load,
						chargeTempEstimate(spec, load),
						92,
						fuel.octane,
						math.min(lambda, 1.4)
					)
					local excess = timing - kl
					if excess > 0.5 then
						table.insert(knockCells, { r, c })
						if excess > worst then
							worst, worstRpm, worstLoad = excess, rpm, load
						end
					end
					local mbt = Combustion.mbtTiming(spec, rpm, load)
					if timing < math.min(mbt, kl) - 8 and rpm > engine.idleRpm + 500 then
						table.insert(slowCells, { r, c })
					end
				end
			end
		end
		if #knockCells > 0 then
			push(
				findings,
				if worst > 4 then "Danger" else "Warning",
				"KnockCells",
				string.format(
					"%d ignition cells exceed the predicted knock limit (worst +%.1f deg at %d RPM, %.0f kPa). %s",
					#knockCells,
					worst,
					worstRpm,
					worstLoad * Units.P_ATM,
					if ctl.knockControl
						then "Knock control will pull timing and power."
						else "Knock control is OFF: this will damage the engine."
				),
				knockCells,
				"ignition"
			)
			push(
				findings,
				"Info",
				"KnockFix",
				"Reduce timing in the highlighted cells, lower intake temperature or run higher-octane fuel."
			)
		end
		if #slowCells > 4 then
			push(
				findings,
				"Info",
				"TimingConservative",
				string.format(
					"%d cells run well behind best-torque timing: there is power to gain by adding advance carefully.",
					#slowCells
				),
				slowCells,
				"ignition"
			)
		end
		-- Mixture under load.
		local leanCells, richCells = {}, {}
		for r, load in loadAxis do
			if load <= maxLoad + 0.15 then
				for c in rpmAxis do
					local lambda = ctl.afr[r][c] / (1 + ctl.fuelTrim / 100)
					if load >= 0.9 and lambda > (if load > 1.05 then 0.86 else 0.95) then
						table.insert(leanCells, { r, c })
					elseif lambda < 0.72 then
						table.insert(richCells, { r, c })
					end
				end
			end
		end
		if #leanCells > 0 then
			push(
				findings,
				"Danger",
				"LeanCells",
				string.format(
					"%d full-load cells are lean for this load: exhaust and piston temperatures will climb.",
					#leanCells
				),
				leanCells,
				"afr"
			)
		end
		if #richCells > 0 then
			push(
				findings,
				"Info",
				"RichCells",
				string.format("%d cells are richer than lambda 0.72: power and economy suffer, EGT drops.", #richCells),
				richCells,
				"afr"
			)
		end
		if not ctl.knockControl then
			push(
				findings,
				"Warning",
				"KnockOff",
				"Knock control is disabled. The ECU will not protect the engine from detonation."
			)
		end
	else
		-- Diesel: smoke limit and injection timing.
		local smoky = {}
		for r in loadAxis do
			for c in rpmAxis do
				if ctl.afr[r][c] < 1.12 then
					table.insert(smoky, { r, c })
				end
			end
		end
		if #smoky > 0 then
			push(
				findings,
				"Warning",
				"SmokeLimit",
				string.format(
					"%d smoke-limit cells are below lambda 1.12: heavy smoke and high exhaust temperatures.",
					#smoky
				),
				smoky,
				"afr"
			)
		end
		local early = {}
		for r, pedal in loadAxis do
			for c, rpm in rpmAxis do
				local mbt = Combustion.mbtTiming(spec, rpm, pedal)
				if ctl.ignition[r][c] + ctl.timingOffset > mbt + 5 then
					table.insert(early, { r, c })
				end
			end
		end
		if #early > 0 then
			push(
				findings,
				"Warning",
				"EarlyInjection",
				string.format(
					"%d injection-timing cells are far ahead of optimum: harsh combustion and high cylinder pressure.",
					#early
				),
				early,
				"ignition"
			)
		end
	end

	-- Rev limit vs. mechanical limits.
	if ctl.revLimit > spec.rodRpmLimit then
		push(
			findings,
			"Danger",
			"RevRods",
			string.format(
				"Rev limit %d RPM is above the bottom end's safe limit (%d RPM).",
				ctl.revLimit,
				math.floor(spec.rodRpmLimit)
			)
		)
	end
	if not spec.isRotary and ctl.revLimit > spec.valveFloatRpm then
		push(
			findings,
			"Danger",
			"RevFloat",
			string.format(
				"Rev limit %d RPM is above valve float (%d RPM). Fit stiffer valve springs.",
				ctl.revLimit,
				math.floor(spec.valveFloatRpm)
			)
		)
	end
	if spec.isRotary and ctl.revLimit > spec.sealRpmLimit then
		push(
			findings,
			"Danger",
			"RevSeals",
			string.format(
				"Rev limit %d RPM is above the apex seals' limit (%d RPM).",
				ctl.revLimit,
				math.floor(spec.sealRpmLimit)
			)
		)
	end
	if ctl.revLimit > spec.timingRpmLimit then
		push(
			findings,
			"Warning",
			"RevTiming",
			string.format("Rev limit is above the timing drive's rating (%d RPM).", math.floor(spec.timingRpmLimit))
		)
	end

	-- Airflow, fuel capacity and cylinder pressure at the predicted peak.
	local peakRpm = math.min(ctl.revLimit, spec.flowPeakRpm + 1500)
	local ve = BuildModel.ve(spec, peakRpm, if spec.variableCam then ctl.camCrossover else nil)
	local tChargeK = chargeTempEstimate(spec, maxLoad) + 273.15
	local airflow = ve
		* spec.displacement
		/ 1000
		* (maxLoad * Units.P_ATM * 1000)
		/ (Units.R_AIR * tChargeK)
		* peakRpm
		/ 120
	if not spec.isDiesel then
		local lambda = Ecu.lookupMap(ctl, "afr", peakRpm, maxLoad) / (1 + ctl.fuelTrim / 100)
		local fuelNeed = airflow / (fuel.stoich * lambda)
		local capacity = math.min(spec.injectorKgsMax, spec.pumpKgs)
		if fuelNeed > capacity then
			push(
				findings,
				"Danger",
				"FuelCapacity",
				string.format(
					"The fuel system can supply %.0f%% of the fuel needed at %d RPM: fit larger injectors or a bigger pump.",
					capacity / fuelNeed * 100,
					peakRpm
				)
			)
		elseif fuelNeed > capacity * 0.9 then
			push(
				findings,
				"Warning",
				"FuelHeadroom",
				"Injectors are close to their limit at peak airflow. Leave headroom before adding boost."
			)
		end
	end
	-- Cylinder pressure: rough indicated torque per litre at the boost peak.
	local eta = Combustion.indicatedEfficiency(spec, spec.compression)
	local specificTorque = ve
		* maxLoad
		* Units.P_ATM
		* 1000
		/ (Units.R_AIR * tChargeK)
		/ fuel.stoich
		* fuel.lhv
		* 1e6
		* eta
		* 1.02
		/ (4 * math.pi)
		/ 1000
	if spec.isDiesel then
		specificTorque *= 0.85
	end
	local weakest = math.min(spec.blockCapacity, spec.gasketCapacity, spec.pistonCapacity, spec.rodCapacity)
	if specificTorque > weakest then
		push(
			findings,
			"Danger",
			"Pressure",
			string.format(
				"Predicted cylinder load (%d Nm/L) exceeds the weakest internal rating (%d Nm/L). Strengthen the block, gasket, pistons or rods.",
				math.floor(specificTorque),
				math.floor(weakest)
			)
		)
	elseif specificTorque > weakest * 0.9 then
		push(
			findings,
			"Warning",
			"PressureMargin",
			"Cylinder load is within 10% of the internals' rating. Proceed carefully."
		)
	end

	-- Ignition energy: the spark is blown out above a certain cylinder load.
	if not spec.isDiesel then
		local blowoutLoad = 2.0 * spec.coilEnergy * (if spec.isRotary then 0.9 else 1)
		if maxLoad > blowoutLoad then
			push(
				findings,
				"Warning",
				"SparkBlowout",
				string.format(
					"Above about %d kPa of boost this ignition system misfires (spark blowout) and power falls away. Fit a stronger ignition system.",
					math.floor((blowoutLoad - 1) * Units.P_ATM)
				)
			)
		end
	end

	-- Exhaust temperature at the predicted power peak with this map.
	do
		local timing = if spec.isDiesel then 0 else Ecu.lookupMap(ctl, "ignition", peakRpm, maxLoad) + ctl.timingOffset
		local mbt = if spec.isDiesel then 0 else Combustion.mbtTiming(spec, peakRpm, maxLoad)
		local lambda = if spec.isDiesel
			then Ecu.lookupMap(ctl, "afr", peakRpm, 1)
			else Ecu.lookupMap(ctl, "afr", peakRpm, maxLoad) / (1 + ctl.fuelTrim / 100)
		local egt = Combustion.egtTarget(spec, lambda, maxLoad, timing, mbt, 0)
		if egt > spec.egtLimit then
			push(
				findings,
				"Warning",
				"EgtHigh",
				string.format(
					"Expected exhaust temperature near %d RPM is about %d C, above the %d C the pistons tolerate. Richen the mixture, add timing (if knock allows) or reduce boost.",
					math.floor(peakRpm),
					math.floor(egt),
					math.floor(spec.egtLimit)
				)
			)
		end
	end

	-- Turbo capability vs. boost target.
	if spec.isTurbo then
		local prMax = 1
		if spec.turboConfig == "Compound" then
			prMax = 1
			for _, unit in spec.turbos do
				prMax *= unit.prMax
			end
		else
			for _, unit in spec.turbos do
				prMax = math.max(prMax, unit.prMax)
			end
		end
		if maxLoad > prMax * 0.92 then
			push(
				findings,
				"Warning",
				"TurboLimit",
				string.format(
					"The boost target needs a pressure ratio of %.2f; this turbo tops out near %.2f.",
					maxLoad,
					prMax
				)
			)
		end
		if not ctl.overboostProtection then
			push(findings, "Warning", "OverboostOff", "Overboost protection is disabled.")
		elseif ctl.overboostLimit and maxBoostTarget + 5 > ctl.overboostLimit then
			push(
				findings,
				"Warning",
				"OverboostCut",
				string.format(
					"The boost target reaches %d kPa but overboost protection cuts at %d kPa: power will be cut. Raise the overboost limit or lower the boost.",
					math.floor(maxBoostTarget + 0.5),
					math.floor(ctl.overboostLimit + 0.5)
				)
			)
		end
		if not spec.wastegate.solenoid and not spec.isDiesel and tier >= 1 then
			push(
				findings,
				"Info",
				"NoSolenoid",
				"Boost is set by the wastegate spring. Fit an electronic boost controller to use the boost table."
			)
		end
	end

	if ctl.antiLag then
		push(
			findings,
			"Warning",
			"AntiLag",
			"Anti-lag keeps the turbo spinning by burning fuel in the exhaust manifold: turbo wear and very high EGT."
		)
	end
	if tier <= 0 then
		push(
			findings,
			"Info",
			"LockedEcu",
			"The factory ECU is locked. Fit a piggyback, standalone or race ECU to tune it."
		)
	elseif tier == 1 then
		push(
			findings,
			"Info",
			"Piggyback",
			"A piggyback ECU can only offset the factory maps. Fit a standalone ECU for full map control."
		)
	end

	local order = { Danger = 1, Warning = 2, Info = 3 }
	table.sort(findings, function(a: Finding, b: Finding): boolean
		if order[a.level] == order[b.level] then
			return a.code < b.code
		end
		return order[a.level] < order[b.level]
	end)
	return findings
end

-- Lists what changed between two tunes (for the current-vs-previous view).
function TuneAdvisor.diff(previous: any, current: any): { [string]: any }
	local scalars = {}
	for key, label in SCALAR_LABELS do
		if previous[key] ~= current[key] then
			table.insert(scalars, { key = key, label = label, from = previous[key], to = current[key] })
		end
	end
	table.sort(scalars, function(a: any, b: any): boolean
		return a.label < b.label
	end)
	local function mapDiff(name: string): (number, number)
		local count, maxDelta = 0, 0
		for r = 1, Ecu.LOAD_POINTS do
			for c = 1, Ecu.RPM_POINTS do
				local d = current[name][r][c] - previous[name][r][c]
				if math.abs(d) > 1e-6 then
					count += 1
					maxDelta = if math.abs(d) > math.abs(maxDelta) then d else maxDelta
				end
			end
		end
		return count, maxDelta
	end
	local ignCount, ignMax = mapDiff("ignition")
	local afrCount, afrMax = mapDiff("afr")
	local boostCount = 0
	local fuelCount = 0
	for c = 1, Ecu.RPM_POINTS do
		if current.boost[c] ~= previous.boost[c] then
			boostCount += 1
		end
		if current.dieselFuel[c] ~= previous.dieselFuel[c] then
			fuelCount += 1
		end
	end
	return {
		scalars = scalars,
		ignitionCells = ignCount,
		ignitionMaxDelta = ignMax,
		afrCells = afrCount,
		afrMaxDelta = afrMax,
		boostCells = boostCount,
		dieselFuelCells = fuelCount,
		changed = #scalars + ignCount + afrCount + boostCount + fuelCount,
	}
end

return TuneAdvisor
