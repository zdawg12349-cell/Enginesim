--!strict
-- Derives a single physical specification ("spec") from an engine definition
-- and its installed parts. Every downstream system (simulation, dyno, audio,
-- animation, UI stats) reads this spec, so changing a part changes behaviour
-- everywhere consistently.

local Shared = script.Parent.Parent
local EngineDefinitions = require(Shared.Data.EngineDefinitions)
local PartCatalog = require(Shared.Data.PartCatalog)
local Compatibility = require(script.Parent.Compatibility)
local MathUtil = require(Shared.Util.MathUtil)

local BuildModel = {}

-- Stand-in for limits that do not apply to an architecture (valve float on a
-- rotary, apex seals on a piston engine). Finite so specs stay serialisable.
BuildModel.NO_LIMIT = 1e6

-- Global calibration constants (documented so they are not magic numbers).
BuildModel.COOLING_SCALE = 1.45 -- converts engine coolingUA to kW/K at full fan airflow
BuildModel.GAS_DENSITY = 0.745 -- kg/L gasoline
BuildModel.INJECTOR_DUTY_MAX = 0.88
-- Specific load (Nm of indicated torque per litre) a stock block/gasket/rod
-- set is designed to contain. Parts multiply these.
BuildModel.RATING_BLOCK = { Gasoline = 175, Diesel = 260 }
BuildModel.RATING_GASKET = { Gasoline = 165, Diesel = 250 }
BuildModel.RATING_PISTON = { Gasoline = 170, Diesel = 255 }
BuildModel.RATING_ROD = { Gasoline = 185, Diesel = 270 }

type Installed = { [string]: string }

local function mods(installed: Installed, slot: string): { [string]: any }?
	local id = installed[slot]
	if not id then
		return nil
	end
	local part = PartCatalog.byId[id]
	return part and part.mods or nil
end

local function get(m: { [string]: any }?, key: string, default: any): any
	if m == nil then
		return default
	end
	local v = m[key]
	if v == nil then
		return default
	end
	return v
end

function BuildModel.derive(engineId: string, installed: Installed): any
	local engine = EngineDefinitions.byId[engineId]
	assert(engine, "unknown engine " .. tostring(engineId))
	local fuel = engine.fuel
	local isRotary = engine.architecture == "Rotary"
	local isDiesel = fuel == "Diesel"

	local block = mods(installed, "Block")
	local crank = mods(installed, "Crankshaft")
	local bearings = mods(installed, "MainBearings")
	local rods = mods(installed, "ConnectingRods")
	local pistons = mods(installed, "Pistons")
	local head = mods(installed, "CylinderHead")
	local gasket = mods(installed, "HeadGasket")
	local cam = mods(installed, "Camshaft")
	local valves = mods(installed, "Valvetrain")
	local timing = mods(installed, "Timing")
	local oil = mods(installed, "Lubrication")
	local intake = mods(installed, "IntakeManifold")
	local air = mods(installed, "AirIntake")
	local fuelSys = mods(installed, "FuelSystem")
	local ign = mods(installed, "Ignition")
	local ecu = mods(installed, "ECU")
	local cooling = mods(installed, "Cooling")
	local exman = mods(installed, "ExhaustManifold")
	local turbo = mods(installed, "Turbo")
	local ic = mods(installed, "Intercooler")
	local wg = mods(installed, "Wastegate")
	local bov = mods(installed, "BlowOff")
	local pipe = mods(installed, "ExhaustPiping")
	local muffler = mods(installed, "Muffler")

	local spec: { [string]: any } = {}
	spec.engineId = engineId
	spec.engine = engine
	spec.fuel = fuel
	spec.architecture = engine.architecture
	spec.cylinders = engine.cylinders
	spec.rotors = engine.rotors
	spec.isRotary = isRotary
	spec.isDiesel = isDiesel

	----------------------------------------------------------------------------
	-- Geometry & displacement
	----------------------------------------------------------------------------
	local bore = (engine.bore or 0) + get(block, "boreDelta", 0)
	local stroke = (engine.stroke or 0) * get(crank, "strokeMult", 1)
	spec.bore = bore
	spec.stroke = stroke
	spec.displacement = EngineDefinitions.displacementLitres(engine, bore, stroke) -- air-equivalent litres
	if isRotary then
		spec.displayDisplacement = engine.chamberCc * engine.rotors / 1000
	else
		spec.displayDisplacement = spec.displacement
	end
	spec.compression = MathUtil.clamp(
		engine.compression + get(pistons, "crDelta", 0) + get(head, "crDelta", 0) + get(gasket, "crDelta", 0),
		7,
		isDiesel and 21 or 15
	)
	spec.firingsPerRev = isRotary and engine.rotors or engine.cylinders / 2

	----------------------------------------------------------------------------
	-- Rotating assembly
	----------------------------------------------------------------------------
	local recipMass = get(pistons, "massMult", 1) * 0.6 + get(rods, "massMult", 1) * 0.4
	spec.recipMass = recipMass
	spec.inertia = engine.inertia * get(crank, "inertiaMult", 1) * (0.88 + 0.12 * recipMass)
	spec.idleQuality = get(cam, "idleQuality", 1)
		* (1 - get(crank, "idlePenalty", 0))
		* (1 - get(fuelSys, "idlePenalty", 0))
	spec.idleQuality = MathUtil.clamp(spec.idleQuality + get(ign, "idleBonus", 0), 0.15, 1)

	----------------------------------------------------------------------------
	-- Airflow: volumetric efficiency curve
	----------------------------------------------------------------------------
	local flowProduct = get(head, "flowMult", 1)
		* get(cam, "lift", 1)
		* get(intake, "flowMult", 1)
		* get(exman, "flowMult", 1)
	spec.vePeak = MathUtil.clamp(engine.vePeak * flowProduct ^ 0.85, 0.5, 1.25)
	spec.flowPeakRpm = engine.flowPeakRpm
		+ get(head, "rpmShift", 0)
		+ get(cam, "rpmShift", 0)
		+ get(intake, "runnerShift", 0)
		+ get(exman, "scavengeShift", 0)
	spec.veWidthLow = engine.veWidthLow * get(cam, "widthMult", 1) * get(intake, "widthMult", 1)
	spec.veWidthHigh = engine.veWidthHigh * get(cam, "widthMult", 1) ^ 0.5
	spec.lowEndLoss = get(head, "lowEndLoss", 0)
	local variable = get(cam, "variable", nil)
	if variable then
		spec.variableCam = {
			crossover = variable.crossover,
			low = {
				vePeak = MathUtil.clamp(spec.vePeak * variable.low.lift, 0.5, 1.25),
				peakRpm = spec.flowPeakRpm + variable.low.rpmShift,
				widthLow = spec.veWidthLow * variable.low.widthMult,
				widthHigh = spec.veWidthHigh * variable.low.widthMult,
			},
			high = {
				vePeak = MathUtil.clamp(spec.vePeak * variable.high.lift, 0.5, 1.25),
				peakRpm = spec.flowPeakRpm + variable.high.rpmShift,
				widthLow = spec.veWidthLow * variable.high.widthMult,
				widthHigh = spec.veWidthHigh * variable.high.widthMult,
			},
		}
	end

	----------------------------------------------------------------------------
	-- Induction
	----------------------------------------------------------------------------
	-- Air filter restriction: pressure drop (kPa) = coeff * (massflow/ref)^2
	-- where ref is the engine's approximate peak NA airflow.
	spec.airflowRef = spec.displacement / 1000 * 1.18 * (engine.redline / 120) * spec.vePeak -- kg/s
	spec.filterRestriction = 3.2 * (air and air.restriction or 0.25)
	spec.filtration = air and air.filtration or 3.0
	spec.iatDelta = air and air.iatDelta or 5
	spec.intakeSoundDb = air and air.sound or 7
	spec.itb = get(intake, "itb", false) == true
	-- Throttle area sized so the stock engine sees ~2-3 kPa drop at peak flow.
	spec.throttleAreaMax = 1.05e-3 * spec.displacement * (engine.redline / 7000) * get(intake, "throttleArea", 1)
	if spec.itb then
		spec.throttleAreaMax *= 1.25
	end
	spec.plenumVolume = spec.displacement / 1000 * 1.3 * get(intake, "plenum", 1) -- m^3
	spec.unthrottled = isDiesel

	----------------------------------------------------------------------------
	-- Exhaust
	----------------------------------------------------------------------------
	local manifoldBp = get(exman, "backpressure", 1)
	local pipeBp = pipe and pipe.backpressure or 0.05
	local mufflerBp = muffler and muffler.backpressure or (pipe and 0.08 or 0)
	-- Backpressure (kPa above ambient) at the reference flow, before any turbine.
	spec.exhaustBackpressure = 4 * manifoldBp + 9 * pipeBp + 7 * mufflerBp
	-- Split for turbo engines: the manifold sits upstream of the turbine, the
	-- piping and muffler downstream of it.
	spec.exhaustManifoldBp = 4 * manifoldBp
	spec.exhaustDownstreamBp = 9 * pipeBp + 7 * mufflerBp
	spec.heatRetention = get(exman, "heatRetention", 1)
	spec.equalLength = get(exman, "equalLength", false) == true
	spec.twinScroll = get(exman, "twinScroll", false) == true

	----------------------------------------------------------------------------
	-- Fuel delivery
	----------------------------------------------------------------------------
	if isDiesel then
		local stockMg = engine.stockInjectorMg or 50
		local injector = get(fuelSys, "injectorMg", "stock")
		local mgPerStroke = injector == "stock" and stockMg or stockMg * injector
		spec.injectorMgMax = mgPerStroke
		spec.railBar = get(fuelSys, "railBar", 1800)
		local pumpMult = get(fuelSys, "pumpLph", "stock")
		spec.pumpKgs = engine.stockPumpLph * (pumpMult == "stock" and 1 or pumpMult) * 0.84 / 3600
		spec.e85Capable = false
	else
		local injector = get(fuelSys, "injectorCc", "stock")
		local cc = injector == "stock" and engine.stockInjectorCc or injector
		local injectorsCount = isRotary and engine.rotors * 2 or engine.cylinders
		spec.injectorCc = cc
		spec.injectorKgsMax = cc * injectorsCount * BuildModel.GAS_DENSITY / 1000 / 60 * BuildModel.INJECTOR_DUTY_MAX
		local pump = get(fuelSys, "pumpLph", "stock")
		local lph = pump == "stock" and engine.stockPumpLph or pump
		spec.pumpKgs = lph * BuildModel.GAS_DENSITY / 3600
		spec.e85Capable = get(fuelSys, "e85", false) == true
	end

	----------------------------------------------------------------------------
	-- Ignition / starting
	----------------------------------------------------------------------------
	spec.coilEnergy = get(ign, "coilEnergy", 1)
	spec.glowPreheat = get(ign, "preheat", 3)
	spec.coldIdle = get(ign, "coldIdle", 0)
	spec.knockResist = get(pistons, "knockResist", 0) + get(head, "knockResist", 0) + get(ign, "knockResist", 0)
	-- Combustion efficiency multipliers: thermal-barrier piston coatings keep
	-- heat in the gas; better apex seals (rotary) hold compression.
	spec.efficiencyMult = get(pistons, "efficiency", 1) * (1 + get(valves, "compressionBonus", 0))

	----------------------------------------------------------------------------
	-- Management
	----------------------------------------------------------------------------
	spec.ecuTier = get(ecu, "tier", 0)
	spec.knockControl = get(ecu, "knockControl", 0.7)

	----------------------------------------------------------------------------
	-- Strength & limits
	----------------------------------------------------------------------------
	local strengthKey = isDiesel and "Diesel" or "Gasoline"
	-- Factory-turbo engines ship with stronger internals (engine.strengthMult).
	local factory = engine.strengthMult or 1
	spec.blockCapacity = BuildModel.RATING_BLOCK[strengthKey]
		* factory
		* get(block, "strength", 1)
		* get(bearings, "capStrength", 1)
	spec.gasketCapacity = BuildModel.RATING_GASKET[strengthKey] * factory * get(gasket, "clamp", 1)
	spec.pistonCapacity = BuildModel.RATING_PISTON[strengthKey] * factory * get(pistons, "strength", 1)
	spec.rodCapacity = BuildModel.RATING_ROD[strengthKey]
		* factory
		* math.min(get(rods, "strength", 1), get(crank, "strength", 1) * 1.15)
	spec.bearingLoad = get(bearings, "loadCapacity", 1)
	spec.balance = get(crank, "balance", 1)
	spec.egtLimit = get(pistons, "egtLimit", isDiesel and 800 or 980) + get(gasket, "heatTolerance", 0) * 3
	spec.heatTolerance = get(gasket, "heatTolerance", 0)

	-- Inertial rod stress scales with reciprocating mass * stroke * rpm^2.
	local strokeFactor = get(crank, "strokeMult", 1)
	spec.rodRpmLimit = engine.mechanicalLimit
		* get(rods, "rpmMult", 1)
		* get(crank, "rpmRating", 1)
		* math.sqrt(1 / (recipMass * strokeFactor))
	local springDeficit = math.max(0, get(cam, "springReq", 1) - get(valves, "springRate", 1))
	if isRotary then
		spec.valveFloatRpm = BuildModel.NO_LIMIT
		spec.sealRpmLimit = engine.mechanicalLimit * get(valves, "floatMult", 1) * get(timing, "rpmLimitMult", 1) ^ 0.5
		spec.sealStrength = get(valves, "sealStrength", 1)
		spec.sealWear = get(timing, "sealWear", 1) * get(head, "sealWear", 1)
	else
		spec.valveFloatRpm = engine.valveFloatRpm
			* get(valves, "floatMult", 1)
			* get(head, "maxRpmMult", 1) ^ 0.3
			* 0.92 ^ springDeficit
			/ math.sqrt(get(cam, "lift", 1))
		spec.sealRpmLimit = BuildModel.NO_LIMIT
		spec.sealStrength = 1
		spec.sealWear = 1
	end
	spec.springDeficit = springDeficit
	spec.timingRpmLimit = engine.mechanicalLimit * 1.08 * get(timing, "rpmLimitMult", 1)
	spec.gearWhine = get(timing, "gearWhine", 0)
	spec.valvetrainNoise = get(valves, "noise", 0)

	----------------------------------------------------------------------------
	-- Friction
	----------------------------------------------------------------------------
	spec.frictionScale = engine.frictionScale
		* get(bearings, "frictionMult", 1)
		* get(valves, "frictionMult", 1)
		* get(timing, "frictionMult", 1)
		* get(oil, "windage", 1)
		* get(pistons, "ringFriction", 1) ^ 0.5

	----------------------------------------------------------------------------
	-- Thermal management
	----------------------------------------------------------------------------
	spec.radiatorUA = engine.coolingUA
		* BuildModel.COOLING_SCALE
		* get(cooling, "radiator", 1)
		* get(block, "heatRejection", 1)
		* (1 - get(gasket, "coolingPenalty", 0))
	spec.fanCapacity = get(cooling, "fan", 1)
	spec.thermostat = get(cooling, "thermostat", 88)
	spec.oilCooler = get(oil, "oilCooler", 0)
	spec.oilPump = get(oil, "pumpCapacity", 1)
	spec.oilDemand = get(bearings, "oilDemand", 1)
	spec.coolantMass = 6.5 * spec.displacement ^ 0.7 -- kJ/K (game-paced thermal mass)
	spec.oilMass = 3.5 * spec.displacement ^ 0.7

	----------------------------------------------------------------------------
	-- Forced induction
	----------------------------------------------------------------------------
	spec.turboConfig = turbo and turbo.config or "NA"
	spec.turbos = {}
	if turbo and turbo.config ~= "NA" then
		for i, unit in turbo.turbos do
			spec.turbos[i] = table.clone(unit)
		end
	end
	spec.isTurbo = spec.turboConfig ~= "NA"
	spec.intercooler = {
		effectiveness = ic and ic.effectiveness or 0,
		pressureDrop = ic and ic.pressureDrop or 0.3,
		volume = ic and ic.volume or 0.35,
		airToWater = ic and ic.airToWater or false,
	}
	spec.wastegate = {
		capacity = wg and wg.capacity or 0,
		spring = wg and wg.spring or 999,
		solenoid = (wg and wg.solenoid or false) and spec.ecuTier >= 1,
		external = wg and wg.external or false,
		vented = wg and wg.vented or false,
	}
	local bovKind = bov and bov.kind or "None"
	spec.bov = { kind = bovKind, capacity = bov and bov.capacity or 0 }

	----------------------------------------------------------------------------
	-- Sound-relevant summary (consumed by the audio system)
	----------------------------------------------------------------------------
	local soundDef = engine.sound
	local family = soundDef.family
	if engine.architecture == "Boxer" and spec.equalLength and soundDef.equalLengthFamily then
		family = soundDef.equalLengthFamily
	end
	spec.sound = {
		family = family,
		highCamFamily = soundDef.highCamFamily,
		exhaustGain = soundDef.exhaustGain,
		intakeGain = soundDef.intakeGain,
		mechGain = soundDef.mechGain,
		tone = soundDef.tone,
		popPropensity = soundDef.popPropensity * (1 + get(cam, "popBias", 0)),
		mufflerKind = muffler and muffler.kind or "Open",
		mufflerAttenuation = muffler and muffler.attenuation or 0,
		mufflerHighCut = muffler and muffler.highCut or 16000,
		pipeDiameter = pipe and pipe.diameter or 0,
		resonator = pipe and pipe.resonator or "None",
		catalyst = pipe and pipe.catalyst or "None",
		hasPiping = pipe ~= nil,
		hasMuffler = muffler ~= nil,
		intakeDb = spec.intakeSoundDb,
		itb = spec.itb,
		bovKind = bovKind,
		wastegateVented = spec.wastegate.vented,
		wastegateExternal = spec.wastegate.external,
		gearWhine = spec.gearWhine,
		valvetrainNoise = spec.valvetrainNoise + (springDeficit > 0 and 0.1 or 0),
		idleLope = soundDef.idleLope + (1 - spec.idleQuality) * 0.5,
		turboWhines = {},
	}
	for i, unit in spec.turbos do
		spec.sound.turboWhines[i] = unit.whine
	end
	-- Tail-pipe loudness in dB relative to an open pipe, before throttle and
	-- load: muffler and resonator absorption, catalyst damping, the turbine
	-- wheel(s) breaking up pulses, and pipe diameter (bigger = more boom).
	local resonatorDb = ({ Chambered = 4, Helmholtz = 2.5, StraightThrough = 1.5, None = 0 })[spec.sound.resonator] or 0
	local catalystDb = ({ Stock = 2.5, HighFlow = 1.2, DPF = 4.5, None = 0 })[spec.sound.catalyst] or 0
	local turbineDb = if spec.turboConfig == "NA" then 0 elseif spec.turboConfig == "Compound" then 5 else 3
	local diameterDb = if pipe then (spec.sound.pipeDiameter - 2.5) * 1.2 else 3
	spec.sound.exhaustLevel = diameterDb - spec.sound.mufflerAttenuation - resonatorDb - catalystDb - turbineDb
	spec.sound.exhaustLinear = 10 ^ (spec.sound.exhaustLevel / 20)
	-- How much of the exhaust noise escapes (0..1), used by pops too.
	local catalystOpen = ({ None = 1.2, HighFlow = 1.0, Stock = 0.75, DPF = 0.25 })[spec.sound.catalyst] or 1
	spec.popAudibility = catalystOpen

	----------------------------------------------------------------------------
	-- Build status
	----------------------------------------------------------------------------
	local canStart, blockers = Compatibility.canStart(engine, installed)
	spec.canStart = canStart
	spec.blockers = blockers
	spec.warnings = Compatibility.warnings(engine, installed)
	local done, total = Compatibility.progress(engine, installed)
	spec.progressDone = done
	spec.progressTotal = total
	spec.stockBlock = installed.Block == "block_stock" or installed.Block == "rblock_stock"

	-- Weight estimate (kg) for display and challenges.
	local baseWeight = (isDiesel and 55 or 32) * spec.displacement + 40
	spec.weightKg = baseWeight * (0.85 + 0.15 * get(block, "massMult", 1)) + #spec.turbos * 14

	return spec
end

-- Volumetric efficiency at an RPM for a given profile (pure function).
function BuildModel.veProfile(
	vePeak: number,
	peakRpm: number,
	widthLow: number,
	widthHigh: number,
	lowEndLoss: number,
	rpm: number
): number
	local g
	if rpm < peakRpm then
		local x = (peakRpm - rpm) / widthLow
		g = 1 - 0.36 * (1 - math.exp(-x * x))
		g *= 1 - lowEndLoss * MathUtil.clamp((peakRpm - rpm) / peakRpm, 0, 1)
	else
		local x = (rpm - peakRpm) / widthHigh
		g = math.exp(-0.55 * x * x)
	end
	return vePeak * g
end

-- Volumetric efficiency including variable cam switching.
function BuildModel.ve(spec: any, rpm: number, crossoverOverride: number?): number
	local vc = spec.variableCam
	if vc then
		local crossover = crossoverOverride or vc.crossover
		local low =
			BuildModel.veProfile(vc.low.vePeak, vc.low.peakRpm, vc.low.widthLow, vc.low.widthHigh, spec.lowEndLoss, rpm)
		local high = BuildModel.veProfile(
			vc.high.vePeak,
			vc.high.peakRpm,
			vc.high.widthLow,
			vc.high.widthHigh,
			spec.lowEndLoss,
			rpm
		)
		local w = MathUtil.smoothstep(crossover - 60, crossover + 60, rpm)
		return low + (high - low) * w
	end
	return BuildModel.veProfile(spec.vePeak, spec.flowPeakRpm, spec.veWidthLow, spec.veWidthHigh, spec.lowEndLoss, rpm)
end

return BuildModel
