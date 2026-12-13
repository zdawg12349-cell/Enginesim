--!strict
-- The sound of one engine station: a rig of positioned emitters (exhaust
-- tip, intake, block, turbo, wastegate vent, blow-off valve), one bus per
-- emitter, the twenty loop layers of EngineAudioMix and pools of one-shot
-- players for pops, bangs, blow-off and mechanical events.
--
--   AudioPlayer (layer / one-shot) -> AudioFader (bus) [-> muffler
--   AudioFilter -> AudioEqualizer on the exhaust bus] -> AudioEmitter
--
-- Layers that are silent for a moment are stopped and restarted at a random
-- loop phase when needed, so a quiet engine costs almost nothing.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local BuildModel = require(Shared.Engine.BuildModel)
local AudioGraph = require(script.Parent.AudioGraph)
local EngineAudioMix = require(script.Parent.EngineAudioMix)

local EngineAudio = {}
EngineAudio.__index = EngineAudio

EngineAudio.REACH = 220 -- studs: beyond this an engine is silent
EngineAudio.STOP_AFTER = 0.4 -- s of silence before a layer stops
EngineAudio.VOLUME_TAU = 0.035
EngineAudio.SPEED_TAU = 0.025
EngineAudio.ANCHOR_INTERVAL = 0.1

local BUSES: { string } = { "exhaust", "intake", "block", "turbo", "wastegate", "bov" }
local POOL: { [string]: number } = { exhaust = 4, block = 3, bov = 2 }

-- Anchors (EngineView attachment names) for each emitter, first found wins.
local ANCHORS: { [string]: { string } } = {
	exhaust = { "ExhaustTip1", "PipeEnd", "TurbineOut1", "Collector1" },
	intake = { "IntakeMouth1", "Intake", "Throttle", "ITB1" },
	block = { "Thermostat" },
	turbo = { "Turbo1", "CompIn1" },
	wastegate = { "WastegateVent", "Turbo1" },
	bov = { "Bov", "BovMount", "Throttle" },
}

type LayerState = {
	player: Instance,
	volume: number,
	speed: number,
	silent: number,
	playing: boolean,
	region: string?,
	sentVolume: number,
	sentSpeed: number,
}

export type Options = {
	station: any,
	parent: Instance,
	random: () -> number,
}

function EngineAudio.new(options: Options)
	local rig = Instance.new("Part")
	rig.Name = "AudioRig"
	rig.Anchored = true
	rig.CanCollide = false
	rig.CanQuery = false
	rig.CanTouch = false
	rig.Transparency = 1
	rig.Size = Vector3.new(0.2, 0.2, 0.2)
	rig.CFrame = options.station.view.mount
	rig.Parent = options.parent

	local attachments: { [string]: Attachment } = {}
	local faders: { [string]: Instance } = {}
	local emitters: { [string]: Instance } = {}
	local filter: Instance? = nil
	local equalizer: Instance? = nil
	for _, bus in BUSES do
		local attachment = Instance.new("Attachment")
		attachment.Name = bus
		attachment.Parent = rig
		attachments[bus] = attachment
		local emitter = AudioGraph.create("AudioEmitter", bus .. "Emitter", attachment)
		local fader = AudioGraph.create("AudioFader", bus .. "Bus", attachment, { Volume = 1 })
		if emitter and fader then
			emitters[bus] = emitter
			faders[bus] = fader
			AudioGraph.engineAttenuation(emitter, EngineAudio.REACH)
			if bus == "exhaust" then
				-- Muffler: low-pass plus a tone EQ (pipe boom, resonator).
				filter = AudioGraph.create("AudioFilter", "Muffler", attachment, {
					FilterType = Enum.AudioFilterType.Lowpass12dB,
					Frequency = 16000,
					Q = 0.707,
				})
				equalizer = AudioGraph.create("AudioEqualizer", "PipeTone", attachment, {
					MidRange = NumberRange.new(180, 1400),
				})
				AudioGraph.wire(fader, filter, attachment)
				AudioGraph.wire(filter, equalizer, attachment)
				AudioGraph.wire(equalizer, emitter, attachment)
			else
				AudioGraph.wire(fader, emitter, attachment)
			end
		end
	end

	local self = setmetatable({
		station = options.station,
		random = options.random,
		rig = rig,
		attachments = attachments,
		faders = faders,
		emitters = emitters,
		filter = filter,
		equalizer = equalizer,
		layers = {} :: { [string]: LayerState },
		pools = {} :: { [string]: { Instance } },
		poolNext = {} :: { [string]: number },
		profile = nil :: EngineAudioMix.Profile?,
		profileKey = "",
		mix = EngineAudioMix.newMix(),
		camHigh = false,
		anchorClock = math.huge,
		active = false,
		destroyed = false,
	}, EngineAudio)

	for _, name in EngineAudioMix.LAYERS do
		local bus = EngineAudioMix.BUS[name]
		local player = AudioGraph.create("AudioPlayer", name, attachments[bus], { Volume = 0, Looping = true })
		if player then
			AudioGraph.wire(player, faders[bus], attachments[bus])
			self.layers[name] = {
				player = player,
				volume = 0,
				speed = 1,
				silent = math.huge,
				playing = false,
				region = nil,
				sentVolume = -1,
				sentSpeed = -1,
			}
		end
	end
	for bus, count in POOL do
		local pool = {}
		for i = 1, count do
			local player = AudioGraph.create("AudioPlayer", bus .. "Shot" .. i, attachments[bus], { Volume = 1 })
			if player then
				AudioGraph.wire(player, faders[bus], attachments[bus])
				table.insert(pool, player)
			end
		end
		self.pools[bus] = pool
		self.poolNext[bus] = 1
	end
	return self
end

export type EngineAudio = typeof(EngineAudio.new(...))

-- Rebuilds the sound profile when the station's build changed.
function EngineAudio.refresh(self: EngineAudio)
	local view = self.station.view
	local engine = view.engine
	local key = ""
	if engine and not view.private then
		local parts = {}
		for slot, partId in view.installed do
			table.insert(parts, slot .. "=" .. partId)
		end
		table.sort(parts)
		key = engine.id .. ":" .. table.concat(parts, ",")
	end
	if key == self.profileKey then
		return
	end
	self.profileKey = key
	local profile = nil
	if key ~= "" then
		local ok, spec = pcall(BuildModel.derive, engine.id, view.installed)
		if ok and spec then
			profile = EngineAudioMix.profile(engine, spec)
		end
	end
	self.profile = profile
	-- Point every layer at this engine's regions.
	for name, layer in self.layers do
		local region = profile and profile.regions[name]
		if region ~= layer.region then
			layer.region = region
			if layer.playing then
				AudioGraph.stop(layer.player)
				layer.playing = false
			end
			if region then
				if not AudioGraph.setRegion(layer.player, region) then
					layer.region = nil
				end
			end
		end
	end
	self.anchorClock = math.huge
end

function EngineAudio._placeEmitters(self: EngineAudio)
	local view = self.station.view
	local center = view.mount.Position
	local block = view:anchorWorld("Thermostat")
	local blockPos = if block then block.Position else center
	for bus, names in ANCHORS do
		local position = blockPos
		for _, name in names do
			local cf = view:anchorWorld(name)
			if cf then
				position = cf.Position
				break
			end
		end
		self.attachments[bus].WorldPosition = position
	end
end

local function ease(current: number, target: number, dt: number, tau: number): number
	return current + (target - current) * (1 - math.exp(-dt / tau))
end

-- volumes: settings sliders (0..1). audible: within reach of the listener.
function EngineAudio.step(
	self: EngineAudio,
	dt: number,
	telemetry: { [string]: any },
	volumes: { [string]: number },
	audible: boolean
)
	local profile = self.profile
	self.anchorClock += dt
	if self.anchorClock > EngineAudio.ANCHOR_INTERVAL then
		self.anchorClock = 0
		self:_placeEmitters()
	end
	local mix = self.mix
	if profile and audible then
		EngineAudioMix.compute(profile, telemetry, { camHigh = self.camHigh }, mix)
	else
		for _, layer in mix.layers do
			layer.volume = 0
		end
	end
	self.active = audible
	for name, layer in self.layers do
		local target = mix.layers[name]
		local goal = if layer.region then target.volume else 0
		layer.volume = ease(layer.volume, goal, dt, EngineAudio.VOLUME_TAU)
		layer.speed = ease(layer.speed, target.speed, dt, EngineAudio.SPEED_TAU)
		if goal > 0.002 then
			layer.silent = 0
			if not layer.playing and layer.region then
				layer.playing = true
				AudioGraph.set(layer.player, "PlaybackSpeed", target.speed)
				layer.speed = target.speed
				layer.sentSpeed = target.speed
				AudioGraph.set(layer.player, "Volume", layer.volume)
				layer.sentVolume = layer.volume
				AudioGraph.startLoop(layer.player, self.random)
			end
		else
			layer.silent += dt
			if layer.playing and layer.silent > EngineAudio.STOP_AFTER and layer.volume < 0.002 then
				layer.playing = false
				AudioGraph.stop(layer.player)
			end
		end
		if layer.playing then
			-- Only write properties that changed audibly.
			if math.abs(layer.volume - layer.sentVolume) > 0.001 then
				layer.sentVolume = layer.volume
				AudioGraph.set(layer.player, "Volume", layer.volume)
			end
			if math.abs(layer.speed - layer.sentSpeed) > 0.0005 then
				layer.sentSpeed = layer.speed
				AudioGraph.set(layer.player, "PlaybackSpeed", layer.speed)
			end
		end
	end
	-- Buses: settings sliders and the exhaust system.
	local engineVolume = volumes.engine or 1
	for bus, fader in self.faders do
		local category = EngineAudioMix.CATEGORY[bus] or "engine"
		local level = engineVolume * (if category == "engine" then 1 else volumes[category] or 1)
		if bus == "exhaust" then
			level *= mix.exhaustGain
		end
		AudioGraph.set(fader, "Volume", math.clamp(level, 0, 4))
	end
	local filter = self.filter
	if filter then
		AudioGraph.set(filter, "Bypass", mix.exhaustOpen)
		AudioGraph.set(filter, "Frequency", mix.exhaustCutoff)
	end
	local eq = self.equalizer
	if eq then
		AudioGraph.set(eq, "LowGain", mix.lowShelfDb)
		AudioGraph.set(eq, "MidGain", mix.midDb)
	end
end

-- A discrete engine event from the server.
function EngineAudio.onEvent(self: EngineAudio, event: { [string]: any })
	if event.t == "Cam" then
		self.camHigh = event.high == true
	elseif event.t == "Stop" or event.t == "Stall" then
		self.camHigh = false
	end
	local profile = self.profile
	if not profile or not self.active then
		return
	end
	local region, volume, bus = EngineAudioMix.eventSound(profile, event, self.random)
	if region and volume > 0.01 then
		self:playShot(bus, region, volume, 0.94 + 0.12 * self.random())
	end
end

-- Plays a one-shot region on a bus pool (round robin).
function EngineAudio.playShot(self: EngineAudio, bus: string, region: string, volume: number, speed: number)
	local pool = self.pools[bus] or self.pools.block
	if not pool or #pool == 0 then
		return
	end
	local index = self.poolNext[bus] or 1
	local player = pool[index]
	self.poolNext[bus] = index % #pool + 1
	if AudioGraph.setRegion(player, region) then
		AudioGraph.set(player, "Volume", volume)
		AudioGraph.set(player, "PlaybackSpeed", speed)
		AudioGraph.playFromStart(player)
	end
end

-- Silences everything (out of range).
function EngineAudio.silence(self: EngineAudio)
	for _, layer in self.layers do
		if layer.playing then
			layer.playing = false
			layer.volume = 0
			AudioGraph.stop(layer.player)
		end
	end
	self.active = false
end

function EngineAudio.destroy(self: EngineAudio)
	self.destroyed = true
	self.rig:Destroy()
end

return EngineAudio
