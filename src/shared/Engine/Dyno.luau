--!strict
-- Engine dynamometer controller. Drives an EngineSimulation instance through
-- a complete, repeatable test:
--
--   Starting  -> start the engine if needed
--   Warmup    -> hold ~2,500 RPM on light load until coolant/oil are at
--                operating temperature (game-paced: accelerated heat transfer)
--   Stabilize -> wide-open throttle held at the start RPM by the absorber
--                (lets turbo engines build boost like a real step test)
--   Sweep     -> the absorber lets RPM rise at a fixed rate to the limiter;
--                brake torque is binned every 50 RPM
--   Cooldown  -> throttle closed, engine returns to idle
--
-- Power is always derived from measured torque (hp = lb-ft x RPM / 5252), so
-- the graph, the result screen and the leaderboard can never disagree.

local Shared = script.Parent.Parent
local MathUtil = require(Shared.Util.MathUtil)
local Units = require(script.Parent.Units)

local clamp = MathUtil.clamp

local Dyno = {}

Dyno.BIN_RPM = 50
Dyno.WARMUP_THERMAL_SCALE = 8
Dyno.MAX_WARMUP_SECONDS = 40
Dyno.STABILIZE_SECONDS = 2.0
Dyno.COOLDOWN_SECONDS = 3.0
Dyno.ABSORBER_MAX_NM = 6000

export type Sample = {
	rpm: number,
	torque: number,
	hp: number,
	boost: number,
	lambda: number,
	timing: number,
	egt: number,
	knock: number,
}

function Dyno.sweepPlan(spec: any, revLimit: number): (number, number, number)
	local engine = spec.engine
	local startRpm
	if spec.isDiesel then
		startRpm = math.max(engine.idleRpm + 400, 1200)
	else
		startRpm = math.max(engine.idleRpm + 1200, 2000)
	end
	local endRpm = revLimit - 120
	local rate = clamp(engine.redline * 0.065, 220, 620) -- RPM per second
	return startRpm, endRpm, rate
end

function Dyno.new(sim: any, opts: { [string]: any }?): any
	local o: { [string]: any } = opts or {}
	local spec = sim.spec
	local startRpm, endRpm, rate = Dyno.sweepPlan(spec, sim.ctl.revLimit)
	return {
		sim = sim,
		phase = "Starting",
		phaseTime = 0,
		elapsed = 0,
		startRpm = o.startRpm or startRpm,
		endRpm = o.endRpm or endRpm,
		rate = o.rate or rate,
		target = 0,
		integ = 0,
		absorber = 0,
		throttle = 0,
		bins = {} :: { [number]: { [string]: number } },
		samples = {} :: { Sample },
		lastBin = -1,
		maxBoost = -math.huge,
		maxEgt = 0,
		minLambda = math.huge,
		maxKnock = 0,
		knockSeconds = 0,
		healthStart = table.clone(sim.health),
		result = nil :: any,
		aborted = false,
		abortReason = nil :: string?,
		skipWarmup = o.skipWarmup == true,
		newSamples = {} :: { Sample },
	}
end

local function setPhase(run: any, phase: string)
	run.phase = phase
	run.phaseTime = 0
	run.integ = 0
end

function Dyno.abort(run: any, reason: string)
	if run.phase == "Done" or run.phase == "Aborted" then
		return
	end
	run.aborted = true
	run.abortReason = reason
	run.sim.thermalScale = 1
	setPhase(run, "Aborted")
	run.result = Dyno.buildResult(run)
end

-- Absorber torque needed to make engine speed follow `target`.
local function absorberControl(run: any, target: number, targetRate: number, dt: number): number
	local sim = run.sim
	local s = sim.s
	local inertia = sim.spec.inertia
	local err = s.rpm - target
	run.integ = clamp(run.integ + err * dt * 0.6, -400, Dyno.ABSORBER_MAX_NM)
	-- Feed-forward: whatever the engine produces minus what is needed to
	-- accelerate its own inertia at the requested rate.
	local feedForward = s.torque - inertia * targetRate * Units.RPM_TO_RADS
	local torque = feedForward + err * 0.9 + run.integ
	return clamp(torque, 0, Dyno.ABSORBER_MAX_NM)
end

local function recordSample(run: any)
	local s = run.sim.s
	local bin = math.floor(s.rpm / Dyno.BIN_RPM + 0.5)
	local entry = run.bins[bin]
	if not entry then
		entry = { n = 0, rpm = 0, torque = 0, boost = 0, lambda = 0, timing = 0, egt = 0, knock = 0 }
		run.bins[bin] = entry
	end
	entry.n += 1
	entry.rpm += s.rpm
	entry.torque += s.torque
	entry.boost += s.boost
	entry.lambda += s.lambda
	entry.timing += s.timing
	entry.egt += s.egt
	entry.knock += s.knock
	-- Finalise bins the sweep has moved past (live graph feed).
	if bin > run.lastBin then
		for b = math.max(run.lastBin, bin - 3), bin - 1 do
			local e = run.bins[b]
			if e and not e.final and e.n > 0 then
				e.final = true
				local rpm = e.rpm / e.n
				local torque = e.torque / e.n
				local sample: Sample = {
					rpm = rpm,
					torque = torque,
					hp = Units.hpFromTorque(torque, rpm),
					boost = e.boost / e.n,
					lambda = e.lambda / e.n,
					timing = e.timing / e.n,
					egt = e.egt / e.n,
					knock = e.knock / e.n,
				}
				table.insert(run.samples, sample)
				table.insert(run.newSamples, sample)
			end
		end
		run.lastBin = bin
	end
	run.maxBoost = math.max(run.maxBoost, s.boost)
	run.maxEgt = math.max(run.maxEgt, s.egt)
	if s.lambda < 50 then
		run.minLambda = math.min(run.minLambda, s.lambda)
	end
	run.maxKnock = math.max(run.maxKnock, s.knock)
end

-- Advances the dyno by dt seconds (drives the simulation itself).
function Dyno.update(run: any, dt: number)
	local phase = run.phase
	if phase == "Done" or phase == "Aborted" then
		return
	end
	local sim = run.sim
	local s = sim.s
	local spec = sim.spec
	run.elapsed += dt
	run.phaseTime += dt
	local inputs = { throttle = 0, load = 0 }

	if s.failed then
		Dyno.abort(run, s.failure or "The engine failed during the run.")
		return
	end

	if phase == "Starting" then
		if s.running then
			setPhase(run, if run.skipWarmup then "Stabilize" else "Warmup")
		elseif not s.cranking then
			if run.phaseTime > 0.1 then
				local ok, reason = sim:start()
				if not ok and not s.running then
					Dyno.abort(run, reason or "The engine would not start.")
					return
				end
			end
		elseif run.phaseTime > 15 then
			Dyno.abort(run, "The engine would not start.")
			return
		end
	elseif phase == "Warmup" then
		sim.thermalScale = Dyno.WARMUP_THERMAL_SCALE
		local hold = math.min(2500, spec.engine.redline * 0.45)
		-- Simple speed governor on the throttle with light absorber load.
		run.throttle = clamp(run.throttle + (hold - s.rpm) * dt * 0.0004, 0.05, 0.6)
		inputs.throttle = run.throttle
		inputs.load = spec.displacement * 12
		local warm = s.coolant >= spec.thermostat - 2 and s.oil >= 70
		if warm or run.phaseTime > Dyno.MAX_WARMUP_SECONDS then
			sim.thermalScale = 1
			setPhase(run, "Stabilize")
		end
	elseif phase == "Stabilize" then
		run.target = run.startRpm
		inputs.throttle = if run.phaseTime > 0.3 then 1 else run.phaseTime / 0.3
		inputs.load = absorberControl(run, run.startRpm, 0, dt)
		if run.phaseTime >= Dyno.STABILIZE_SECONDS and math.abs(s.rpm - run.startRpm) < 80 then
			setPhase(run, "Sweep")
			run.target = run.startRpm
		elseif run.phaseTime > Dyno.STABILIZE_SECONDS + 6 then
			Dyno.abort(run, "The engine could not hold the start RPM.")
			return
		end
	elseif phase == "Sweep" then
		run.target = math.min(run.target + run.rate * dt, run.endRpm)
		inputs.throttle = 1
		inputs.load = absorberControl(run, run.target, run.rate, dt)
		if s.rpm >= run.startRpm - 30 then
			recordSample(run)
		end
		if s.knock > 0.15 then
			run.knockSeconds += dt
		end
		-- Finish at the end RPM / limiter, or if the engine cannot accelerate
		-- any further even with the absorber unloaded.
		local stalledSweep = run.phaseTime > (run.endRpm - run.startRpm) / run.rate * 2.5 + 8
		if s.rpm >= run.endRpm - 15 or s.limiter or stalledSweep then
			setPhase(run, "Cooldown")
		end
		if not s.running then
			Dyno.abort(run, "The engine stopped during the sweep.")
			return
		end
	elseif phase == "Cooldown" then
		inputs.throttle = 0
		inputs.load = 0
		if run.phaseTime >= Dyno.COOLDOWN_SECONDS then
			setPhase(run, "Done")
			run.result = Dyno.buildResult(run)
		end
	end
	run.absorber = inputs.load
	sim:update(dt, inputs)
end

function Dyno.takeNewSamples(run: any): { Sample }
	local list = run.newSamples
	run.newSamples = {}
	return list
end

function Dyno.buildResult(run: any): any
	local sim = run.sim
	local spec = sim.spec
	local samples = run.samples
	table.sort(samples, function(a: Sample, b: Sample): boolean
		return a.rpm < b.rpm
	end)
	local peakHp, peakHpRpm, peakTq, peakTqRpm = 0, 0, 0, 0
	local finite = true
	for _, sample in samples do
		if not (MathUtil.isFinite(sample.torque) and MathUtil.isFinite(sample.rpm)) then
			finite = false
		end
		if sample.hp > peakHp then
			peakHp, peakHpRpm = sample.hp, sample.rpm
		end
		if sample.torque > peakTq then
			peakTq, peakTqRpm = sample.torque, sample.rpm
		end
	end
	local covered = 0
	if #samples > 1 then
		covered = (samples[#samples].rpm - samples[1].rpm) / math.max(1, run.endRpm - run.startRpm)
	end
	local valid = true
	local reason: string? = nil
	if run.aborted then
		valid, reason = false, run.abortReason
	elseif not finite then
		valid, reason = false, "Invalid measurement."
	elseif covered < 0.8 then
		valid, reason = false, "The sweep did not cover enough of the RPM range."
	elseif not spec.canStart then
		valid, reason = false, "The build is incomplete."
	end
	local damage = 0
	for key, start in run.healthStart do
		damage += math.max(0, start - (sim.health[key] or start))
	end
	return {
		engineId = spec.engineId,
		peakHp = peakHp,
		peakHpRpm = peakHpRpm,
		peakTorque = peakTq,
		peakTorqueLbft = Units.lbft(peakTq),
		peakTorqueRpm = peakTqRpm,
		maxRpm = if #samples > 0 then samples[#samples].rpm else 0,
		samples = samples,
		maxBoost = if run.maxBoost == -math.huge then 0 else run.maxBoost,
		maxEgt = run.maxEgt,
		minLambda = if run.minLambda == math.huge then 1 else run.minLambda,
		maxKnock = run.maxKnock,
		knockSeconds = run.knockSeconds,
		duration = run.elapsed,
		valid = valid,
		invalidReason = reason,
		naturallyAspirated = not spec.isTurbo,
		stockBlock = spec.stockBlock,
		diesel = spec.isDiesel,
		damageTaken = damage,
		failure = sim.s.failure,
	}
end

return Dyno
