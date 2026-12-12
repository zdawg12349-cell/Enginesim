--!nocheck
-- Calibration report: runs a full dyno pull on every engine with its stock
-- parts and prints peak figures, boost and temperatures.
-- Usage: lune run tests/tools/dyno_report.luau [engineId]

local process = require("@lune/process")
local Harness = require("../Harness")

local game = Harness.loadPlace()
local load = Harness.sharedLoader(game)
local EngineDefinitions = load("Data/EngineDefinitions")
local BuildModel = load("Engine/BuildModel")
local Ecu = load("Engine/Ecu")
local EngineSimulation = load("Engine/EngineSimulation")
local Dyno = load("Engine/Dyno")

local only = process.args[1]
local verbose = process.args[2] == "-v"

print(
	string.format(
		"%-12s %7s %6s %7s %6s %6s %6s %6s %6s %5s %s",
		"engine",
		"hp",
		"@rpm",
		"Nm",
		"@rpm",
		"boost",
		"egt",
		"cool",
		"lam",
		"dmg",
		"valid"
	)
)
for _, engine in EngineDefinitions.list do
	if only == nil or only == engine.id then
		local spec = BuildModel.derive(engine.id, engine.stock)
		local tune = Ecu.defaultTune(engine.id)
		local sim = EngineSimulation.new(spec, tune, { authoritative = true })
		local run = Dyno.new(sim)
		local clock = os.clock()
		local t = 0
		while run.phase ~= "Done" and run.phase ~= "Aborted" and t < 200 do
			Dyno.update(run, 1 / 60)
			t += 1 / 60
		end
		local cpu = os.clock() - clock
		local r = run.result
		print(
			string.format(
				"%-12s %7.1f %6d %7.1f %6d %6.1f %6d %6.1f %6.2f %5.1f %s  (%.1fs sim, %.2fs cpu)%s",
				engine.id,
				r.peakHp,
				r.peakHpRpm,
				r.peakTorque,
				r.peakTorqueRpm,
				r.maxBoost,
				r.maxEgt,
				sim.s.coolant,
				r.minLambda,
				r.damageTaken,
				tostring(r.valid),
				t,
				cpu,
				r.invalidReason and ("  " .. r.invalidReason) or ""
			)
		)
		if verbose then
			for i, sample in r.samples do
				if i % 6 == 1 then
					print(
						string.format(
							"   %5d rpm %6.1f Nm %6.1f hp boost %6.1f lam %.2f tim %5.1f egt %4d knock %.2f",
							sample.rpm,
							sample.torque,
							sample.hp,
							sample.boost,
							sample.lambda,
							sample.timing,
							sample.egt,
							sample.knock
						)
					)
				end
			end
			for key, value in sim.health do
				if value < 100 then
					print(string.format("   damage %-15s %5.1f  %s", key, value, sim.damageCause[key] or "?"))
				end
			end
			for _, code in sim:activeWarnings() do
				print("   warning:", code)
			end
		end
	end
end
