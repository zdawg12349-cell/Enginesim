--!nocheck
-- Prints derived spec limits for engines (calibration aid).
-- Usage: lune run tests/tools/spec_dump.luau [engineId]
local process = require("@lune/process")
local Harness = require("../Harness")
local game = Harness.loadPlace()
local load = Harness.sharedLoader(game)
local E = load("Data/EngineDefinitions")
local B = load("Engine/BuildModel")
for _, engine in E.list do
	if process.args[1] == nil or process.args[1] == engine.id then
		local spec = B.derive(engine.id, engine.stock)
		print(
			string.format(
				"%-11s disp %.2f  limiter %d  float %d  rod %d  timing %d  seal %s  springDef %.2f  ve %.2f@%d  caps B%d G%d P%d R%d  egtLim %d",
				engine.id,
				spec.displacement,
				engine.limiter,
				math.min(spec.valveFloatRpm, 99999),
				spec.rodRpmLimit,
				spec.timingRpmLimit,
				tostring(math.floor(math.min(spec.sealRpmLimit, 99999))),
				spec.springDeficit,
				spec.vePeak,
				spec.flowPeakRpm,
				spec.blockCapacity,
				spec.gasketCapacity,
				spec.pistonCapacity,
				spec.rodCapacity,
				spec.egtLimit
			)
		)
	end
end
