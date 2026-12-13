--!nocheck
-- Audio: the generated sound banks (regions, loops, packs on disk), the
-- pure engine mix (cross-fades, load, limiter, cam switch, muffler, turbo,
-- events), the controller helpers (volume sliders, tool sounds, missing
-- uploads) and the audio graph built around a real station.

local fs = require("@lune/fs")
local roblox = require("@lune/roblox")
local Vector3 = roblox.Vector3
local CFrame = roblox.CFrame
local Instance = roblox.Instance
local T = require("../TestLib")
local F = require("../Fixtures")
local expect = T.expect
local Harness = F.Harness

local req = Harness.newRequire(F.game)
local function client(path: string): any
	return req(Harness.find(F.game, "StarterPlayer/StarterPlayerScripts/Client/" .. path))
end
local function shared(path: string): any
	return req(Harness.find(F.game, "ReplicatedStorage/Shared/" .. path))
end

local EngineAudioMix = client("Audio/EngineAudioMix")
local EngineAudio = client("Audio/EngineAudio")
local AudioController = client("Audio/AudioController")
local AudioGraph = client("Audio/AudioGraph")
local ClientState = client("Core/ClientState")
local StationController = client("Controllers/StationController")
local AudioBanks = shared("Audio/AudioBanks")
local AudioAssetIds = shared("Audio/AudioAssetIds")
local BuildModel = shared("Engine/BuildModel")
local EngineDefinitions = shared("Data/EngineDefinitions")

local function profileFor(engineId: string, overrides: { [string]: any }?): any
	local engine = EngineDefinitions.byId[engineId]
	local spec = BuildModel.derive(engineId, F.installed(engineId, overrides))
	return EngineAudioMix.profile(engine, spec), spec
end

local function db(ratio: number): number
	return 20 * math.log10(ratio)
end

local function telemetry(fields: { [string]: any }): { [string]: any }
	local t = { rpm = 0, throttle = 0, loadFraction = 0, running = false, cranking = false, coolant = 85, fan = 0 }
	for k, v in fields do
		t[k] = v
	end
	return t
end

local function combustionVolume(mix: any): number
	local sum = 0
	for _, name in
		{ "idle", "on_low", "on_mid", "on_high", "off_low", "off_mid", "off_high", "hc_low", "hc_mid", "hc_high" }
	do
		sum += mix.layers[name].volume ^ 2
	end
	return math.sqrt(sum)
end

local function seq(values: { number }): () -> number
	local i = 0
	return function()
		i = i % #values + 1
		return values[i]
	end
end

T.suite("audio")

------------------------------------------------------------------------------
-- Banks
------------------------------------------------------------------------------

T.it("bank regions lie inside their packs and loops are inside their regions", function()
	local count = 0
	for key, region in AudioBanks.REGIONS do
		count += 1
		local pack = AudioBanks.PACKS[region.pack]
		expect.truthy(pack, key .. " pack")
		expect.truthy(region.start >= 0 and region.stop <= pack.length + 1e-6, key .. " inside pack")
		expect.greater(region.stop - region.start, 0.02, key .. " has length")
		if region.loop then
			expect.truthy(region.loopStart and region.loopEnd, key .. " loop points")
			expect.truthy(
				region.loopStart >= region.start and region.loopEnd <= region.stop,
				key .. " loop inside region"
			)
			expect.greater(region.loopEnd - region.loopStart, 0.05, key .. " loop length")
		end
	end
	expect.greater(count, 200, "regions generated")
	for name, pack in AudioBanks.PACKS do
		expect.truthy(fs.isFile(pack.file), name .. " file exists: " .. pack.file)
		local bytes = fs.readFile(pack.file)
		expect.equal(bytes:sub(1, 4), "OggS", name .. " is an Ogg stream")
		expect.less(#bytes, 20 * 1024 * 1024, name .. " within upload size")
	end
end)

T.it("never ships guessed asset ids", function()
	for pack in AudioBanks.PACKS do
		local id = AudioAssetIds[pack]
		expect.truthy(id == "" or (type(id) == "string" and id:match("^%d+$")), pack .. " id is empty or numeric")
	end
	local missing = AudioController.missingPacks({ engines_gasoline = "", engines_diesel = 0, effects = "abc" })
	expect.equal(#missing, 3, "empty, zero and non-numeric ids are missing")
	missing = AudioController.missingPacks({ engines_gasoline = "1234567", engines_diesel = 7654321, effects = "" })
	expect.equal(#missing, 1, "numeric ids count as uploaded")
	expect.equal(missing[1], "effects", "the missing pack is named")
	expect.equal(
		AudioGraph.assetFor("engines_diesel"),
		if AudioAssetIds.engines_diesel == "" then nil else "rbxassetid://" .. AudioAssetIds.engines_diesel,
		"asset id format"
	)
end)

------------------------------------------------------------------------------
-- Profiles
------------------------------------------------------------------------------

T.it("every engine has a complete and distinct sound profile", function()
	local signatures = {}
	for _, engine in EngineDefinitions.list do
		local profile = profileFor(engine.id)
		expect.truthy(profile, engine.id .. " profile")
		expect.equal(#EngineAudioMix.missingRegions(profile), 0, engine.id .. " regions exist")
		for _, layer in
			{
				"idle",
				"on_low",
				"on_mid",
				"on_high",
				"off_low",
				"off_mid",
				"off_high",
				"limiter",
				"intake",
				"mech",
				"crank",
			}
		do
			local key = profile.regions[layer]
			expect.truthy(key, engine.id .. " has " .. layer)
			expect.equal(
				key:sub(1, #engine.id + 1),
				engine.id .. ".",
				engine.id .. " " .. layer .. " is its own recording"
			)
		end
		expect.equal(#profile.points, 4, engine.id .. " idle + three RPM points")
		for i = 2, #profile.points do
			expect.greater(profile.points[i].rpm, profile.points[i - 1].rpm, engine.id .. " points ascend")
		end
		expect.near(profile.points[1].rpm, engine.idleRpm, 1, engine.id .. " idle loop at idle")
		expect.less(profile.points[4].rpm, engine.redline + 1, engine.id .. " top loop below redline")
		local signature = string.format("%d/%d/%d", profile.points[2].rpm, profile.points[3].rpm, profile.points[4].rpm)
		signatures[engine.id] = signature
	end
	expect.equal(#EngineDefinitions.list, 17, "seventeen engines")
	-- Turbo whine only where there is a turbo; diesel flag from the spec.
	expect.equal(#profileFor("i4_na_20").turbos, 0, "NA has no turbo")
	expect.equal(#profileFor("v6_tt_35").turbos, 2, "twin turbo")
	expect.truthy(profileFor("d6_30").diesel, "diesel")
	expect.falsy(profileFor("v12_shogun").diesel, "petrol")
end)

T.it("an equal-length boxer header switches to the even-firing recordings", function()
	local unequal = profileFor("b4_25")
	expect.equal(unequal.regions.on_mid, "b4_25.on_mid", "stock boxer: unequal-length rumble")
	local profile, spec = profileFor("b4_25", { ExhaustManifold = "exman_turbo_tubular" })
	expect.truthy(spec.equalLength, "header is equal length")
	expect.equal(profile.regions.on_mid, "b4_25.EL.on_mid", "equal length loops")
	expect.equal(profile.regions.idle, "b4_25.EL.idle", "equal length idle")
	expect.equal(#EngineAudioMix.missingRegions(profile), 0, "EL regions exist")
end)

------------------------------------------------------------------------------
-- Muffler and exhaust
------------------------------------------------------------------------------

T.it("the muffler changes level and tone, and removing it is much louder", function()
	local touring = profileFor("i4_na_20", { Muffler = "muffler_touring" })
	local stock = profileFor("i4_na_20", { Muffler = "muffler_stock" })
	local perf = profileFor("i4_na_20", { Muffler = "muffler_perf" })
	local straight = profileFor("i4_na_20", { Muffler = "muffler_straight" })
	local delete = profileFor("i4_na_20", { Muffler = "muffler_delete" })
	local none = profileFor("i4_na_20", { Muffler = false })
	expect.less(touring.exhaustGain, stock.exhaustGain, "touring quieter than stock")
	expect.less(stock.exhaustGain, perf.exhaustGain, "performance louder")
	expect.less(perf.exhaustGain, straight.exhaustGain, "straight-through louder")
	expect.greater(db(delete.exhaustGain / stock.exhaustGain), 10, "delete at least 10 dB louder than stock")
	expect.near(none.exhaustGain, delete.exhaustGain, 1e-6, "no muffler = delete")

	local t = telemetry({ rpm = 5000, throttle = 1, loadFraction = 0.8, running = true })
	local mix = EngineAudioMix.newMix()
	EngineAudioMix.compute(stock, t, { camHigh = false }, mix)
	expect.falsy(mix.exhaustOpen, "stock muffler filters")
	local stockCut = mix.exhaustCutoff
	expect.less(stockCut, 4000, "stock muffler is dark")
	EngineAudioMix.compute(touring, t, { camHigh = false }, mix)
	expect.less(mix.exhaustCutoff, stockCut, "touring darker than stock")
	EngineAudioMix.compute(straight, t, { camHigh = false }, mix)
	expect.greater(mix.exhaustCutoff, stockCut, "straight-through brighter")
	EngineAudioMix.compute(delete, t, { camHigh = false }, mix)
	expect.truthy(mix.exhaustOpen, "no muffler: unfiltered")
	expect.near(mix.exhaustGain, delete.exhaustGain, 1e-9, "bus gain from the build")
	-- Pops and bangs escape louder without a muffler.
	expect.greater(delete.popGain, stock.popGain, "open pops are louder")
end)

T.it("the cutoff opens with flow and load", function()
	local stock = profileFor("i4_na_20")
	local mix = EngineAudioMix.newMix()
	EngineAudioMix.compute(
		stock,
		telemetry({ rpm = 900, loadFraction = 0.1, running = true }),
		{ camHigh = false },
		mix
	)
	local idleCut = mix.exhaustCutoff
	EngineAudioMix.compute(
		stock,
		telemetry({ rpm = 6500, throttle = 1, loadFraction = 0.9, running = true }),
		{ camHigh = false },
		mix
	)
	expect.greater(mix.exhaustCutoff, idleCut * 1.4, "more flow: brighter")
end)

------------------------------------------------------------------------------
-- Cross-fades
------------------------------------------------------------------------------

T.it("RPM cross-fades keep constant power and follow the engine speed", function()
	local profile = profileFor("i6_na_30")
	local weights = {}
	local last = 0
	for rpm = 0, 9000, 37 do
		EngineAudioMix.pointWeights(profile.points, rpm, weights)
		local power = 0
		for _, w in weights do
			expect.truthy(w >= 0 and w <= 1, "weight range")
			power += w * w
		end
		expect.near(power, 1, 1e-9, "equal power at " .. rpm)
		-- Weighted position moves forward as RPM rises.
		local position = 0
		for i, w in weights do
			position += i * w * w
		end
		expect.truthy(position >= last - 1e-9, "monotonic at " .. rpm)
		last = position
	end
	-- Playback speed tracks RPM relative to each loop's recording RPM.
	local mix = EngineAudioMix.newMix()
	local midRpm = profile.points[3].rpm
	EngineAudioMix.compute(
		profile,
		telemetry({ rpm = midRpm, throttle = 1, loadFraction = 0.8, running = true }),
		{ camHigh = false },
		mix
	)
	expect.near(mix.layers.on_mid.speed, 1, 1e-6, "loop plays at its own RPM")
	expect.near(mix.layers.on_mid.volume, (0.6 + 0.4 * midRpm / profile.redline), 1e-6, "full weight at its point")
	local previous = 0
	for rpm = profile.points[2].rpm, profile.points[4].rpm, 250 do
		EngineAudioMix.compute(
			profile,
			telemetry({ rpm = rpm, throttle = 1, loadFraction = 0.8, running = true }),
			{ camHigh = false },
			mix
		)
		local speed = mix.layers.on_mid.speed
		expect.greater(speed, previous, "speed rises with RPM")
		previous = speed
	end
end)

T.it("load moves the mix between full-load and overrun loops", function()
	local profile = profileFor("v10_na_52")
	local rpm = profile.points[3].rpm
	local mix = EngineAudioMix.newMix()
	EngineAudioMix.compute(
		profile,
		telemetry({ rpm = rpm, throttle = 1, loadFraction = 0.8, running = true }),
		{ camHigh = false },
		mix
	)
	expect.greater(mix.layers.on_mid.volume, 0.5, "on throttle: full-load loop")
	expect.less(mix.layers.off_mid.volume, 1e-6, "on throttle: no overrun")
	local onIntake = mix.layers.intake.volume
	EngineAudioMix.compute(
		profile,
		telemetry({ rpm = rpm, throttle = 0, loadFraction = 0, running = true }),
		{ camHigh = false },
		mix
	)
	expect.less(mix.layers.on_mid.volume, 1e-6, "lifting off: no full-load loop")
	expect.greater(mix.layers.off_mid.volume, 0.2, "lifting off: overrun loop")
	expect.less(mix.layers.intake.volume, onIntake * 0.3, "intake roar follows the throttle")
	EngineAudioMix.compute(
		profile,
		telemetry({ rpm = rpm, throttle = 0.5, loadFraction = 0.4, running = true }),
		{ camHigh = false },
		mix
	)
	local on, off = mix.layers.on_mid.volume, mix.layers.off_mid.volume / 0.42
	expect.near(on * on + off * off, (0.6 + 0.4 * rpm / profile.redline) ^ 2, 1e-6, "load cross-fade is equal power")
end)

T.it("the rev limiter cross-fades to the cut loop", function()
	local profile = profileFor("i4_na_20")
	local mix = EngineAudioMix.newMix()
	local rpm = EngineDefinitions.byId.i4_na_20.redline
	EngineAudioMix.compute(
		profile,
		telemetry({ rpm = rpm, throttle = 1, loadFraction = 0.8, running = true }),
		{ camHigh = false },
		mix
	)
	local free = combustionVolume(mix)
	expect.equal(mix.layers.limiter.volume, 0, "no limiter loop below the cut")
	EngineAudioMix.compute(
		profile,
		telemetry({ rpm = rpm, throttle = 1, loadFraction = 0.8, running = true, limiter = true }),
		{ camHigh = false },
		mix
	)
	expect.greater(mix.layers.limiter.volume, 0.9, "limiter loop")
	expect.less(combustionVolume(mix), free * 0.3, "steady loops duck under the limiter")
	-- Partial cut (launch control / traction): partial cross-fade.
	EngineAudioMix.compute(
		profile,
		telemetry({ rpm = rpm, throttle = 1, loadFraction = 0.8, running = true, cutFraction = 0.3 }),
		{ camHigh = false },
		mix
	)
	expect.truthy(mix.layers.limiter.volume > 0 and mix.layers.limiter.volume < 0.9, "partial cut")
end)

T.it("the high-rev engine switches to its high-lift cam recordings", function()
	local profile = profileFor("i4_hr_20")
	expect.truthy(profile.hasHighCam, "has a cam switch")
	expect.falsy(profileFor("i4_na_20").hasHighCam, "the plain engine has none")
	local mix = EngineAudioMix.newMix()
	local t = telemetry({ rpm = profile.points[3].rpm, throttle = 1, loadFraction = 0.8, running = true })
	EngineAudioMix.compute(profile, t, { camHigh = false }, mix)
	expect.greater(mix.layers.on_mid.volume, 0.5, "low cam")
	expect.equal(mix.layers.hc_mid.volume, 0, "high cam silent")
	EngineAudioMix.compute(profile, t, { camHigh = true }, mix)
	expect.equal(mix.layers.on_mid.volume, 0, "low cam silent")
	expect.greater(mix.layers.hc_mid.volume, 0.5, "high cam loop")
	expect.near(mix.layers.hc_mid.speed, t.rpm / profile.refRpm.hc_mid, 1e-6, "high cam speed")
	-- Engines without the recordings ignore the flag.
	local plain = profileFor("i4_na_20")
	EngineAudioMix.compute(plain, t, { camHigh = true }, mix)
	expect.greater(mix.layers.on_mid.volume, 0.1, "no switch without the cam")
end)

------------------------------------------------------------------------------
-- Starting, stopping, turbo
------------------------------------------------------------------------------

T.it("a stopped engine is silent; cranking plays the starter only", function()
	local profile = profileFor("d6_30")
	local mix = EngineAudioMix.newMix()
	EngineAudioMix.compute(profile, telemetry({ turbos = { 0 } }), { camHigh = false }, mix)
	for name, layer in mix.layers do
		expect.equal(layer.volume, 0, name .. " silent when stopped")
	end
	EngineAudioMix.compute(profile, telemetry({ rpm = 200, cranking = true }), { camHigh = false }, mix)
	expect.greater(mix.layers.crank.volume, 0.5, "starter")
	expect.greater(mix.layers.mech.volume, 0, "the engine turns over")
	expect.equal(combustionVolume(mix), 0, "no combustion while cranking")
	expect.equal(mix.layers.intake.volume, 0, "no induction roar while cranking")
end)

T.it("turbo layers follow the real shaft speed and exist only with a turbo", function()
	local na = profileFor("i4_na_20")
	local mix = EngineAudioMix.newMix()
	EngineAudioMix.compute(
		na,
		telemetry({ rpm = 5000, throttle = 1, loadFraction = 0.8, running = true, turbos = { 0.9 }, map = 200 }),
		{ camHigh = false },
		mix
	)
	for _, name in { "turbo1", "turbo2", "hiss", "surge", "wastegate" } do
		expect.equal(mix.layers[name].volume, 0, "NA: no " .. name)
	end
	local turbo = profileFor("i4_t_20")
	local lastVolume, lastSpeed = -1, 0
	for _, speed in { 0.1, 0.3, 0.5, 0.7, 0.9 } do
		EngineAudioMix.compute(
			turbo,
			telemetry({
				rpm = 5000,
				throttle = 1,
				loadFraction = 0.8,
				running = true,
				turbos = { speed },
				map = 101.325 + 100 * speed,
			}),
			{ camHigh = false },
			mix
		)
		expect.greater(mix.layers.turbo1.volume, lastVolume, "whine rises with shaft speed")
		expect.greater(mix.layers.turbo1.speed, lastSpeed, "whine pitch rises with shaft speed")
		lastVolume, lastSpeed = mix.layers.turbo1.volume, mix.layers.turbo1.speed
	end
	expect.equal(mix.layers.turbo2.volume, 0, "single turbo")
	-- Twin turbo: both units.
	local twin = profileFor("v6_tt_35")
	EngineAudioMix.compute(
		twin,
		telemetry({ rpm = 5000, throttle = 1, loadFraction = 0.8, running = true, turbos = { 0.7, 0.6 } }),
		{ camHigh = false },
		mix
	)
	expect.truthy(mix.layers.turbo1.volume > 0 and mix.layers.turbo2.volume > 0, "two whines")
	-- Wastegate: vented gates roar, internal ones barely hiss.
	local internal = profileFor("i4_t_20", { Wastegate = "wg_stock" })
	local vented = profileFor("i4_t_20", { Wastegate = "wg_ext_screamer" })
	expect.truthy(vented.wastegateVented and not internal.wastegateVented, "screamer pipe vents")
	local t = telemetry({
		rpm = 6000,
		throttle = 1,
		loadFraction = 0.9,
		running = true,
		turbos = { 0.9 },
		wastegate = 0.8,
		map = 101.325 + 120,
	})
	EngineAudioMix.compute(internal, t, { camHigh = false }, mix)
	local quiet = mix.layers.wastegate.volume
	EngineAudioMix.compute(vented, t, { camHigh = false }, mix)
	expect.greater(mix.layers.wastegate.volume, quiet * 3, "vented wastegate is loud")
	-- Compressor surge (no blow-off valve) is audible.
	t.surge = 0.6
	EngineAudioMix.compute(internal, t, { camHigh = false }, mix)
	expect.greater(mix.layers.surge.volume, 0.5, "surge flutter")
end)

------------------------------------------------------------------------------
-- Events
------------------------------------------------------------------------------

T.it("events map to existing one-shots on the right emitter", function()
	local profile = profileFor("i4_t_20", { BlowOff = "bov_vented" })
	local random = seq({ 0.1, 0.6, 0.9, 0.3 })
	for _, kind in { "Pop", "Bang", "Bov", "Knock", "Failure", "Crank", "Glow", "Stop", "Stall", "Cam" } do
		local region, volume, bus = EngineAudioMix.eventSound(profile, { t = kind, i = 0.8 }, random)
		expect.truthy(region and AudioBanks.REGIONS[region], kind .. " region exists")
		expect.truthy(volume > 0 and volume <= 1.5, kind .. " volume")
		expect.truthy(bus == "exhaust" or bus == "block" or bus == "bov", kind .. " bus")
	end
	expect.equal(
		select(1, EngineAudioMix.eventSound(profile, { t = "Bov", i = 1 }, random)),
		"bov_Vented",
		"valve kind from the build"
	)
	for kind, region in { Recirculating = "bov_Recirculating", Hybrid = "bov_Hybrid", Race = "bov_Race" } do
		expect.equal(
			select(1, EngineAudioMix.eventSound(profile, { t = "Bov", kind = kind, i = 1 }, random)),
			region,
			kind
		)
	end
	local none = profileFor("i4_t_20", { BlowOff = "bov_none" })
	expect.equal(none.bovKind, "None", "no valve fitted")
	expect.equal(
		select(1, EngineAudioMix.eventSound(none, { t = "Bov", i = 1 }, random)),
		nil,
		"no valve: no blow-off sound"
	)
	local _, popBus = nil, select(3, EngineAudioMix.eventSound(profile, { t = "Pop", i = 1 }, random))
	expect.equal(popBus, "exhaust", "pops at the tail pipe")
	expect.equal(
		select(1, EngineAudioMix.eventSound(profile, { t = "Unknown" }, random)),
		nil,
		"unknown events are silent"
	)
end)

T.it("every volume stays finite and bounded for hostile telemetry", function()
	local bad = { 0 / 0, math.huge, -math.huge, -5, 1e9 }
	local mix = EngineAudioMix.newMix()
	-- Small deterministic generator (Lune has no Random).
	local seed = 7
	local rng = {}
	function rng:NextNumber(): number
		seed = (seed * 1103515245 + 12345) % 2147483648
		return seed / 2147483648
	end
	function rng:NextInteger(lo: number, hi: number): number
		return lo + math.floor(self:NextNumber() * (hi - lo + 1))
	end
	for _, engine in EngineDefinitions.list do
		local profile = profileFor(engine.id)
		for _ = 1, 25 do
			local function pick(lo: number, hi: number): number
				if rng:NextNumber() < 0.25 then
					return bad[rng:NextInteger(1, #bad)]
				end
				return lo + (hi - lo) * rng:NextNumber()
			end
			local t = {
				rpm = pick(0, 12000),
				throttle = pick(0, 1),
				loadFraction = pick(0, 1.6),
				running = rng:NextNumber() < 0.8,
				cranking = rng:NextNumber() < 0.1,
				limiter = rng:NextNumber() < 0.2,
				cutFraction = pick(0, 1),
				turbos = { pick(0, 1.3), pick(0, 1.3) },
				surge = pick(0, 1),
				wastegate = pick(0, 1),
				map = pick(0, 400),
				fan = pick(0, 1),
				coolant = pick(-20, 160),
			}
			EngineAudioMix.compute(profile, t, { camHigh = rng:NextNumber() < 0.5 }, mix)
			for name, layer in mix.layers do
				expect.finite(layer.volume, engine.id .. " " .. name .. " volume")
				expect.between(layer.volume, 0, 1.25, engine.id .. " " .. name .. " volume range")
				expect.between(layer.speed, 0.25, 3, engine.id .. " " .. name .. " speed range")
			end
			expect.between(mix.exhaustCutoff, 300, 20000, "cutoff range")
			expect.between(mix.exhaustGain, 0, EngineAudioMix.MAX_EXHAUST_GAIN, "bus gain range")
		end
	end
end)

------------------------------------------------------------------------------
-- Controller helpers
------------------------------------------------------------------------------

T.it("volume sliders are sanitised and perceptually scaled", function()
	local v = AudioController.volumes({ volumes = { master = 0 / 0, engine = 2, exhaust = -1, turbo = 0.5 } })
	expect.equal(v.master, 0.8, "NaN master falls back")
	expect.equal(v.engine, 1, "clamped high")
	expect.equal(v.exhaust, 0, "clamped low")
	expect.equal(v.turbo, 0.5, "kept")
	expect.equal(v.mechanical, 1, "missing = full")
	expect.equal(v.ui, 1, "missing = full")
	expect.equal(#AudioController.VOLUME_KEYS, 6, "six sliders")
	local defaults = AudioController.volumes(nil)
	for _, key in AudioController.VOLUME_KEYS do
		expect.truthy(defaults[key], key .. " default")
	end
	expect.equal(AudioController.sliderGain(0), 0, "silent at zero")
	expect.equal(AudioController.sliderGain(1), 1, "unity at full")
	expect.near(AudioController.sliderGain(0.5), 0.25, 1e-9, "squared curve")
end)

T.it("install animation beats map to tool sounds", function()
	local random = seq({ 0.2, 0.7 })
	for _, kind in { "lift", "place", "ratchet", "torque", "loosen", "seat", "remove" } do
		local region, volume, speed = AudioController.toolSound(kind, random)
		expect.truthy(region and AudioBanks.REGIONS[region], kind .. " has a sound")
		expect.truthy(volume > 0 and volume <= 1, kind .. " volume")
		expect.between(speed, 0.7, 1.1, kind .. " speed")
	end
	expect.equal(select(1, AudioController.toolSound("flash", random)), nil, "flash is a UI cue, not a tool")
	for _, key in { "ui_click", "ui_hover", "ui_toggle", "ui_purchase", "ui_error", "ui_success", "ui_notify" } do
		expect.truthy(AudioBanks.REGIONS[key], key .. " exists")
	end
end)

------------------------------------------------------------------------------
-- Graph around a real station
------------------------------------------------------------------------------

T.it("builds the audio graph for a station and drives it from telemetry", function()
	local NOW = 1_800_000_000
	local ME, OTHER = 1001, 2002
	local workspace = F.game:GetService("Workspace")
	local container = Instance.new("Folder")
	container.Name = "AudioTest"
	container.Parent = workspace
	local camera = Instance.new("Camera")
	camera.Parent = workspace
	local state = ClientState.new(ME, function()
		return NOW
	end)
	local stations = StationController.new({
		state = state,
		parent = container,
		serverNow = function()
			return NOW
		end,
		input = function()
			return { throttle = 0 }
		end,
	})
	stations:bind()
	local warnings = {}
	local audio = AudioController.new({
		stations = stations,
		state = state,
		camera = camera,
		parent = container,
		random = seq({ 0.25, 0.75, 0.5 }),
		warn = function(message: string)
			table.insert(warnings, message)
		end,
	})
	-- Pretend the packs are uploaded for this test only.
	local saved = table.clone(AudioAssetIds)
	AudioAssetIds.engines_gasoline = "1000001"
	AudioAssetIds.engines_diesel = "1000002"
	AudioAssetIds.effects = "1000003"
	local ok, err = pcall(function()
		audio:bind()
		expect.equal(
			#warnings,
			if #AudioController.missingPacks(saved) > 0 then 1 else 0,
			"missing uploads reported once"
		)
		expect.truthy(container:FindFirstChild("Audio"), "audio folder")
		expect.truthy(camera:FindFirstChildOfClass("AudioListener"), "listener on the camera")

		local installed = F.installed("i4_t_20", { Muffler = "muffler_delete", BlowOff = "bov_vented" })
		state:applyStation({
			kind = "all",
			stations = {
				{
					userId = OTHER,
					bay = 2,
					build = {
						private = false,
						id = "b",
						name = "T",
						engineId = "i4_t_20",
						installed = installed,
						paint = {},
					},
				},
			},
		})
		local station = stations:station(OTHER)
		expect.truthy(station, "station")
		local engineAudio = audio.engines[OTHER]
		expect.truthy(engineAudio, "engine audio follows the station")
		expect.truthy(engineAudio.profile, "profile built")
		expect.equal(
			engineAudio.layers.on_mid.player:GetAttribute("Region"),
			"i4_t_20.on_mid",
			"layer pointed at its loop"
		)
		local region = AudioBanks.REGIONS["i4_t_20.on_mid"]
		local player = engineAudio.layers.on_mid.player
		expect.equal(player.Asset, "rbxassetid://1000001", "gasoline pack asset")
		expect.near(player.LoopRegion.Min, region.loopStart, 1e-4, "loop region start")
		expect.near(player.LoopRegion.Max, region.loopEnd, 1e-4, "loop region end")
		expect.truthy(player.Looping, "looping")

		-- Running at the mid point, full load, listener next to the engine.
		camera.CFrame = CFrame.new(station.view.mount.Position + Vector3.new(0, 4, 12))
		local profile = engineAudio.profile
		local t = telemetry({
			rpm = profile.points[3].rpm,
			throttle = 1,
			loadFraction = 0.8,
			running = true,
			turbos = { 0.8 },
			map = 180,
		})
		local gains = { engine = 1, exhaust = 1, turbo = 1, mechanical = 1 }
		for _ = 1, 30 do
			engineAudio:step(1 / 60, t, gains, true)
		end
		expect.truthy(engineAudio.layers.on_mid.playing, "mid loop playing")
		expect.near(player.Volume, (0.6 + 0.4 * t.rpm / profile.redline), 0.02, "volume reached its target")
		expect.near(player.PlaybackSpeed, 1, 0.01, "plays at recording speed")
		expect.falsy(engineAudio.layers.idle.playing, "idle loop stopped")
		expect.truthy(engineAudio.layers.turbo1.playing, "turbo whine playing")
		local filter = engineAudio.filter
		expect.truthy(filter, "muffler filter exists")
		expect.truthy(filter.Bypass, "deleted muffler bypasses the filter")
		expect.near(engineAudio.faders.exhaust.Volume, profile.exhaustGain, 1e-4, "exhaust bus gain")
		expect.near(engineAudio.faders.turbo.Volume, 1, 1e-6, "turbo bus at unity")

		-- Sliders reach the buses.
		engineAudio:step(1 / 60, t, { engine = 0.5, exhaust = 0.5, turbo = 0, mechanical = 1 }, true)
		expect.near(engineAudio.faders.exhaust.Volume, profile.exhaustGain * 0.25, 1e-4, "engine x exhaust sliders")
		expect.equal(engineAudio.faders.turbo.Volume, 0, "turbo slider")
		expect.near(engineAudio.faders.intake.Volume, 0.5, 1e-6, "intake follows the engine slider")

		-- Events play one-shots from the pools.
		engineAudio:onEvent({ t = "Bov", i = 1 })
		expect.equal(engineAudio.pools.bov[1]:GetAttribute("Region"), "bov_Vented", "blow-off one-shot")
		expect.equal(engineAudio.pools.bov[1].Asset, "rbxassetid://1000003", "effects pack asset")
		engineAudio:onEvent({ t = "Cam", high = true })
		expect.truthy(engineAudio.camHigh, "cam state from events")
		engineAudio:onEvent({ t = "Stop" })
		expect.falsy(engineAudio.camHigh, "cam state reset on stop")

		-- Engine stops: layers fade and stop.
		local stopped = telemetry({ rpm = 0 })
		for _ = 1, 60 do
			engineAudio:step(1 / 60, stopped, gains, true)
		end
		for name, layer in engineAudio.layers do
			expect.falsy(layer.playing, name .. " stopped")
		end

		-- Rebuilt with the stock muffler: the filter engages.
		state:applyStation({
			kind = "update",
			station = {
				userId = OTHER,
				bay = 2,
				build = {
					private = false,
					id = "b",
					name = "T",
					engineId = "i4_t_20",
					installed = F.installed("i4_t_20"),
					paint = {},
				},
			},
		})
		engineAudio = audio.engines[OTHER]
		engineAudio:refresh()
		engineAudio:step(1 / 60, t, gains, true)
		expect.falsy(engineAudio.filter.Bypass, "stock muffler filters")
		expect.less(engineAudio.filter.Frequency, 4000, "stock muffler cutoff")

		-- Far away: silenced by the controller.
		camera.CFrame = CFrame.new(station.view.mount.Position + Vector3.new(0, 0, EngineAudio.REACH + 50))
		engineAudio.active = true
		audio:step(1 / 60)
		expect.falsy(engineAudio.active, "out of range: silent")

		-- Tool sounds: positioned near the camera only.
		camera.CFrame = CFrame.new(station.view.mount.Position + Vector3.new(0, 4, 12))
		audio:_onAssembly(OTHER, "ratchet", CFrame.new(station.view.mount.Position))
		local source = audio.tools[1]
		expect.truthy(source.player:GetAttribute("Region"):match("^ratchet_"), "ratchet played")
		expect.near((source.attachment.WorldPosition - station.view.mount.Position).Magnitude, 0, 0.01, "at the bolt")

		-- Removal tears the station's audio down.
		state:applyStation({ kind = "remove", userId = OTHER })
		expect.equal(audio.engines[OTHER], nil, "audio removed with the station")
	end)
	for k, v in saved do
		AudioAssetIds[k] = v
	end
	audio:destroy()
	stations:destroy()
	container:Destroy()
	camera:Destroy()
	if not ok then
		error(err, 0)
	end
end)
