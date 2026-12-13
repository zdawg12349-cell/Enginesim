--!strict
-- All game audio on this client.
--
--   station EngineAudio emitters ─┐
--   tool (install) emitters ──────┤
--                                 └─> AudioListener (camera)
--                                       -> AudioCompressor (glue)
--   UI players -> UI fader ──────────────> master AudioFader
--                                       -> AudioLimiter (no clipping)
--                                       -> AudioDeviceOutput
--
-- Volume sliders (Settings): master, engine, exhaust, turbo, mechanical, ui.
-- Engines further than EngineAudio.REACH from the camera are silenced and
-- cost nothing. Sounds come from uploaded packs (AudioAssetIds); when a pack
-- is not uploaded the game stays silent and says so once.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local AudioAssetIds = require(Shared.Audio.AudioAssetIds)
local AudioBanks = require(Shared.Audio.AudioBanks)
local AudioGraph = require(script.Parent.AudioGraph)
local EngineAudio = require(script.Parent.EngineAudio)

local AudioController = {}
AudioController.__index = AudioController

AudioController.TOOL_REACH = 90 -- studs: install sounds further away are skipped
AudioController.TOOL_SOURCES = 8
AudioController.UI_PLAYERS = 4
AudioController.REFRESH_INTERVAL = 0.5

AudioController.VOLUME_KEYS = { "master", "engine", "exhaust", "turbo", "mechanical", "ui" }

local TOOL_SOUNDS: { [string]: { region: { string }, volume: number, speed: number } } = {
	lift = { region = { "lift" }, volume = 0.45, speed = 1 },
	place = { region = { "place" }, volume = 0.7, speed = 1 },
	ratchet = { region = { "ratchet_1", "ratchet_2" }, volume = 0.5, speed = 1 },
	torque = { region = { "torque" }, volume = 0.7, speed = 1 },
	loosen = { region = { "torque" }, volume = 0.6, speed = 0.82 }, -- breaking a bolt loose
	seat = { region = { "seat" }, volume = 0.75, speed = 1 },
	remove = { region = { "remove" }, volume = 0.6, speed = 1 },
}

-- Sound for an install animation beat: (region?, volume, speed).
function AudioController.toolSound(kind: string, random: () -> number): (string?, number, number)
	local sound = TOOL_SOUNDS[kind]
	if not sound then
		return nil, 0, 1
	end
	local regions = sound.region
	local region = regions[math.clamp(1 + math.floor(random() * #regions), 1, #regions)]
	return region, sound.volume, sound.speed * (0.95 + 0.1 * random())
end

-- Slider values sanitised to 0..1 (missing = full volume).
function AudioController.volumes(settings: { [string]: any }?): { [string]: number }
	local out = {}
	local source = settings and settings.volumes
	for _, key in AudioController.VOLUME_KEYS do
		local v = if type(source) == "table" then source[key] else nil
		if type(v) ~= "number" or v ~= v then
			v = if key == "master" then 0.8 else 1
		end
		out[key] = math.clamp(v, 0, 1)
	end
	return out
end

-- Perceptual slider curve: a slider at half sounds about half as loud.
function AudioController.sliderGain(v: number): number
	v = math.clamp(v, 0, 1)
	return v * v
end

-- Packs without an uploaded asset id.
function AudioController.missingPacks(ids: { [string]: any }): { string }
	local missing = {}
	for pack in AudioBanks.PACKS :: { [string]: any } do
		local id = ids[pack]
		local ok = (type(id) == "number" and id > 0) or (type(id) == "string" and id:match("^%d+$") ~= nil)
		if not ok then
			table.insert(missing, pack)
		end
	end
	table.sort(missing)
	return missing
end

export type Options = {
	stations: any,
	state: any,
	camera: Camera,
	parent: Instance,
	random: (() -> number)?,
	warn: ((string) -> ())?,
	isStudio: boolean?,
}

type ToolSource = { attachment: Attachment, player: Instance }

function AudioController.new(options: Options)
	local random = options.random or function(): number
		return math.random()
	end
	local folder = Instance.new("Folder")
	folder.Name = "Audio"
	folder.Parent = options.parent

	local self = setmetatable({
		stations = options.stations,
		state = options.state,
		camera = options.camera,
		folder = folder,
		random = random,
		warn = (options.warn or warn) :: (string) -> (),
		isStudio = options.isStudio == true,
		engines = {} :: { [number]: EngineAudio.EngineAudio },
		tools = {} :: { ToolSource },
		toolNext = 1,
		uiPlayers = {} :: { Instance },
		uiNext = 1,
		listener = nil :: Instance?,
		compressor = nil :: Instance?,
		master = nil :: Instance?,
		uiFader = nil :: Instance?,
		volumes = AudioController.volumes(nil),
		refreshClock = 0,
		missing = AudioController.missingPacks(AudioAssetIds :: any),
		reported = false,
		connections = {} :: { any },
	}, AudioController)
	return self
end

export type Controller = typeof(AudioController.new(...))

-- Builds the output chain (listener, compressor, master, limiter).
function AudioController._buildOutput(self: Controller)
	local folder = self.folder
	local output = AudioGraph.create("AudioDeviceOutput", "Output", folder)
	local limiter = AudioGraph.create("AudioLimiter", "Limiter", folder, { MaxLevel = -1, Release = 0.12 })
	local master = AudioGraph.create("AudioFader", "Master", folder, { Volume = 0.8 })
	local compressor = AudioGraph.create("AudioCompressor", "Glue", folder, {
		Threshold = -16,
		Ratio = 3,
		Attack = 0.008,
		Release = 0.18,
		MakeupGain = 0,
	})
	local listener = AudioGraph.create("AudioListener", "Listener", self.camera)
	local uiFader = AudioGraph.create("AudioFader", "UI", folder, { Volume = 1 })
	AudioGraph.wire(listener, compressor, folder)
	AudioGraph.wire(compressor, master, folder)
	AudioGraph.wire(uiFader, master, folder)
	AudioGraph.wire(master, limiter, folder)
	AudioGraph.wire(limiter, output, folder)
	self.listener = listener
	self.compressor = compressor
	self.master = master
	self.uiFader = uiFader

	for i = 1, AudioController.UI_PLAYERS do
		local player = AudioGraph.create("AudioPlayer", "UI" .. i, folder, { Volume = 1 })
		if player then
			AudioGraph.wire(player, uiFader, folder)
			table.insert(self.uiPlayers, player)
		end
	end

	-- Install tool sounds: a few positioned one-shot sources.
	local anchor = Instance.new("Part")
	anchor.Name = "ToolAudio"
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.CanTouch = false
	anchor.Transparency = 1
	anchor.Size = Vector3.new(0.2, 0.2, 0.2)
	anchor.CFrame = CFrame.new(0, -50, 0)
	anchor.Parent = folder
	for i = 1, AudioController.TOOL_SOURCES do
		local attachment = Instance.new("Attachment")
		attachment.Name = "Tool" .. i
		attachment.Parent = anchor
		local emitter = AudioGraph.create("AudioEmitter", "Emitter", attachment)
		local player = AudioGraph.create("AudioPlayer", "Player", attachment, { Volume = 1 })
		if emitter and player then
			AudioGraph.engineAttenuation(emitter, AudioController.TOOL_REACH)
			table.insert(self.tools, { attachment = attachment, player = player })
		end
	end
end

function AudioController._reportMissing(self: Controller)
	if self.reported or #self.missing == 0 then
		return
	end
	self.reported = true
	self.warn(
		"[EngineWorkshop] Audio packs not uploaded ("
			.. table.concat(self.missing, ", ")
			.. "): engine sounds are disabled. See docs/AUDIO.md to upload them and fill in Shared/Audio/AudioAssetIds."
	)
	if self.isStudio then
		self.state:notify("Info", "Audio packs are not uploaded yet: engine sound is off (see docs/AUDIO.md).")
	end
end

function AudioController._ensureStation(self: Controller, userId: number, station: any?)
	local existing: EngineAudio.EngineAudio? = self.engines[userId]
	if existing and (not station or existing.station ~= station) then
		existing:destroy()
		self.engines[userId] = nil
		existing = nil
	end
	if station and not existing then
		local audio = EngineAudio.new({ station = station, parent = self.folder, random = self.random })
		self.engines[userId] = audio
		existing = audio
	end
	if existing then
		existing:refresh()
	end
end

-- Plays a 2D interface sound: ui_click, ui_hover, ui_toggle, ui_purchase,
-- ui_error, ui_success, ui_notify.
function AudioController.playUi(self: Controller, region: string, volume: number?)
	local pool = self.uiPlayers
	if #pool == 0 or not AudioBanks.REGIONS[region] then
		return
	end
	local player = pool[self.uiNext]
	self.uiNext = self.uiNext % #pool + 1
	if AudioGraph.setRegion(player, region) then
		AudioGraph.set(player, "Volume", volume or 0.6)
		AudioGraph.set(player, "PlaybackSpeed", 1)
		AudioGraph.playFromStart(player)
	end
end

-- A tool sound at a world position (install animations).
function AudioController.playAt(self: Controller, region: string, position: Vector3, volume: number, speed: number)
	local focus = self.camera.CFrame.Position
	if (position - focus).Magnitude > AudioController.TOOL_REACH or #self.tools == 0 then
		return
	end
	local source = self.tools[self.toolNext]
	self.toolNext = self.toolNext % #self.tools + 1
	source.attachment.WorldPosition = position
	local player = source.player
	if AudioGraph.setRegion(player, region) then
		-- Tool sounds follow the "mechanical" slider.
		AudioGraph.set(player, "Volume", volume * AudioController.sliderGain(self.volumes.mechanical))
		AudioGraph.set(player, "PlaybackSpeed", speed)
		AudioGraph.playFromStart(player)
	end
end

function AudioController._onAssembly(self: Controller, userId: number, kind: string, world: CFrame)
	if kind == "flash" then
		if userId == self.state.userId then
			self:playUi("ui_success", 0.5)
		end
		return
	end
	local region, volume, speed = AudioController.toolSound(kind, self.random)
	if region then
		self:playAt(region, world.Position, volume, speed)
	end
end

function AudioController.step(self: Controller, dt: number)
	local volumes = AudioController.volumes(self.state:settings())
	self.volumes = volumes
	local master = self.master
	if master then
		AudioGraph.set(master, "Volume", AudioController.sliderGain(volumes.master))
	end
	if self.uiFader then
		AudioGraph.set(self.uiFader, "Volume", AudioController.sliderGain(volumes.ui))
	end
	local gains = {
		engine = AudioController.sliderGain(volumes.engine),
		exhaust = AudioController.sliderGain(volumes.exhaust),
		turbo = AudioController.sliderGain(volumes.turbo),
		mechanical = AudioController.sliderGain(volumes.mechanical),
	}
	self.refreshClock += dt
	local refresh = self.refreshClock > AudioController.REFRESH_INTERVAL
	if refresh then
		self.refreshClock = 0
	end
	local focus = self.camera.CFrame.Position
	for _, audio in self.engines do
		local station = audio.station
		if refresh then
			audio:refresh()
		end
		local audible = (station.view.mount.Position - focus).Magnitude < EngineAudio.REACH
		if audible then
			audio:step(dt, station.feed:get(), gains, true)
		elseif audio.active then
			audio:silence()
		end
	end
end

function AudioController.destroy(self: Controller)
	for _, connection in self.connections do
		connection:Disconnect()
	end
	table.clear(self.connections)
	for userId, audio in self.engines do
		audio:destroy()
		self.engines[userId] = nil
	end
	if self.listener then
		self.listener:Destroy()
	end
	self.folder:Destroy()
end

-- Builds the audio graph and follows the stations.
function AudioController.bind(self: Controller)
	self:_buildOutput()
	self:_reportMissing()
	local stations = self.stations
	table.insert(
		self.connections,
		stations.StationChanged:Connect(function(userId: number, station: any?)
			self:_ensureStation(userId, station)
		end)
	)
	table.insert(
		self.connections,
		stations.EngineEvent:Connect(function(userId: number, event: any)
			local audio = self.engines[userId]
			if audio then
				audio:onEvent(event)
			end
		end)
	)
	table.insert(
		self.connections,
		stations.AssemblyEvent:Connect(function(userId: number, kind: string, world: CFrame)
			self:_onAssembly(userId, kind, world)
		end)
	)
	table.insert(
		self.connections,
		self.state.Notified:Connect(function(kind: string)
			self:playUi(if kind == "Error" then "ui_error" else "ui_notify", 0.5)
		end)
	)
	for userId, station in stations.stations do
		self:_ensureStation(userId, station)
	end
end

return AudioController
