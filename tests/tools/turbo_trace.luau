--!nocheck
-- Traces turbo stage behaviour during a dyno sweep (calibration aid).
-- Usage: lune run tests/tools/turbo_trace.luau <engineId>
local process = require("@lune/process")
local Harness = require("../Harness")
local game = Harness.loadPlace()
local load = Harness.sharedLoader(game)
local E = load("Data/EngineDefinitions")
local B = load("Engine/BuildModel")
local Ecu = load("Engine/Ecu")
local Sim = load("Engine/EngineSimulation")
local Dyno = load("Engine/Dyno")
local id = process.args[1] or "d6_30_tt"
local engine = E.byId[id]
local sim = Sim.new(B.derive(id, engine.stock), Ecu.defaultTune(id), { authoritative = true })
local run = Dyno.new(sim, { skipWarmup = true })
sim:setTemperatures(90, 90)
local nextPrint = 0
local t = 0
while run.phase ~= "Done" and run.phase ~= "Aborted" and t < 120 do
	Dyno.update(run, 1 / 60)
	t += 1 / 60
	local s = sim.s
	if (run.phase == "Sweep" or run.phase == "Stabilize") and t >= nextPrint then
		nextPrint = t + 0.5
		local ts = sim.turbo
		local parts = {}
		for i, u in ts.units do
			table.insert(
				parts,
				string.format(
					"[%s s%.2f pr%.2f x%.2f er%.2f eff%.2f Pt%.1f Pc%.1f]",
					u.def.stage or tostring(i),
					u.speed,
					u.pr,
					u.x,
					u.er,
					u.eff,
					u.turbinePower / 1000,
					u.compressorPower / 1000
				)
			)
		end
		print(
			string.format(
				"%-9s %5d rpm map %6.1f pIc %6.1f tgt %5.1f p3 %6.1f wg %.2f vane %.2f byp %.2f lam %.2f fuel %.1f mg %s",
				run.phase,
				s.rpm,
				s.map,
				s.pIc,
				s.boostTarget,
				s.pExh,
				ts.wastegateOpen,
				ts.vane,
				ts.bypass,
				s.lambda,
				s.injectorDuty,
				table.concat(parts, " ")
			)
		)
	end
end
print(run.result and run.result.peakHp, run.result and run.result.invalidReason)
