--!nocheck
-- Shared fixtures for the test suites: loads the built place once and offers
-- helpers to derive builds, create simulations and drive them.

local Harness = require("./Harness")

local Fixtures = {}

local game = Harness.loadPlace()
local load = Harness.sharedLoader(game)
Fixtures.game = game
Fixtures.load = load
Fixtures.Harness = Harness

local M = {
	EngineDefinitions = load("Data/EngineDefinitions"),
	PartCatalog = load("Data/PartCatalog"),
	PartSlots = load("Data/PartSlots"),
	Progression = load("Data/Progression"),
	BuildModel = load("Engine/BuildModel"),
	Combustion = load("Engine/Combustion"),
	Compatibility = load("Engine/Compatibility"),
	Damage = load("Engine/Damage"),
	Dyno = load("Engine/Dyno"),
	Ecu = load("Engine/Ecu"),
	EngineSimulation = load("Engine/EngineSimulation"),
	TuneAdvisor = load("Engine/TuneAdvisor"),
	Turbo = load("Engine/Turbo"),
	Units = load("Engine/Units"),
	StateCodec = load("Net/StateCodec"),
	MathUtil = load("Util/MathUtil"),
	Validate = load("Util/Validate"),
	Rng = load("Util/Rng"),
}
Fixtures.M = M

-- Stock parts of an engine with overrides applied. An override of `false`
-- removes the slot.
function Fixtures.installed(engineId: string, overrides: { [string]: any }?): { [string]: string }
	local engine = M.EngineDefinitions.byId[engineId]
	assert(engine, "unknown engine " .. engineId)
	local out = table.clone(engine.stock)
	for slot, partId in overrides or {} do
		if partId == false then
			out[slot] = nil
		else
			out[slot] = partId
		end
	end
	return out
end

function Fixtures.spec(engineId: string, overrides: { [string]: any }?): any
	return M.BuildModel.derive(engineId, Fixtures.installed(engineId, overrides))
end

-- Default tune with validated patches applied (errors if any is rejected).
function Fixtures.tune(engineId: string, tier: number, patches: { any }?): any
	local tune = M.Ecu.defaultTune(engineId)
	for _, patch in patches or {} do
		local ok, result = M.Ecu.applyPatch(engineId, tier, tune, patch)
		assert(ok, "patch rejected: " .. tostring(result))
		tune = result
	end
	return tune
end

function Fixtures.sim(engineId: string, overrides: { [string]: any }?, tune: any?, opts: any?): any
	local spec = Fixtures.spec(engineId, overrides)
	local o = opts or {}
	if o.authoritative == nil then
		o.authoritative = true
	end
	return M.EngineSimulation.new(spec, tune or M.Ecu.defaultTune(engineId), o)
end

-- Runs the simulation for `seconds` at 60 Hz. `inputs` may be a table or a
-- function(t) returning one.
function Fixtures.run(sim: any, seconds: number, inputs: any?)
	local dt = 1 / 60
	local t = 0
	while t < seconds - 1e-9 do
		local i = if type(inputs) == "function" then inputs(t) else inputs
		sim:update(dt, i or { throttle = 0 })
		t += dt
	end
end

-- Brings an engine to operating temperature and starts it. Returns true when
-- it is running.
function Fixtures.warmStart(sim: any, maxSeconds: number?): boolean
	sim:setTemperatures(88, 88)
	local ok = sim:start()
	if not ok then
		return false
	end
	local t = 0
	while not sim.s.running and t < (maxSeconds or 8) do
		sim:update(1 / 60, { throttle = 0 })
		t += 1 / 60
	end
	Fixtures.run(sim, 1.5, { throttle = 0 })
	return sim.s.running
end

-- Complete dyno pull. Returns the result table.
function Fixtures.dyno(sim: any, opts: any?): any
	local run = M.Dyno.new(sim, opts)
	local t = 0
	while run.phase ~= "Done" and run.phase ~= "Aborted" and t < 240 do
		M.Dyno.update(run, 1 / 60)
		t += 1 / 60
	end
	return run.result, run
end

-- Holds the engine at `rpm` with a PI absorber at fixed throttle and returns
-- the average of key state fields over the second half of the hold.
function Fixtures.holdAt(sim: any, rpm: number, throttle: number, seconds: number): { [string]: number }
	local s = sim.s
	local integ = 0
	local sums: { [string]: number } = {}
	local n = 0
	local t = 0
	local dt = 1 / 60
	while t < seconds do
		local err = s.rpm - rpm
		integ = math.clamp(integ + err * dt * 0.6, -400, 20000)
		local load = math.clamp(s.torque + err * 0.9 + integ, 0, 20000)
		sim:update(dt, { throttle = throttle, load = load })
		t += dt
		if t > seconds * 0.5 then
			n += 1
			for _, key in { "rpm", "torque", "map", "boost", "egt", "lambda", "turboSpeed", "timing", "knock" } do
				sums[key] = (sums[key] or 0) + (s[key] or 0)
			end
		end
	end
	for key, value in sums do
		sums[key] = value / math.max(n, 1)
	end
	return sums
end

return Fixtures
