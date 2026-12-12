--!nocheck
-- ECU: patch validation (hostile values, tier gating), sanitising stored
-- tunes, and proof that settings change the engine's behaviour.

local T = require("../TestLib")
local F = require("../Fixtures")
local expect = T.expect
local M = F.M
local Ecu = M.Ecu

T.suite("ECU tuning")

local ENGINE = "i4_t_20"

T.it("rejects NaN, infinity, wrong types and out-of-range values", function()
	local tune = Ecu.defaultTune(ENGINE)
	local bad = { 0 / 0, math.huge, -math.huge, "7000", {}, true, 1e12, -1e12 }
	for _, value in bad do
		local ok, reason = Ecu.applyPatch(ENGINE, 3, tune, { kind = "set", key = "revLimit", value = value })
		expect.rejects(ok, reason, "revLimit=" .. tostring(value))
		ok, reason = Ecu.applyPatch(ENGINE, 3, tune, { kind = "cells", map = "ignition", cells = { { 1, 1, value } } })
		expect.rejects(ok, reason, "ignition cell=" .. tostring(value))
		ok, reason = Ecu.applyPatch(ENGINE, 3, tune, {
			kind = "row",
			map = "boost",
			values = { value, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
		})
		expect.rejects(ok, reason, "boost row=" .. tostring(value))
	end
end)

T.it("rejects malformed patches", function()
	local tune = Ecu.defaultTune(ENGINE)
	local cyclic = { kind = "set" }
	cyclic.self = cyclic
	local patches = {
		nil,
		42,
		"reset",
		{},
		{ kind = "explode" },
		{ kind = "set", key = "__index", value = 1 },
		{ kind = "set", key = "maps", value = true },
		{ kind = "cells", map = "boost", cells = {} },
		{ kind = "cells", map = "ignition", cells = { { 0, 1, 10 } } },
		{ kind = "cells", map = "ignition", cells = { { 1, 13, 10 } } },
		{ kind = "cells", map = "ignition", cells = { { 1.5, 1, 10 } } },
		{ kind = "cells", map = "ignition", cells = { "x" } },
		{ kind = "row", map = "boost", values = { 1, 2, 3 } },
		{ kind = "row", map = "ignition", values = {} },
		cyclic,
	}
	for i = 1, #patches + 1 do
		local ok, reason = Ecu.applyPatch(ENGINE, 3, tune, patches[i])
		expect.rejects(ok, reason, "patch #" .. i)
	end
	-- The original tune must never be mutated by a rejected or accepted patch.
	local before = Ecu.copy(tune)
	Ecu.applyPatch(ENGINE, 3, tune, { kind = "cells", map = "ignition", cells = { { 2, 2, 30 } } })
	expect.equal(tune.ignition[2][2], before.ignition[2][2], "input tune untouched")
end)

T.it("gates settings by ECU tier", function()
	local tune = Ecu.defaultTune(ENGINE)
	local ok, reason = Ecu.applyPatch(ENGINE, 0, tune, { kind = "set", key = "timingOffset", value = 2 })
	expect.rejects(ok, reason, "factory ECU timing")
	ok, reason = Ecu.applyPatch(ENGINE, 1, tune, { kind = "cells", map = "ignition", cells = { { 1, 1, 10 } } })
	expect.rejects(ok, reason, "piggyback map edit")
	ok, reason = Ecu.applyPatch(ENGINE, 2, tune, { kind = "set", key = "antiLag", value = true })
	expect.rejects(ok, reason, "standalone anti-lag")
	ok = Ecu.applyPatch(ENGINE, 3, tune, { kind = "set", key = "antiLag", value = true })
	expect.truthy(ok, "race ECU anti-lag")
	local engine = M.EngineDefinitions.byId[ENGINE]
	ok, reason = Ecu.applyPatch(ENGINE, 1, tune, { kind = "set", key = "revLimit", value = engine.limiter + 900 })
	expect.rejects(ok, reason, "piggyback rev ceiling")
	local ok2, clamped = Ecu.applyPatch(ENGINE, 1, tune, { kind = "set", key = "timingOffset", value = 8 })
	expect.truthy(ok2, "piggyback timing accepted")
	expect.equal(clamped.timingOffset, 4, "piggyback timing clamped")
	ok, reason = Ecu.applyPatch("d6_30", 2, Ecu.defaultTune("d6_30"), { kind = "set", key = "fuelType", value = "E85" })
	expect.rejects(ok, reason, "gasoline fuel in a diesel")
end)

T.it("resolve falls back to factory values when the ECU cannot use a setting", function()
	local tune = F.tune(ENGINE, 3, { { kind = "set", key = "timingOffset", value = 6 } })
	local stockSpec = F.spec(ENGINE)
	local resolved = Ecu.resolve(stockSpec, tune)
	expect.equal(resolved.timingOffset, Ecu.defaultTune(ENGINE).timingOffset, "factory ECU ignores offset")
	local raceSpec = F.spec(ENGINE, { ECU = "ecu_race" })
	expect.equal(Ecu.resolve(raceSpec, tune).timingOffset, 6, "race ECU applies offset")
end)

T.it("sanitize repairs corrupted stored tunes", function()
	local garbage = {
		revLimit = 0 / 0,
		idleRpm = 1e9,
		fuelType = "Rocket",
		limiterType = 5,
		ignition = { { "a", math.huge }, 7 },
		afr = "x",
		boost = { -1e9 },
		knockControl = "yes",
	}
	local tune = Ecu.sanitize(ENGINE, garbage)
	local engine = M.EngineDefinitions.byId[ENGINE]
	expect.finite(tune.revLimit)
	expect.less(tune.idleRpm, engine.idleRpm + 601, "idle clamped")
	expect.equal(tune.fuelType, Ecu.defaultTune(ENGINE).fuelType, "fuel defaulted")
	expect.equal(tune.limiterType, "FuelCut", "limiter defaulted")
	expect.equal(tune.boost[1], 0, "boost clamped to floor")
	expect.equal(type(tune.knockControl), "boolean", "knock control boolean")
	for r = 1, Ecu.LOAD_POINTS do
		for c = 1, Ecu.RPM_POINTS do
			expect.finite(tune.ignition[r][c])
			expect.finite(tune.afr[r][c])
		end
	end
	expect.equal(Ecu.sanitize(ENGINE, nil).revLimit, Ecu.defaultTune(ENGINE).revLimit, "nil -> defaults")
end)

T.it("timing changes torque (advance to MBT gains, heavy retard loses)", function()
	local overrides = { ECU = "ecu_standalone" }
	local function torqueWith(offset)
		local sim = F.sim(
			"i4_na_24",
			overrides,
			F.tune("i4_na_24", 2, {
				{ kind = "set", key = "timingOffset", value = offset },
			})
		)
		F.warmStart(sim)
		return F.holdAt(sim, 4500, 1, 4).torque
	end
	local base = torqueWith(0)
	local retarded = torqueWith(-10)
	expect.greater(base, retarded * 1.04, "retard costs torque")
end)

T.it("boost offset raises boost and power on a turbo engine", function()
	-- A turbo with headroom above the stock target (the stock unit is near
	-- its shaft-speed limit at the factory boost).
	local overrides = { ECU = "ecu_standalone", Wastegate = "wg_ported_ebc", Turbo = "turbo_medium" }
	local function measure(offset)
		local sim = F.sim(
			ENGINE,
			overrides,
			F.tune(ENGINE, 2, {
				{ kind = "set", key = "boostOffset", value = offset },
			})
		)
		F.warmStart(sim)
		return F.holdAt(sim, 5500, 1, 6)
	end
	local base = measure(0)
	local raised = measure(15)
	expect.greater(raised.boost, base.boost + 10, "boost")
	expect.greater(raised.torque, base.torque * 1.03, "torque")
end)

T.it("overboost protection cuts power and the advisor warns about it", function()
	local overrides = { ECU = "ecu_standalone", Wastegate = "wg_ported_ebc", Turbo = "turbo_medium" }
	local tune = F.tune(ENGINE, 2, { { kind = "set", key = "boostOffset", value = 40 } })
	local spec = F.spec(ENGINE, overrides)
	local warned = false
	for _, finding in M.TuneAdvisor.analyze(spec, tune) do
		if finding.code == "OverboostCut" then
			warned = true
		end
	end
	expect.truthy(warned, "advisor warns that the target exceeds the overboost limit")
	local sim = F.sim(ENGINE, overrides, tune)
	F.warmStart(sim)
	sim:drainEvents()
	F.holdAt(sim, 5000, 1, 4)
	local sawCut = sim.s.warn.Overboost ~= nil
	local events = sim:drainEvents()
	local overboostEvent = false
	for _, event in events do
		if event.t == "Overboost" then
			overboostEvent = true
		end
	end
	expect.truthy(sawCut or overboostEvent, "overboost protection engaged")
end)

T.it("rev limiter holds the engine at the configured limit", function()
	local tune = F.tune("i6_na_30", 2, { { kind = "set", key = "revLimit", value = 5000 } })
	local sim = F.sim("i6_na_30", { ECU = "ecu_standalone" }, tune)
	F.warmStart(sim)
	local peak = 0
	F.run(sim, 4, function()
		peak = math.max(peak, sim.s.rpm)
		return { throttle = 1 }
	end)
	expect.between(peak, 4950, 5300, "limiter peak rpm")
end)

T.it("idle target follows the tune", function()
	local engine = M.EngineDefinitions.byId.i4_na_20
	local tune = F.tune("i4_na_20", 1, { { kind = "set", key = "idleRpm", value = engine.idleRpm + 300 } })
	local sim = F.sim("i4_na_20", { ECU = "ecu_piggyback" }, tune)
	F.warmStart(sim)
	F.run(sim, 5, { throttle = 0 })
	expect.near(sim.s.rpm, engine.idleRpm + 300, 80, "raised idle")
end)

T.it("launch control holds launch rpm with the pedal down", function()
	local engine = "i4_t_20"
	local tune = F.tune(engine, 2, {
		{ kind = "set", key = "launchEnabled", value = true },
		{ kind = "set", key = "launchRpm", value = 4000 },
	})
	local sim = F.sim(engine, { ECU = "ecu_standalone" }, tune)
	F.warmStart(sim)
	local maxRpm = 0
	F.run(sim, 3, function(t)
		if t > 1 then
			maxRpm = math.max(maxRpm, sim.s.rpm)
		end
		return { throttle = 1, launch = true }
	end)
	expect.between(maxRpm, 3800, 4400, "launch hold")
	expect.truthy(sim.s.launchActive, "launch active flag")
end)

T.it("tune advisor flags dangerous timing and stays quiet on stock", function()
	local spec = F.spec(ENGINE, { ECU = "ecu_standalone" })
	local stock = M.TuneAdvisor.analyze(spec, Ecu.defaultTune(ENGINE))
	for _, finding in stock do
		expect.truthy(finding.level ~= "Danger", "stock tune flagged: " .. finding.text)
	end
	local cells = {}
	for r = 5, 8 do
		for c = 6, 12 do
			table.insert(cells, { r, c, 45 })
		end
	end
	local risky = F.tune(ENGINE, 2, {
		{ kind = "cells", map = "ignition", cells = cells },
		{ kind = "set", key = "knockControl", value = false },
	})
	local findings = M.TuneAdvisor.analyze(spec, risky)
	local danger = false
	for _, finding in findings do
		if finding.level == "Danger" then
			danger = true
		end
		expect.truthy(type(finding.text) == "string" and #finding.text > 10, "finding has text")
	end
	expect.truthy(danger, "aggressive timing without knock control is dangerous")
end)

T.it("tune diff reports exactly what changed", function()
	local a = Ecu.defaultTune(ENGINE)
	local b = F.tune(ENGINE, 2, {
		{ kind = "set", key = "revLimit", value = a.revLimit - 200 },
		{ kind = "cells", map = "ignition", cells = { { 3, 4, 20 }, { 3, 5, 21 } } },
	})
	local diff = M.TuneAdvisor.diff(a, b)
	expect.equal(#diff.scalars, 1, "scalar changes")
	expect.equal(diff.scalars[1].key, "revLimit", "changed key")
	expect.equal(diff.ignitionCells <= 2 and diff.ignitionCells >= 1, true, "ignition cells")
	expect.equal(diff.afrCells, 0, "afr untouched")
	expect.equal(M.TuneAdvisor.diff(a, Ecu.copy(a)).changed, 0, "identical tunes")
end)
