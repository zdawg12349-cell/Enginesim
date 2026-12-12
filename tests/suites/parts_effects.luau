--!nocheck
-- Parts must change behaviour: mufflers change backpressure, power and the
-- sound model; turbo layouts behave differently; supporting parts matter.

local T = require("../TestLib")
local F = require("../Fixtures")
local expect = T.expect
local M = F.M
local Ecu = M.Ecu

T.suite("Parts change behaviour")

T.it("muffler choice changes backpressure, power and sound attenuation", function()
	local stock = F.spec("i4_na_24", { Muffler = "muffler_stock" })
	local straight = F.spec("i4_na_24", { Muffler = "muffler_straight" })
	local delete = F.spec("i4_na_24", { Muffler = "muffler_delete" })
	expect.greater(stock.exhaustBackpressure, straight.exhaustBackpressure, "backpressure stock > straight")
	expect.greater(straight.exhaustBackpressure, delete.exhaustBackpressure, "backpressure straight > delete")
	expect.greater(stock.sound.mufflerAttenuation, straight.sound.mufflerAttenuation, "attenuation")
	expect.equal(delete.sound.mufflerAttenuation, 0, "delete has no attenuation")
	expect.greater(delete.sound.mufflerHighCut, stock.sound.mufflerHighCut, "delete keeps the highs")
	expect.greater(delete.sound.exhaustLevel, stock.sound.exhaustLevel, "delete is louder")
	local hpStock = F.dyno(M.EngineSimulation.new(stock, M.Ecu.defaultTune("i4_na_24"), { authoritative = true }))
	local hpDelete = F.dyno(M.EngineSimulation.new(delete, M.Ecu.defaultTune("i4_na_24"), { authoritative = true }))
	expect.greater(hpDelete.peakHp, hpStock.peakHp + 1, "less restriction makes more power")
end)

T.it("every muffler produces a distinct sound configuration", function()
	local seen = {}
	for _, part in M.PartCatalog.bySlot.Muffler do
		local spec = F.spec("i6_na_30", { Muffler = part.id })
		local key = string.format(
			"%s|%.2f|%d|%.3f",
			spec.sound.mufflerKind,
			spec.sound.mufflerAttenuation,
			spec.sound.mufflerHighCut,
			spec.sound.exhaustLevel
		)
		expect.falsy(seen[key], part.id .. " sounds identical to another muffler")
		seen[key] = true
	end
end)

T.it("naturally aspirated builds make no boost", function()
	local sim = F.sim("i4_na_20")
	local result = F.dyno(sim)
	expect.less(result.maxBoost, 3, "NA boost")
	expect.truthy(result.naturallyAspirated, "flagged NA")
end)

T.it("single, twin and compound turbos behave differently", function()
	local configs = {
		single = { Turbo = "turbo_large", ExhaustManifold = "exman_turbo_tubular" },
		twin = { Turbo = "twin_medium_bb", ExhaustManifold = "exman_twin" },
		compound = { Turbo = "compound_two_stage", ExhaustManifold = "exman_compound" },
	}
	local results = {}
	for name, overrides in configs do
		local installed = F.installed("v6_tt_35", overrides)
		local engine = M.EngineDefinitions.byId.v6_tt_35
		local okBuild, blockers = M.Compatibility.canStart(engine, installed)
		expect.truthy(okBuild, name .. " build blocked: " .. table.concat(blockers, "; "))
		local spec = M.BuildModel.derive("v6_tt_35", installed)
		expect.equal(spec.turboConfig, ({ single = "Single", twin = "Twin", compound = "Compound" })[name], name)
		local result = F.dyno(M.EngineSimulation.new(spec, M.Ecu.defaultTune("v6_tt_35"), { authoritative = true }))
		expect.truthy(result.valid, name .. " pull invalid: " .. tostring(result.invalidReason))
		results[name] = result
	end
	-- Boost onset (first sample above 50 kPa) differs between layouts.
	local function onset(result)
		for _, sample in result.samples do
			if sample.boost > 50 then
				return sample.rpm
			end
		end
		return math.huge
	end
	expect.less(onset(results.compound), onset(results.single), "compound spools earlier than a large single")
	expect.truthy(
		math.abs(results.twin.peakHp - results.single.peakHp) > 3
			or math.abs(onset(results.twin) - onset(results.single)) > 100,
		"twin differs from single"
	)
	expect.truthy(results.single.peakHp ~= results.compound.peakHp, "compound differs from single")
end)

T.it("turbo speed and boost lag the throttle (spool)", function()
	local sim = F.sim("i4_t_20")
	F.warmStart(sim)
	F.holdAt(sim, 4000, 0.1, 3)
	local before = sim.s.boost
	local samples = {}
	local integ = 0
	for i = 1, 180 do
		local err = sim.s.rpm - 4000
		integ = math.clamp(integ + err / 60 * 0.6, -400, 20000)
		sim:update(1 / 60, { throttle = 1, load = math.clamp(sim.s.torque + err * 0.9 + integ, 0, 20000) })
		samples[i] = sim.s.boost
	end
	expect.less(before, 15, "little boost at light throttle")
	expect.less(samples[6], samples[180] * 0.6, "boost after 0.1 s is well below steady state")
	expect.greater(samples[180], 40, "boost builds at full throttle")
end)

T.it("intercooler lowers charge temperature", function()
	local hot = F.sim("i4_t_20", { Intercooler = "ic_pipes" })
	local cool = F.sim("i4_t_20", { Intercooler = "ic_fmic_large" })
	F.warmStart(hot)
	F.warmStart(cool)
	F.holdAt(hot, 5000, 1, 4)
	F.holdAt(cool, 5000, 1, 4)
	expect.greater(hot.s.chargeTemp, cool.s.chargeTemp + 10, "charge temperature")
end)

T.it("E85 needs flex-fuel injectors; with them it makes more power", function()
	local engine = "i4_t_20"
	local function build(fuelSystem, fuelType)
		local tune = F.tune(engine, 2, { { kind = "set", key = "fuelType", value = fuelType } })
		return F.sim(engine, { ECU = "ecu_standalone", FuelSystem = fuelSystem }, tune)
	end
	local function hasFinding(sim, code)
		for _, finding in M.TuneAdvisor.analyze(sim.spec, sim.tune) do
			if finding.code == code then
				return true
			end
		end
		return false
	end
	local wrong = build("fuel_stock", "E85")
	local right = build("fuel_1000", "E85")
	local petrol = build("fuel_1000", Ecu.defaultTune(engine).fuelType)
	expect.truthy(hasFinding(wrong, "E85Injectors"), "advisor flags E85 on stock injectors")
	expect.falsy(hasFinding(right, "E85Injectors"), "flex injectors accepted")
	for _, sim in { wrong, right, petrol } do
		F.warmStart(sim)
	end
	local a = F.holdAt(wrong, 4500, 1, 5)
	local b = F.holdAt(right, 4500, 1, 5)
	local c = F.holdAt(petrol, 4500, 1, 5)
	expect.greater(a.lambda, b.lambda + 0.15, "stock injectors run E85 lean")
	expect.truthy(wrong.s.fuelLimited, "fuel limit flagged")
	expect.greater(b.torque, c.torque, "E85 with proper injectors beats pump fuel")
end)

T.it("high-lift cams move peak power up the rev range", function()
	local stock = F.dyno(F.sim("i4_na_20"))
	local race = F.dyno(F.sim(
		"i4_na_20",
		{
			Camshaft = "cam_race",
			CylinderHead = "head_race",
			Valvetrain = "valves_race",
			ECU = "ecu_standalone",
		},
		F.tune("i4_na_20", 2, {
			{ kind = "set", key = "revLimit", value = 7600 },
		})
	))
	expect.truthy(race.valid, "race cam pull valid: " .. tostring(race.invalidReason))
	expect.greater(race.peakHpRpm, stock.peakHpRpm + 200, "peak power rpm")
end)
