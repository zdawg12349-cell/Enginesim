--!strict
-- The engine sound mix as a pure function of the engine state (unit
-- tested). EngineAudio applies the result to AudioPlayers every frame.
--
-- Twenty continuous layers per engine, each a seamless loop from the
-- synthesised banks (AudioBanks), grouped by where the sound comes from:
--   exhaust : idle, on_low/mid/high (full load), off_low/mid/high (overrun),
--             hc_low/mid/high (high-lift cam), limiter
--   intake  : intake (induction roar + throttle hiss)
--   block   : mech (valvetrain, chain/gear whine, injectors), crank
--             (starter), fan, boil (overheating)
--   turbo   : turbo1, turbo2 (blade whine per unit), hiss (inlet air),
--             surge (compressor flutter)
--   wastegate: wastegate (vent hiss/roar)
-- Loops are rendered at a reference RPM; PlaybackSpeed = rpm / that.
-- Neighbouring RPM loops cross-fade with equal power; load moves the mix
-- between full-load and overrun loops. The muffler is a real low-pass and
-- gain on the exhaust bus (spec.sound: mufflerHighCut, exhaustLevel), so changing
-- or removing it changes what you hear (exhaustLevel sets the bus gain).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local AudioBanks = require(Shared.Audio.AudioBanks)

local EngineAudioMix = {}

EngineAudioMix.LAYERS = {
	"idle",
	"on_low",
	"on_mid",
	"on_high",
	"off_low",
	"off_mid",
	"off_high",
	"hc_low",
	"hc_mid",
	"hc_high",
	"limiter",
	"intake",
	"mech",
	"crank",
	"fan",
	"boil",
	"turbo1",
	"turbo2",
	"hiss",
	"surge",
	"wastegate",
}

-- Emitter each layer plays from, and the volume setting that scales it.
EngineAudioMix.BUS = {
	idle = "exhaust",
	on_low = "exhaust",
	on_mid = "exhaust",
	on_high = "exhaust",
	off_low = "exhaust",
	off_mid = "exhaust",
	off_high = "exhaust",
	hc_low = "exhaust",
	hc_mid = "exhaust",
	hc_high = "exhaust",
	limiter = "exhaust",
	intake = "intake",
	mech = "block",
	crank = "block",
	fan = "block",
	boil = "block",
	turbo1 = "turbo",
	turbo2 = "turbo",
	hiss = "turbo",
	surge = "turbo",
	wastegate = "wastegate",
} :: { [string]: string }

-- Settings slider per bus (all engine buses are also scaled by "engine").
EngineAudioMix.CATEGORY = {
	exhaust = "exhaust",
	intake = "engine",
	block = "mechanical",
	turbo = "turbo",
	wastegate = "turbo",
	bov = "turbo",
} :: { [string]: string }

EngineAudioMix.MAX_SPEED = 3
EngineAudioMix.MIN_SPEED = 0.25
-- Tail-pipe level (spec.sound.exhaustLevel, dB re an open pipe) that plays
-- at unity on the exhaust bus. Stock systems sit a few dB below it, a
-- muffler delete about 20 dB above the quietest touring muffler.
EngineAudioMix.EXHAUST_REFERENCE_DB = -14
EngineAudioMix.MAX_EXHAUST_GAIN = 3

-- Loudness of each loop family relative to full-load exhaust.
local IDLE_GAIN = 0.55
local OFF_GAIN = 0.42
local WHINE: { [string]: number } = { Small = 0.55, Medium = 0.75, Large = 1.0 }

export type Point = { rpm: number, on: string, off: string?, hc: string? }

export type Profile = {
	engineId: string,
	points: { Point }, -- RPM loop points (idle first)
	regions: { [string]: string }, -- layer name -> AudioBanks region key
	refRpm: { [string]: number }, -- layer name -> loop reference RPM
	idleRpm: number,
	redline: number,
	diesel: boolean,
	turbos: { number }, -- whine scale per unit
	exhaustGain: number,
	highCut: number,
	open: boolean, -- no muffler: unfiltered
	intakeGain: number,
	itb: boolean,
	mechGain: number,
	bovKind: string,
	wastegateVented: boolean,
	popGain: number,
	hasHighCam: boolean,
	lowShelfDb: number,
	midDb: number,
}

export type Layer = { volume: number, speed: number }

export type Mix = {
	layers: { [string]: Layer },
	exhaustCutoff: number,
	exhaustOpen: boolean,
	exhaustGain: number,
	lowShelfDb: number,
	midDb: number,
}

local function num(v: any, default: number): number
	if type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge then
		return v
	end
	return default
end

local function clamp01(v: number): number
	return math.clamp(v, 0, 1)
end

local function regionRpm(key: string): number?
	local region = AudioBanks.REGIONS[key]
	return region and region.rpm
end

-- Static sound profile of a build. spec = BuildModel.derive(...); nil spec
-- (unknown build) gives nil.
function EngineAudioMix.profile(engine: any, spec: any): Profile?
	if not engine or not spec or not spec.sound then
		return nil
	end
	local id = engine.id
	local sound = spec.sound
	local prefix = id
	local family = sound.family
	if engine.sound and engine.sound.equalLengthFamily and family == engine.sound.equalLengthFamily then
		prefix = id .. ".EL"
	end
	local regions: { [string]: string } = {}
	local refRpm: { [string]: number } = {}
	local function add(layer: string, key: string)
		local rpm = regionRpm(key)
		if AudioBanks.REGIONS[key] then
			regions[layer] = key
			refRpm[layer] = rpm or 1
		end
	end
	add("idle", prefix .. ".idle")
	for _, band in { "low", "mid", "high" } do
		add("on_" .. band, prefix .. ".on_" .. band)
		add("off_" .. band, prefix .. ".off_" .. band)
		add("hc_" .. band, id .. ".HC.on_" .. band)
	end
	add("limiter", id .. ".limiter")
	add("intake", id .. ".intake")
	add("mech", id .. ".mech")
	add("crank", id .. ".crank")
	add("fan", "fan")
	add("boil", "boil")
	add("turbo1", "turbo_whistle")
	add("turbo2", "turbo_whistle")
	add("hiss", "spool_hiss")
	add("surge", "surge")
	add("wastegate", "wastegate")

	local points: { Point } = {}
	if regions.idle then
		table.insert(points, { rpm = refRpm.idle, on = "idle", off = nil, hc = nil })
	end
	for _, band in { "low", "mid", "high" } do
		local on = "on_" .. band
		if regions[on] then
			table.insert(points, {
				rpm = refRpm[on],
				on = on,
				off = if regions["off_" .. band] then "off_" .. band else nil,
				hc = if regions["hc_" .. band] then "hc_" .. band else nil,
			})
		end
	end
	table.sort(points, function(a: Point, b: Point): boolean
		return a.rpm < b.rpm
	end)

	local turbos = {}
	for i, whine in sound.turboWhines or {} do
		turbos[i] = WHINE[whine] or 0.7
	end
	local highCut = num(sound.mufflerHighCut, 16000)
	local exhaustLevel = num(sound.exhaustLevel, EngineAudioMix.EXHAUST_REFERENCE_DB)
	local exhaustLinear = 10 ^ ((exhaustLevel - EngineAudioMix.EXHAUST_REFERENCE_DB) / 20)
	-- Big pipes boom (low shelf); an open manifold is thin and raspy.
	-- Chambered resonators cut the drone band.
	local lowShelf = if sound.hasPiping then math.clamp((num(sound.pipeDiameter, 2.5) - 2.5) * 3, -3, 6) else -2
	local mid = if sound.resonator == "Chambered"
		then -4
		elseif sound.resonator == "Helmholtz" then -2.5
		elseif sound.resonator == "None" and sound.hasPiping then 2
		else 0
	return {
		engineId = id,
		points = points,
		regions = regions,
		refRpm = refRpm,
		idleRpm = num(engine.idleRpm, 800),
		redline = num(engine.redline, 7000),
		diesel = spec.isDiesel == true,
		turbos = turbos,
		exhaustGain = math.clamp(exhaustLinear * num(sound.exhaustGain, 1), 0, EngineAudioMix.MAX_EXHAUST_GAIN),
		highCut = highCut,
		open = not sound.hasMuffler,
		intakeGain = num(sound.intakeGain, 1) * 10 ^ (num(sound.intakeDb, 0) / 20) * 0.35,
		itb = sound.itb == true,
		mechGain = num(sound.mechGain, 1) * (1 + num(sound.valvetrainNoise, 0) * 2 + num(sound.gearWhine, 0)),
		bovKind = sound.bovKind or "None",
		wastegateVented = sound.wastegateVented == true,
		popGain = num(spec.popAudibility, 1)
			* (if not sound.hasMuffler then 1.6 else math.clamp(highCut / 4000, 0.3, 1.2)),
		hasHighCam = regions.hc_mid ~= nil,
		lowShelfDb = lowShelf,
		midDb = mid,
	}
end

function EngineAudioMix.newMix(): Mix
	local layers: { [string]: Layer } = {}
	for _, name in EngineAudioMix.LAYERS do
		layers[name] = { volume = 0, speed = 1 }
	end
	return {
		layers = layers,
		exhaustCutoff = 16000,
		exhaustOpen = true,
		exhaustGain = 1,
		lowShelfDb = 0,
		midDb = 0,
	}
end

-- Equal-power weights of the RPM loop points for rpm (written into out).
function EngineAudioMix.pointWeights(points: { Point }, rpm: number, out: { number }): { number }
	table.clear(out)
	local count = #points
	for i = 1, count do
		out[i] = 0
	end
	if count == 0 then
		return out
	end
	if rpm <= points[1].rpm then
		out[1] = 1
		return out
	end
	if rpm >= points[count].rpm then
		out[count] = 1
		return out
	end
	for i = 1, count - 1 do
		local a, b = points[i].rpm, points[i + 1].rpm
		if rpm >= a and rpm < b then
			local x = (rpm - a) / math.max(b - a, 1)
			out[i] = math.cos(x * math.pi / 2)
			out[i + 1] = math.sin(x * math.pi / 2)
			break
		end
	end
	return out
end

local function speedFor(rpm: number, ref: number?): number
	return math.clamp(rpm / math.max(ref or 1, 1), EngineAudioMix.MIN_SPEED, EngineAudioMix.MAX_SPEED)
end

local weights: { number } = {}

-- Fills mix from the telemetry. state.camHigh: the high-lift cam is active
-- (from the server's "Cam" events).
function EngineAudioMix.compute(profile: Profile, t: { [string]: any }, state: { camHigh: boolean }, mix: Mix): Mix
	local layers = mix.layers
	for _, layer in layers do
		layer.volume = 0
	end
	local rpm = math.max(0, num(t.rpm, 0))
	local throttle = clamp01(num(t.throttle, 0))
	local load = clamp01(num(t.loadFraction, 0) / 0.8)
	local running = t.running == true
	local cranking = t.cranking == true
	local redline = math.max(profile.redline, 1000)
	local rpmShare = clamp01(rpm / redline)
	local refs = profile.refRpm

	-- Combustion (exhaust) loops.
	if running then
		local limiter = if t.limiter == true then 1 else clamp01((num(t.cutFraction, 0) - 0.15) / 0.35)
		if not profile.regions.limiter then
			limiter = 0
		end
		local level = (0.6 + 0.4 * rpmShare) * (1 - 0.75 * limiter)
		local on = math.sin(load * math.pi / 2)
		local off = math.cos(load * math.pi / 2)
		local useHc = state.camHigh and profile.hasHighCam
		EngineAudioMix.pointWeights(profile.points, rpm, weights)
		for i, point in profile.points do
			-- Every loop tracks the RPM, so one fading in is already at pitch.
			layers[point.on].speed = speedFor(rpm, refs[point.on])
			local offName, hcName = point.off, point.hc
			if offName then
				layers[offName].speed = speedFor(rpm, refs[offName])
			end
			if hcName then
				layers[hcName].speed = speedFor(rpm, refs[hcName])
			end
			local w = weights[i]
			if w > 0 then
				if point.off == nil then
					local layer = layers[point.on]
					layer.volume = w * IDLE_GAIN * level
					layer.speed = speedFor(rpm, refs[point.on])
				else
					local onName = if useHc and point.hc then point.hc else point.on
					local onLayer = layers[onName]
					onLayer.volume = w * on * level
					onLayer.speed = speedFor(rpm, refs[onName])
					local offLayer = layers[point.off]
					offLayer.volume = w * off * OFF_GAIN * level
					offLayer.speed = speedFor(rpm, refs[point.off])
				end
			end
		end
		if limiter > 0 then
			local layer = layers.limiter
			layer.volume = limiter * 0.95
			layer.speed = speedFor(rpm, refs.limiter)
		end
		-- Induction: throttle opening and airflow.
		local intake = layers.intake
		intake.volume = profile.intakeGain
			* (0.12 + 0.88 * throttle)
			* (0.3 + 0.7 * rpmShare)
			* (if profile.itb then 1.6 else 1)
			* (if #profile.turbos > 0 then 0.55 else 1)
		intake.speed = speedFor(rpm, refs.intake)
	end

	-- Mechanical noise whenever the engine turns.
	if rpm > 30 then
		local mech = layers.mech
		mech.volume = math.min(1.2, 0.18 * profile.mechGain * (0.3 + 0.9 * rpmShare)) * clamp01(rpm / 300)
		mech.speed = speedFor(rpm, refs.mech)
	end
	if cranking then
		local crank = layers.crank
		crank.volume = 0.85
		crank.speed = math.clamp(if rpm > 30 then rpm / (refs.crank or 220) else 1, 0.6, 1.5)
	end

	-- Turbocharger(s): whine rises with shaft speed and with load.
	local turbos = t.turbos
	if type(turbos) == "table" and #profile.turbos > 0 then
		local fastest = 0
		for i = 1, math.min(2, #profile.turbos) do
			local s = clamp01(num(turbos[i], 0))
			fastest = math.max(fastest, s)
			local layer = layers["turbo" .. i]
			layer.volume = profile.turbos[i] * s * s * (0.3 + 0.7 * load) * 0.8
			layer.speed = 0.35 + 1.15 * s
		end
		local hiss = layers.hiss
		hiss.volume = fastest * (0.15 + 0.85 * throttle) * 0.35
		hiss.speed = 0.7 + 0.6 * fastest
		local surge = layers.surge
		surge.volume = clamp01(num(t.surge, 0) * 1.4) * 0.9
		surge.speed = 0.85 + 0.3 * fastest
		local boost = math.max(0, num(t.map, 101.325) - 101.325)
		local gate = layers.wastegate
		gate.volume = clamp01(num(t.wastegate, 0))
			* clamp01(boost / 80)
			* (if profile.wastegateVented then 0.9 else 0.18)
		gate.speed = 0.8 + 0.4 * clamp01(num(t.wastegate, 0))
	end

	-- Cooling: radiator fan and boiling coolant.
	local fan = layers.fan
	fan.volume = clamp01(num(t.fan, 0)) * 0.3
	fan.speed = 0.8 + 0.2 * clamp01(num(t.fan, 0))
	local boil = layers.boil
	boil.volume = clamp01((num(t.coolant, 80) - 110) / 15) * 0.5
	boil.speed = 1

	-- Exhaust bus: muffler low-pass opens up with flow; no muffler = open.
	mix.exhaustOpen = profile.open or profile.highCut >= 15000
	mix.exhaustCutoff = math.clamp(profile.highCut * (1 + 0.5 * load + 0.3 * rpmShare), 300, 20000)
	mix.exhaustGain = profile.exhaustGain
	mix.lowShelfDb = profile.lowShelfDb
	mix.midDb = profile.midDb
	return mix
end

-- One-shot for a discrete engine event: region key and volume (nil = no
-- sound). random: () -> number in [0, 1).
function EngineAudioMix.eventSound(
	profile: Profile,
	event: { [string]: any },
	random: () -> number
): (string?, number, string)
	local kind = event.t
	local i = math.clamp(num(event.i, 0.6), 0, 1.5)
	if kind == "Pop" then
		return "pop_" .. (1 + math.floor(random() * 4)), math.min(1.2, i * profile.popGain * 0.8), "exhaust"
	elseif kind == "Bang" then
		return "bang_" .. (1 + math.floor(random() * 2)), math.min(1.4, (0.6 + 0.6 * i) * profile.popGain), "exhaust"
	elseif kind == "Bov" then
		local bov = event.kind or profile.bovKind
		if bov == "None" or bov == nil then
			return nil, 0, "bov" -- no valve: the compressor surges instead
		end
		local key = "bov_" .. tostring(bov)
		if not AudioBanks.REGIONS[key] then
			key = "bov_Vented"
		end
		return key, math.clamp(0.35 + 0.5 * i, 0, 1.2), "bov"
	elseif kind == "Knock" then
		return "knock", math.clamp(0.3 + i, 0, 1), "block"
	elseif kind == "Failure" then
		return "failure", 1.1, "block"
	elseif kind == "Crank" then
		return "solenoid", 0.7, "block"
	elseif kind == "Glow" then
		return "relay", 0.5, "block"
	elseif kind == "Stop" or kind == "Stall" then
		return "shutdown", 0.6, "block"
	elseif kind == "Cam" then
		return "cam_switch", 0.35, "block"
	end
	return nil, 0, "block"
end

-- Every region a profile refers to exists in the banks.
function EngineAudioMix.missingRegions(profile: Profile): { string }
	local missing = {}
	for layer, key in profile.regions do
		if not AudioBanks.REGIONS[key] then
			table.insert(missing, layer .. "=" .. key)
		end
	end
	return missing
end

return EngineAudioMix
