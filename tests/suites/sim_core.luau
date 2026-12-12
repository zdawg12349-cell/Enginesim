--!nocheck
-- Core simulation behaviour: every engine starts, idles and makes plausible
-- stock power; the simulation is deterministic and hostile inputs are safe.

local T = require("../TestLib")
local F = require("../Fixtures")
local expect = T.expect
local M = F.M

T.suite("Simulation core")

T.it("defines exactly 17 engines with unique ids", function()
	expect.equal(#M.EngineDefinitions.list, 17, "engine count")
	local seen = {}
	for _, engine in M.EngineDefinitions.list do
		expect.falsy(seen[engine.id], "duplicate id " .. engine.id)
		seen[engine.id] = true
	end
end)

T.it("horsepower equals lb-ft x RPM / 5252", function()
	for _, rpm in { 1000, 3000, 5252, 7400 } do
		local nm = 400
		local lbft = M.Units.lbft(nm)
		expect.near(M.Units.hpFromTorque(nm, rpm), lbft * rpm / 5252, 1e-6, "hp at " .. rpm)
	end
	expect.near(M.Units.hpFromTorque(M.Units.lbft(1) ^ -1, 5252), 1, 1e-9, "crossover at 5252")
end)

T.it("every stock engine starts and idles near its target", function()
	for _, engine in M.EngineDefinitions.list do
		local sim = F.sim(engine.id)
		expect.truthy(F.warmStart(sim), engine.id .. " did not start")
		F.run(sim, 4, { throttle = 0 })
		expect.near(sim.s.rpm, engine.idleRpm, 60, engine.id .. " idle rpm")
		expect.falsy(sim.s.failed, engine.id .. " failed at idle")
	end
end)

T.it("every stock engine completes a valid dyno pull with no damage", function()
	for _, engine in M.EngineDefinitions.list do
		local sim = F.sim(engine.id)
		local result = F.dyno(sim)
		expect.truthy(result, engine.id .. " produced no result")
		expect.truthy(result.valid, engine.id .. " invalid: " .. tostring(result.invalidReason))
		expect.less(result.damageTaken, 0.5, engine.id .. " damage during stock pull")
		expect.greater(result.peakHp, 100, engine.id .. " peak hp")
		expect.less(result.peakHp, 800, engine.id .. " peak hp")
		-- Peak power can never exceed what the torque curve implies.
		for _, sample in result.samples do
			expect.near(sample.hp, M.Units.hpFromTorque(sample.torque, sample.rpm), 1e-6, "sample hp")
		end
	end
end)

T.it("engines have distinct torque curves and rpm ranges", function()
	local signatures = {}
	for _, engine in M.EngineDefinitions.list do
		local result = F.dyno(F.sim(engine.id))
		local key = string.format("%d/%d/%d", math.floor(result.peakHp), result.peakHpRpm, engine.redline)
		expect.falsy(signatures[key], engine.id .. " duplicates another engine's curve")
		signatures[key] = true
	end
end)

T.it("is deterministic for identical inputs", function()
	local function trace()
		local sim = F.sim("i4_t_20")
		F.warmStart(sim)
		F.run(sim, 6, function(t)
			return { throttle = if t % 2 < 1 then 1 else 0.1 }
		end)
		return sim:snapshot(), sim.health
	end
	local a, ha = trace()
	local b, hb = trace()
	for key, value in a do
		if type(value) == "number" then
			expect.equal(b[key], value, "field " .. key)
		end
	end
	for key, value in ha do
		expect.equal(hb[key], value, "health " .. key)
	end
end)

T.it("ignores NaN, infinite and absurd inputs", function()
	local sim = F.sim("v6_tt_35")
	F.warmStart(sim)
	local bad = { 0 / 0, math.huge, -math.huge, 1e300, -5, "x", {} }
	for _, v in bad do
		sim:update(1 / 60, { throttle = v, load = v, extraInertia = v, launch = v })
		sim:update(v, { throttle = 1 })
	end
	F.run(sim, 1, { throttle = 0.3 })
	for key, value in sim:snapshot() do
		if type(value) == "number" then
			expect.finite(value, "snapshot." .. key)
		end
	end
	expect.truthy(sim.s.running, "engine still running")
end)

T.it("throttle increases torque and manifold pressure", function()
	local sim = F.sim("i4_na_24")
	F.warmStart(sim)
	local part = F.holdAt(sim, 3500, 0.25, 4)
	local full = F.holdAt(sim, 3500, 1, 4)
	expect.greater(full.torque, part.torque * 1.3, "torque WOT vs part")
	expect.greater(full.map, part.map + 15, "MAP WOT vs part")
end)

T.it("starts take time and diesels need glow time when cold", function()
	local gas = F.sim("i4_na_20")
	gas:setTemperatures(20, 20)
	gas:start()
	local t = 0
	while not gas.s.running and t < 10 do
		gas:update(1 / 60, { throttle = 0 })
		t += 1 / 60
	end
	expect.between(t, 0.3, 2.5, "gas start time")
	local diesel = F.sim("d6_30")
	diesel:setTemperatures(10, 10)
	diesel:start()
	t = 0
	while not diesel.s.running and t < 15 do
		diesel:update(1 / 60, { throttle = 0 })
		t += 1 / 60
	end
	expect.between(t, 1.2, 8, "cold diesel start time")
end)

T.it("refuses to start an incomplete engine and explains why", function()
	local spec = F.spec("i4_na_20", { Pistons = false, ConnectingRods = false })
	local sim = M.EngineSimulation.new(spec, M.Ecu.defaultTune("i4_na_20"), { authoritative = true })
	local ok, reason = sim:start()
	expect.rejects(ok, reason)
end)

T.it("survives a minute bouncing off the limiter with stock parts", function()
	for _, id in { "i6_na_30", "i4_hr_20", "r2_13", "v12_shogun" } do
		local sim = F.sim(id)
		F.warmStart(sim)
		F.run(sim, 60, { throttle = 1 })
		expect.truthy(sim.s.running, id .. " still running")
		expect.falsy(sim.s.failed, id .. " failed: " .. tostring(sim.s.failure))
		expect.less(sim.s.oil, 135, id .. " oil temperature")
	end
end)

T.it("stops cleanly and spins down", function()
	local sim = F.sim("r2_13")
	F.warmStart(sim)
	sim:stop()
	F.run(sim, 5, { throttle = 0 })
	expect.falsy(sim.s.running, "running after stop")
	expect.less(sim.s.rpm, 30, "rpm after stop")
end)

T.it("warms up from cold toward the thermostat", function()
	local sim = F.sim("i6_na_30")
	sim:setTemperatures(20, 20)
	F.warmStart(sim)
	sim:setTemperatures(20, 20)
	sim.thermalScale = 8
	F.holdAt(sim, 2500, 0.35, 40)
	expect.greater(sim.s.coolant, 70, "coolant warmed")
	expect.less(sim.s.coolant, 105, "coolant regulated by the thermostat")
	expect.greater(sim.s.oil, 50, "oil warmed")
end)

T.it("snapshot round-trips into a predicted client simulation", function()
	local server = F.sim("v10_na_52")
	F.warmStart(server)
	F.run(server, 2, { throttle = 0.5 })
	local client = F.sim("v10_na_52", nil, nil, { authoritative = false })
	for _ = 1, 30 do
		client:applySnapshot(server:snapshot(), 0.5)
	end
	expect.near(client.s.rpm, server.s.rpm, 5, "rpm converged")
	expect.equal(client.s.running, true, "running flag")
end)
