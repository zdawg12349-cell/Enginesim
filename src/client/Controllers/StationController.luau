--!strict
-- Every engine stand in the workshop, as this client sees it. One station
-- per player with a bay: an EngineView (the procedural engine), an
-- AssemblyAnimator (install jobs) and a TelemetryFeed (state stream).
--
-- Other players' stations follow their public station messages. The local
-- player's own station follows the full profile instead (it also shows a
-- private build, which other players only see covered) and the job queue
-- the server sends to its owner.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local WorkshopLayout = require(Shared.Data.WorkshopLayout)
local BuildModel = require(Shared.Engine.BuildModel)
local StateCodec = require(Shared.Net.StateCodec)
local Signal = require(Shared.Util.Signal)

local Client = script.Parent.Parent
local EngineView = require(Client.EngineView.EngineView)
local AssemblyAnimator = require(Client.EngineView.AssemblyAnimator)
local TelemetryFeed = require(Client.Core.TelemetryFeed)

local StationController = {}
StationController.__index = StationController

export type Station = {
	userId: number,
	bay: number,
	own: boolean,
	view: any,
	animator: any,
	feed: any,
	dyno: boolean,
	connections: { any },
	name: string,
}

export type Options = {
	state: any, -- ClientState
	parent: Instance,
	serverNow: () -> number,
	-- Local throttle (own engine prediction); nil = no prediction input.
	input: (() -> { throttle: number, launch: boolean? }?)?,
}

function StationController.new(options: Options)
	local self = setmetatable({
		state = options.state,
		parent = options.parent,
		serverNow = options.serverNow,
		input = options.input,
		stations = {} :: { [number]: Station },
		connections = {} :: { any },
		-- (userId, event, station): discrete engine events from the server.
		EngineEvent = Signal.new() :: Signal.Signal<number, any, Station?>,
		-- (userId, kind, worldPosition, slot, event): install animation beats.
		AssemblyEvent = Signal.new() :: Signal.Signal<number, string, CFrame, string, any>,
		-- (userId, station?): a station was created, rebuilt or removed.
		StationChanged = Signal.new() :: Signal.Signal<number, Station?>,
	}, StationController)

	return self
end

export type Controller = typeof(StationController.new(...))

--------------------------------------------------------------------------------
-- Station lifecycle
--------------------------------------------------------------------------------

function StationController._create(self: Controller, userId: number, bay: number): Station
	local own = userId == self.state.userId
	local view = EngineView.new({
		parent = self.parent,
		mount = WorkshopLayout.standCFrame(bay),
		mountFaceZ = WorkshopLayout.MOUNT_FACE_Z,
		bench = WorkshopLayout.benchTop(bay),
		name = string.format("Station%d", bay),
	})
	local animator = AssemblyAnimator.new(view)
	local station: Station = {
		userId = userId,
		bay = bay,
		own = own,
		view = view,
		animator = animator,
		feed = TelemetryFeed.new(),
		dyno = false,
		connections = {},
		name = "",
	}
	table.insert(
		station.connections,
		animator.Event:Connect(function(kind: string, world: CFrame, slot: string, event: any)
			self.AssemblyEvent:Fire(userId, kind, world, slot, event)
		end)
	)
	self.stations[userId] = station
	return station
end

function StationController._destroy(self: Controller, userId: number)
	local station = self.stations[userId]
	if not station then
		return
	end
	self.stations[userId] = nil
	for _, connection in station.connections do
		connection:Disconnect()
	end
	station.animator:destroy()
	station.view:destroy()
	self.StationChanged:Fire(userId, nil)
end

-- Applies the build the local player should see on a station.
function StationController._applyBuild(self: Controller, station: Station, view: any)
	local engineView = station.view
	if station.own then
		local build = self.state:activeBuild()
		if build then
			engineView:setBuild(build.engineId, build.installed, build.paint, false)
			station.name = build.name or ""
		else
			engineView:setBuild(nil, nil, nil, false)
			station.name = ""
		end
		self:_refreshPrediction(station)
	else
		local build = view and view.build
		if build then
			engineView:setBuild(build.engineId, build.installed, build.paint, build.private == true)
			station.name = build.name or ""
		else
			engineView:setBuild(nil, nil, nil, false)
			station.name = ""
		end
	end
	station.animator:buildChanged()
end

function StationController._onStation(self: Controller, userId: number, view: any?)
	if not view then
		self:_destroy(userId)
		return
	end
	local bay = view.bay
	if type(bay) ~= "number" or not WorkshopLayout.BAYS[bay] then
		self:_destroy(userId)
		return
	end
	local station: Station? = self.stations[userId]
	if station and station.bay ~= bay then
		self:_destroy(userId)
		station = nil
	end
	if not station then
		station = self:_create(userId, bay)
	end
	local s = station :: Station
	self:_applyBuild(s, view)
	if s.own then
		s.animator:setJob(self.state.jobs.current)
	else
		s.animator:setJob(view.job)
	end
	self.StationChanged:Fire(userId, s)
end

function StationController._onProfile(self: Controller, sections: { [string]: boolean }, builds: { [string]: boolean })
	local state = self.state
	local station = self.stations[state.userId]
	if not station then
		return
	end
	local active = state.profile and state.profile.activeBuild
	if sections.activeBuild or (active ~= nil and builds[active]) then
		self:_applyBuild(station, nil)
		self.StationChanged:Fire(state.userId, station)
	end
end

-- Keeps the own engine's local prediction in step with the active build.
function StationController._refreshPrediction(self: Controller, station: Station)
	local build = self.state:activeBuild()
	if not build or not build.engineId or not build.installed then
		station.feed:setPrediction(nil)
		return
	end
	local key = TelemetryFeed.buildKey(build.engineId, build.installed)
	local tune = build.tunes and build.tunes[build.activeTune or 1]
	local ok, spec = pcall(BuildModel.derive, build.engineId, build.installed)
	if not ok or not spec or not tune then
		station.feed:setPrediction(nil)
		return
	end
	station.feed:setPrediction(key, spec, tune, build.health, build.wear)
end

--------------------------------------------------------------------------------
-- Streams
--------------------------------------------------------------------------------

-- EngineState packet (UnreliableRemoteEvent).
function StationController.onState(self: Controller, packet: any)
	local entries = StateCodec.decode(packet)
	if not entries then
		return
	end
	for _, entry in entries do
		local station = self.stations[entry.userId]
		if station then
			station.feed:push(entry.snap)
		end
	end
end

-- EngineEvents message: { { userId, events = { ... } } }.
function StationController.onEvents(self: Controller, message: any)
	if type(message) ~= "table" then
		return
	end
	for _, group in message do
		if type(group) == "table" and type(group.userId) == "number" and type(group.events) == "table" then
			local station = self.stations[group.userId]
			for _, event in group.events do
				if type(event) == "table" and type(event.t) == "string" then
					self.EngineEvent:Fire(group.userId, event, station)
				end
			end
		end
	end
end

function StationController._onDyno(self: Controller, message: any)
	local station = self.stations[message.userId]
	if not station then
		return
	end
	local active = message.kind ~= "result"
	if station.dyno ~= active then
		station.dyno = active
		station.view:setDyno(active)
	end
end

--------------------------------------------------------------------------------
-- Frame update
--------------------------------------------------------------------------------

-- Advances every station: telemetry, install animation, engine animation.
-- focus: camera position for the level of detail.
function StationController.step(self: Controller, dt: number, focus: Vector3?)
	local now = self.serverNow()
	local input = nil
	if self.input then
		input = self.input()
	end
	for _, station in self.stations do
		local own = station.own and not station.dyno
		local telemetry = station.feed:step(dt, if own then input else nil)
		station.view:setTelemetry(EngineView.fromSnapshot(telemetry))
		station.animator:step(now)
		station.view:step(dt, focus)
	end
end

function StationController.station(self: Controller, userId: number): Station?
	return self.stations[userId]
end

function StationController.ownStation(self: Controller): Station?
	return self.stations[self.state.userId]
end

-- Station whose bay is index (or nil when the bay is open).
function StationController.stationAtBay(self: Controller, bay: number): Station?
	for _, station in self.stations do
		if station.bay == bay then
			return station
		end
	end
	return nil
end

-- Live telemetry of a station (smoothed or predicted).
function StationController.telemetry(self: Controller, userId: number): { [string]: any }?
	local station = self.stations[userId]
	return if station then station.feed:get() else nil
end

function StationController.destroy(self: Controller)
	for _, connection in self.connections do
		connection:Disconnect()
	end
	for userId in table.clone(self.stations) do
		self:_destroy(userId)
	end
	self.EngineEvent:DisconnectAll()
	self.AssemblyEvent:DisconnectAll()
	self.StationChanged:DisconnectAll()
end

-- Connects to the client state and creates the stations it already knows.
function StationController.bind(self: Controller)
	local state = self.state
	table.insert(
		self.connections,
		state.StationChanged:Connect(function(userId: number, view: any)
			self:_onStation(userId, view)
		end)
	)
	table.insert(
		self.connections,
		state.Changed:Connect(function(sections: { [string]: boolean }, builds: { [string]: boolean })
			self:_onProfile(sections, builds)
		end)
	)
	table.insert(
		self.connections,
		state.JobsChanged:Connect(function(jobs: any)
			local own = self.stations[state.userId]
			if own then
				own.animator:setJob(jobs.current)
			end
		end)
	)
	table.insert(
		self.connections,
		state.DynoMessage:Connect(function(message: any)
			self:_onDyno(message)
		end)
	)
	-- Stations the state already knows about.
	for userId, view in state.stations do
		self:_onStation(userId, view)
	end
end

return StationController
