--!nocheck
-- Golden outputs from the original Luau implementation, used by the web
-- port's tests to prove the TypeScript port computes the same results.
-- Usage: lune run tests/tools/export_web_golden.luau <outdir>
local serde = require("@lune/serde")
local fs = require("@lune/fs")
local process = require("@lune/process")
local Harness = require("../Harness")
local game = Harness.loadPlace()
local load = Harness.sharedLoader(game)

local outDir = process.args[1] or "web/tests/golden"

local EngineDefinitions = load("Data/EngineDefinitions")
local PartCatalog = load("Data/PartCatalog")
local PartSlots = load("Data/PartSlots")
local Progression = load("Data/Progression")
local BuildModel = load("Engine/BuildModel")
local Compatibility = load("Engine/Compatibility")
local Ecu = load("Engine/Ecu")
local EngineSimulation = load("Engine/EngineSimulation")
local Dyno = load("Engine/Dyno")
local TuneAdvisor = load("Engine/TuneAdvisor")

local function plain(v, seen)
	seen = seen or {}
	local t = typeof(v)
	if t == "table" then
		if seen[v] then
			return nil
		end
		seen[v] = true
		local out = {}
		local n = #v
		local count = 0
		for _ in v do
			count += 1
		end
		if count == n and n > 0 then
			for i = 1, n do
				out[i] = plain(v[i], seen)
			end
		else
			for k, item in v do
				local c = plain(item, seen)
				if c ~= nil then
					out[tostring(k)] = c
				end
			end
		end
		seen[v] = nil
		return out
	elseif t == "number" then
		if v ~= v or v == math.huge or v == -math.huge then
			return nil
		end
		return v
	elseif t == "string" or t == "boolean" then
		return v
	end
	return nil
end

local function dump(name, value)
	fs.writeFile(outDir .. "/" .. name .. ".json", serde.encode("json", plain(value)))
	print("wrote " .. name)
end

local function clone(t)
	return table.clone(t)
end

-- 1. Specs and default tunes
local specs = {}
local tunes = {}
for _, engine in EngineDefinitions.list do
	local spec = BuildModel.derive(engine.id, engine.stock)
	local out = {}
	for k, v in spec do
		if type(v) == "number" or type(v) == "boolean" or type(v) == "string" then
			out[k] = v
		end
	end
	out.blockers = spec.blockers
	out.warnings = spec.warnings
	out.sound = spec.sound
	out.intercooler = spec.intercooler
	out.wastegate = spec.wastegate
	out.bov = spec.bov
	out.variableCam = spec.variableCam
	specs[engine.id] = out
	tunes[engine.id] = Ecu.defaultTune(engine.id)
end
dump("specs", specs)
dump("tunes", tunes)

-- 2. Compatibility: every part against every engine's stock build and a
-- bare-block build; removal checks and slot status for every slot.
local compat = {}
for _, engine in EngineDefinitions.list do
	local bare = { Block = engine.stock.Block }
	local entry = { install = {}, installBare = {}, remove = {}, status = {}, statusBare = {}, options = {} }
	for _, part in PartCatalog.list do
		local ok, reason = Compatibility.checkInstall(engine, engine.stock, part.slot, part.id)
		entry.install[part.id] = { ok, reason or "" }
		local ok2, reason2 = Compatibility.checkInstall(engine, bare, part.slot, part.id)
		entry.installBare[part.id] = { ok2, reason2 or "" }
	end
	for _, slot in PartSlots.list do
		local ok, reason = Compatibility.checkRemove(engine, engine.stock, slot.key)
		entry.remove[slot.key] = { ok, reason or "" }
		local st, why = Compatibility.slotStatus(engine, engine.stock, slot.key)
		entry.status[slot.key] = { st, why or "" }
		local st2, why2 = Compatibility.slotStatus(engine, bare, slot.key)
		entry.statusBare[slot.key] = { st2, why2 or "" }
		local ids = {}
		for _, p in Compatibility.optionsFor(engine, slot.key) do
			table.insert(ids, p.id)
		end
		entry.options[slot.key] = ids
	end
	local done, total = Compatibility.progress(engine, bare)
	entry.progressBare = { done, total }
	compat[engine.id] = entry
end
dump("compat", compat)

-- 3. Scenario builds and tunes
local function build(engineId, overrides)
	local installed = clone(EngineDefinitions.byId[engineId].stock)
	for k, v in overrides do
		if v == false then
			installed[k] = nil
		else
			installed[k] = v
		end
	end
	return installed
end

local scenarios = {}
for _, engine in EngineDefinitions.list do
	table.insert(scenarios, { name = engine.id .. ":stock", engine = engine.id, installed = clone(engine.stock), tune = Ecu.defaultTune(engine.id) })
end

do
	local installed = build("i4_t_20", {
		Turbo = "turbo_large",
		ECU = "ecu_standalone",
		Wastegate = "wg_ported_ebc",
		FuelSystem = "fuel_1000",
		Pistons = "pistons_forged",
		ConnectingRods = "rods_forged",
		Intercooler = "ic_fmic_large",
		ExhaustPiping = "pipe_3",
		Muffler = "muffler_straight",
		Ignition = "ign_race",
	})
	local tune = Ecu.defaultTune("i4_t_20")
	for c = 1, Ecu.RPM_POINTS do
		tune.boost[c] = 150
	end
	tune.overboostLimit = 200
	tune.fuelType = "Pump98"
	table.insert(scenarios, { name = "i4_t_20:bigturbo", engine = "i4_t_20", installed = installed, tune = tune })
end
do
	local installed = build("i4_na_20", {
		CylinderHead = "head_ported",
		Camshaft = "cam_highlift",
		Valvetrain = "valves_uprated",
		ExhaustManifold = "exman_tubular",
		ExhaustPiping = "pipe_25",
		Muffler = false,
		ECU = "ecu_standalone",
	})
	local tune = Ecu.defaultTune("i4_na_20")
	tune.timingOffset = 6
	tune.revLimit = 7600
	table.insert(scenarios, { name = "i4_na_20:aggressive", engine = "i4_na_20", installed = installed, tune = tune })
end
do
	local installed = build("v6_tt_35", { ECU = "ecu_race", Wastegate = "wg_ported_ebc" })
	local tune = Ecu.defaultTune("v6_tt_35")
	tune.antiLag = true
	tune.launchEnabled = true
	tune.overrunPops = 0.6
	tune.limiterType = "IgnitionCut"
	table.insert(scenarios, { name = "v6_tt_35:race", engine = "v6_tt_35", installed = installed, tune = tune })
end
do
	local installed = build("d6_30_tt", { ECU = "ecu_standalone", FuelSystem = "dfuel_large" })
	local tune = Ecu.defaultTune("d6_30_tt")
	for c = 1, Ecu.RPM_POINTS do
		tune.boost[c] += 40
		tune.dieselFuel[c] = math.min(1.2, tune.dieselFuel[c] + 0.15)
	end
	tune.overboostLimit = 400
	table.insert(scenarios, { name = "d6_30_tt:tuned", engine = "d6_30_tt", installed = installed, tune = tune })
end
do
	local installed = build("r2_13", { Turbo = "turbo_medium", ExhaustManifold = "exman_turbo_cast", Intercooler = "ic_fmic", Wastegate = "wg_stock", BlowOff = "bov_vented", ECU = "ecu_piggyback" })
	local tune = Ecu.defaultTune("r2_13")
	tune.timingOffset = 4
	table.insert(scenarios, { name = "r2_13:turbo", engine = "r2_13", installed = installed, tune = tune })
end
do
	local tune = Ecu.defaultTune("i4_na_20")
	tune.fuelType = "E85"
	table.insert(scenarios, { name = "i4_na_20:e85", engine = "i4_na_20", installed = clone(EngineDefinitions.byId.i4_na_20.stock), tune = tune })
end

-- 4. Dyno runs, advisor and transient traces for every scenario
local dynos = {}
local advisor = {}
local traces = {}
for _, sc in scenarios do
	local spec = BuildModel.derive(sc.engine, sc.installed)
	local tune = Ecu.sanitize(sc.engine, sc.tune)
	advisor[sc.name] = TuneAdvisor.analyze(spec, tune)
	-- Dyno
	local sim = EngineSimulation.new(spec, tune, { authoritative = true })
	local run = Dyno.new(sim)
	local t = 0
	local guard = 0
	while run.phase ~= "Done" and run.phase ~= "Aborted" and guard < 12000 do
		Dyno.update(run, 1 / 60)
		guard += 1
	end
	local r = run.result
	local thin = {}
	for i, s in r.samples do
		if i % 8 == 1 then
			table.insert(thin, s)
		end
	end
	dynos[sc.name] = {
		peakHp = r.peakHp,
		peakHpRpm = r.peakHpRpm,
		peakTorque = r.peakTorque,
		peakTorqueRpm = r.peakTorqueRpm,
		maxBoost = r.maxBoost,
		maxEgt = r.maxEgt,
		minLambda = r.minLambda,
		maxKnock = r.maxKnock,
		valid = r.valid,
		invalidReason = r.invalidReason or "",
		sampleCount = #r.samples,
		samples = thin,
		duration = r.duration,
		damageTaken = r.damageTaken,
		coolant = sim.s.coolant,
		health = sim.health,
	}
	-- Transient: start, idle, blip, hold, lift, launch.
	local sim2 = EngineSimulation.new(spec, tune, { authoritative = true })
	sim2:start()
	local trace = {}
	local events = {}
	local time = 0
	local dt = 1 / 60
	for frame = 1, 60 * 14 do
		time = frame * dt
		local throttle = 0
		local launch = false
		if time > 4 and time < 6 then
			throttle = 1
		elseif time > 6 and time < 9 then
			throttle = 0.4
		elseif time > 10 and time < 12 then
			throttle = 1
			launch = true
		end
		sim2:update(dt, { throttle = throttle, launch = launch })
		if frame % 15 == 0 then
			local s = sim2.s
			table.insert(trace, {
				t = time,
				rpm = s.rpm,
				boost = s.boost,
				torque = s.torque,
				lambda = s.lambda,
				timing = s.timing,
				egt = s.egt,
				coolant = s.coolant,
				turboSpeed = s.turboSpeed,
				running = s.running,
			})
		end
		for _, e in sim2:drainEvents() do
			table.insert(events, e.t)
		end
	end
	traces[sc.name] = { trace = trace, events = events, warnings = sim2:activeWarnings() }
end
dump("scenarios", scenarios)
dump("dynos", dynos)
dump("advisor", advisor)
dump("traces", traces)

-- 5. Destruction: over-rev with valve float and no load.
do
	local spec = BuildModel.derive("i4_na_20", EngineDefinitions.byId.i4_na_20.stock)
	local tune = Ecu.defaultTune("i4_na_20")
	tune.revLimit = 9500
	local installed = build("i4_na_20", { ECU = "ecu_race" })
	spec = BuildModel.derive("i4_na_20", installed)
	tune = Ecu.sanitize("i4_na_20", tune)
	local sim = EngineSimulation.new(spec, tune, { authoritative = true })
	sim:start()
	local failedAt = nil
	for frame = 1, 60 * 60 do
		sim:update(1 / 60, { throttle = if frame > 180 then 1 else 0 })
		if sim.s.failed then
			failedAt = frame / 60
			break
		end
	end
	dump("failure", {
		failedAt = failedAt or -1,
		component = sim.s.failedComponent or "",
		message = sim.s.failure or "",
		health = sim.health,
		wear = sim.wear,
	})
end

-- 6. Progression helpers
local prog = { challenges = {}, rewards = {}, repair = {}, rebuild = {}, price = {} }
for day = 19000, 19030 do
	local ids = {}
	for _, c in Progression.dailyChallenges(day) do
		table.insert(ids, c.id)
	end
	prog.challenges[tostring(day)] = ids
end
for _, hp in { 0, 100, 250.5, 512, 1200 } do
	prog.rewards[tostring(hp)] = { Progression.dynoReward(hp, 12, 0), Progression.dynoReward(hp, 0, 2), Progression.offlineEarnings(hp, 3 * 3600), Progression.offlineEarnings(hp, 20 * 3600) }
end
for _, engine in EngineDefinitions.list do
	local health = { Block = 100, Pistons = 40, Turbo = 0, HeadGasket = 75 }
	local total, breakdown = Progression.repairCost(engine, engine.stock, health)
	prog.repair[engine.id] = { total = total, breakdown = breakdown }
	prog.rebuild[engine.id] = Progression.rebuildCost(engine, engine.stock, 37)
	local prices = {}
	for _, part in PartCatalog.list do
		prices[part.id] = PartCatalog.priceFor(part, engine)
	end
	prog.price[engine.id] = prices
end
dump("progression", prog)
