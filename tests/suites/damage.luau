--!nocheck
-- Damage is deterministic and explainable: the same abuse produces the same
-- failure with a readable cause; safe running produces none; repairs work.

local T = require("../TestLib")
local F = require("../Fixtures")
local expect = T.expect
local M = F.M
local Ecu = M.Ecu

T.suite("Damage and repair")

local function overRevSim()
	local engine = M.EngineDefinitions.byId.i4_na_20
	local tune = F.tune("i4_na_20", 3, {
		{ kind = "set", key = "revLimit", value = Ecu.maxRevLimit(engine, 3) },
	})
	local sim = F.sim("i4_na_20", { ECU = "ecu_race", Camshaft = "cam_race", CylinderHead = "head_race" }, tune)
	assert(sim.spec.canStart, table.concat(sim.spec.blockers, "; "))
	assert(F.warmStart(sim), "over-rev test engine did not start")
	return sim
end

local function abuse(sim, seconds)
	local t = 0
	while t < seconds and not sim.s.failed do
		sim:update(1 / 60, { throttle = 1 })
		t += 1 / 60
	end
	return t
end

T.it("over-revving causes an explained mechanical failure", function()
	local sim = overRevSim()
	abuse(sim, 30)
	expect.truthy(sim:isDamaged(), "engine took damage")
	expect.truthy(sim.s.failed, "engine failed")
	expect.truthy(
		type(sim.s.failure) == "string" and sim.s.failure:find("RPM") ~= nil,
		"cause mentions RPM: " .. tostring(sim.s.failure)
	)
	expect.truthy(sim.s.failure:find("failure") ~= nil, "message names the failure")
	local ok, reason = sim:start()
	expect.rejects(ok, reason, "broken engine refuses to start")
end)

T.it("the same abuse produces the same failure (no randomness)", function()
	local a = overRevSim()
	local b = overRevSim()
	local ta = abuse(a, 30)
	local tb = abuse(b, 30)
	expect.equal(ta, tb, "time to failure")
	expect.equal(a.s.failure, b.s.failure, "failure message")
	for key, value in a.health do
		expect.equal(b.health[key], value, "health " .. key)
	end
end)

T.it("knock damages pistons when knock control is disabled", function()
	-- Six degrees more advance than the factory map everywhere.
	local base = Ecu.defaultTune("i4_t_20")
	local cells = {}
	for r = 1, Ecu.LOAD_POINTS do
		for c = 1, Ecu.RPM_POINTS do
			table.insert(cells, { r, c, base.ignition[r][c] + 6 })
		end
	end
	local function run(knockControl)
		local tune = F.tune("i4_t_20", 2, {
			{ kind = "cells", map = "ignition", cells = cells },
			{ kind = "set", key = "knockControl", value = knockControl },
		})
		local sim = F.sim("i4_t_20", { ECU = "ecu_standalone" }, tune)
		F.warmStart(sim)
		F.holdAt(sim, 4500, 1, 8)
		return sim
	end
	local unprotected = run(false)
	local protected = run(true)
	expect.less(unprotected.health.Pistons, 99, "pistons damaged without knock control")
	expect.truthy(
		(unprotected.damageCause.Pistons or ""):find("knock") ~= nil,
		"piston damage cause is knock: " .. tostring(unprotected.damageCause.Pistons)
	)
	expect.greater(protected.health.Pistons, 99, "knock control retards timing and protects the pistons")
	expect.greater(protected.s.knockRetard, 1, "knock control pulled timing")
end)

T.it("overheating damages the head gasket with a temperature cause", function()
	local sim = F.sim("i6_na_30")
	F.warmStart(sim)
	for _ = 1, 600 do
		sim:setTemperatures(132, 120)
		sim:update(1 / 60, { throttle = 0.2 })
	end
	expect.less(sim.health.HeadGasket, 100, "head gasket damaged")
	expect.truthy((sim.damageCause.HeadGasket or ""):find("overheated") ~= nil, "cause: overheated")
	expect.truthy(sim.s.warn.CoolantHot ~= nil or #sim:activeWarnings() > 0, "a warning is shown")
end)

T.it("repair restores health and allows a restart", function()
	local sim = overRevSim()
	abuse(sim, 30)
	expect.truthy(sim.s.failed, "failed first")
	sim:repair()
	expect.falsy(sim:isDamaged(), "fully repaired")
	expect.falsy(sim.s.failed, "failure cleared")
	sim:stop()
	F.run(sim, 3, { throttle = 0 })
	expect.truthy(F.warmStart(sim), "restarts after repair")
end)

T.it("sanitizeHealth rejects hostile stored values", function()
	local health = M.Damage.sanitizeHealth({ Block = 0 / 0, Pistons = math.huge, Turbo = -5, Timing = "x", Bogus = 3 })
	for _, key in M.Damage.COMPONENTS do
		expect.finite(health[key], key)
		expect.between(health[key], 0, 100, key)
	end
	expect.equal(health.Bogus, nil, "unknown keys dropped")
end)

T.it("normal driving causes no damage", function()
	local sim = F.sim("dv8_67")
	F.warmStart(sim)
	-- Road-load style absorber: torque demand rises with engine speed.
	F.run(sim, 30, function(t)
		local accelerating = t % 6 < 3
		local krpm = sim.s.rpm / 1000
		return { throttle = if accelerating then 0.8 else 0.05, load = 30 + 45 * krpm * krpm }
	end)
	expect.truthy(sim.s.running, "still running")
	for key, value in sim.health do
		expect.equal(value, 100, key .. " damaged by normal driving: " .. tostring(sim.damageCause[key]))
	end
end)
