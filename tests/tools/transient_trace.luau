--!nocheck
-- Start, idle, free-rev, limiter and lift-off behaviour (calibration aid).
-- Usage: lune run tests/tools/transient_trace.luau [engineId]
local process = require("@lune/process")
local Harness = require("../Harness")
local game = Harness.loadPlace()
local load = Harness.sharedLoader(game)
local E = load("Data/EngineDefinitions")
local B = load("Engine/BuildModel")
local Ecu = load("Engine/Ecu")
local Sim = load("Engine/EngineSimulation")
for _, engine in E.list do
	if process.args[1] == nil or process.args[1] == engine.id then
		local sim = Sim.new(B.derive(engine.id, engine.stock), Ecu.defaultTune(engine.id), { authoritative = true })
		local dt = 1 / 60
		local t = 0
		local function run(seconds, throttle)
			local minR, maxR, sum, n = math.huge, 0, 0, 0
			local stop = t + seconds
			while t < stop do
				sim:update(dt, { throttle = throttle })
				t += dt
				local rpm = sim.s.rpm
				minR, maxR, sum, n = math.min(minR, rpm), math.max(maxR, rpm), sum + rpm, n + 1
			end
			return minR, maxR, sum / n
		end
		sim:start()
		local startT
		for _ = 1, 600 do
			sim:update(dt, { throttle = 0 })
			t += dt
			if sim.s.running then
				startT = t
				break
			end
		end
		run(3, 0)
		local cmin, cmax, cavg = run(4, 0)
		local coldMap = sim.s.map
		sim:setTemperatures(90, 90)
		run(4, 0)
		local hmin, hmax, havg = run(4, 0)
		local hotMap, hotLam = sim.s.map, sim.s.lambda
		-- Free rev: time from idle to 90% of redline at full throttle.
		local t0 = t
		local revT
		while t - t0 < 10 do
			sim:update(dt, { throttle = 1 })
			t += dt
			if sim.s.rpm >= engine.redline * 0.9 then
				revT = t - t0
				break
			end
		end
		run(0.6, 1)
		local lmin, lmax = run(2, 1) -- on the limiter
		sim:drainEvents()
		run(2.5, 0) -- lift off
		local counts = {}
		for _, ev in sim:drainEvents() do
			counts[ev.t] = (counts[ev.t] or 0) + 1
		end
		local evs = {}
		for k, v in counts do
			table.insert(evs, k .. "=" .. v)
		end
		table.sort(evs)
		print(
			string.format(
				"%-11s start %.2fs | cold idle %4d [%4d-%4d] map %.0f | hot idle %4d [%4d-%4d] (target %d) map %.0f lam %.2f | rev %.2fs | limiter %d-%d | liftoff %s | warn %s",
				engine.id,
				startT or -1,
				cavg,
				cmin,
				cmax,
				coldMap,
				havg,
				hmin,
				hmax,
				engine.idleRpm,
				hotMap,
				hotLam,
				revT or -1,
				lmin,
				lmax,
				table.concat(evs, " "),
				table.concat(sim:activeWarnings(), ",")
			)
		)
	end
end
