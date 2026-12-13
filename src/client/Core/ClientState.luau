--!strict
-- Client mirror of everything the server tells this player: the profile
-- (full snapshot, then section patches), the install job queue, live engine
-- details, every engine station, dyno runs, leaderboards and toasts.
--
-- The mirror is display state only. Every change the player makes goes back
-- to the server as a request; the server validates it and the result
-- arrives here as a patch. Nothing in this module decides prices, parts or
-- performance.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Signal = require(Shared.Util.Signal)
local PartCatalog = require(Shared.Data.PartCatalog)
local EngineDefinitions = require(Shared.Data.EngineDefinitions)
local Progression = require(Shared.Data.Progression)

local ClientState = {}
ClientState.__index = ClientState

-- Dyno samples kept for the live graph of one run (a sweep is ~200).
ClientState.MAX_DYNO_SAMPLES = 1200
ClientState.MAX_TOASTS = 6

export type DynoRun = {
	userId: number,
	active: boolean,
	startRpm: number,
	endRpm: number,
	redline: number,
	phase: string,
	target: number,
	samples: { any },
	result: { [string]: any }?,
	startedAt: number,
}

export type Jobs = { current: { [string]: any }?, queued: { { [string]: any } } }

type Fields = {
	userId: number,
	profile: { [string]: any }?,
	jobs: Jobs,
	engine: { [string]: any }?,
	stations: { [number]: { [string]: any } },
	dyno: DynoRun?,
	lastDyno: DynoRun?,
	leaderboards: { [string]: any }?,
	serverOffset: number,
	clock: () -> number,

	Loaded: Signal.Signal<{ [string]: any }>,
	Changed: Signal.Signal<{ [string]: boolean }, { [string]: boolean }>,
	JobsChanged: Signal.Signal<Jobs>,
	EngineChanged: Signal.Signal<{ [string]: any }?>,
	StationChanged: Signal.Signal<number, { [string]: any }?>,
	DynoMessage: Signal.Signal<{ [string]: any }>,
	Notified: Signal.Signal<string, string>,
	LeaderboardsChanged: Signal.Signal<{ [string]: any }>,
}

export type State = typeof(setmetatable({} :: Fields, ClientState))

function ClientState.new(userId: number, clock: (() -> number)?): State
	local self: Fields = {
		userId = userId,
		profile = nil,
		jobs = { current = nil, queued = {} },
		engine = nil,
		stations = {},
		dyno = nil,
		lastDyno = nil,
		leaderboards = nil,
		serverOffset = 0,
		clock = clock or os.time,

		Loaded = Signal.new(),
		-- (sections, builds): profile keys that changed and build ids that
		-- changed (including deletions).
		Changed = Signal.new(),
		JobsChanged = Signal.new(),
		EngineChanged = Signal.new(),
		StationChanged = Signal.new(),
		DynoMessage = Signal.new(),
		Notified = Signal.new(),
		LeaderboardsChanged = Signal.new(),
	}
	return setmetatable(self, ClientState)
end

--------------------------------------------------------------------------------
-- Applying server messages
--------------------------------------------------------------------------------

local function isTable(v: any): boolean
	return type(v) == "table"
end

function ClientState.applyProfile(self: State, message: any)
	if not isTable(message) then
		return
	end
	local kind = message.kind
	local data = message.data
	if type(message.serverTime) == "number" then
		self.serverOffset = message.serverTime - self.clock()
	end
	if kind == "full" then
		if not isTable(data) then
			return
		end
		self.profile = data
		local sections: { [string]: boolean } = {}
		for key in data do
			sections[key] = true
		end
		local builds: { [string]: boolean } = {}
		for id in data.builds or {} do
			builds[id] = true
		end
		self.Loaded:Fire(data)
		self.Changed:Fire(sections, builds)
	elseif kind == "patch" then
		local profile = self.profile
		if not profile or not isTable(data) then
			return
		end
		local sections: { [string]: boolean } = {}
		local builds: { [string]: boolean } = {}
		for key, value in data do
			if key == "builds" then
				if isTable(value) then
					profile.builds = profile.builds or {}
					for id, build in value do
						if build == false then
							profile.builds[id] = nil
						elseif isTable(build) then
							profile.builds[id] = build
						end
						builds[id] = true
					end
				end
			elseif key == "activeBuild" and value == false then
				profile.activeBuild = nil
			else
				profile[key] = value
			end
			sections[key] = true
		end
		self.Changed:Fire(sections, builds)
	elseif kind == "jobs" then
		if isTable(data) then
			self.jobs = {
				current = if isTable(data.current) then data.current else nil,
				queued = if isTable(data.queued) then data.queued else {},
			}
			self.JobsChanged:Fire(self.jobs)
		end
	elseif kind == "engine" then
		self.engine = if isTable(data) then data else nil
		self.EngineChanged:Fire(self.engine)
	end
end

function ClientState.applyStation(self: State, message: any)
	if not isTable(message) then
		return
	end
	if message.kind == "all" and isTable(message.stations) then
		local seen: { [number]: boolean } = {}
		for _, view in message.stations do
			if isTable(view) and type(view.userId) == "number" then
				seen[view.userId] = true
				self.stations[view.userId] = view
				self.StationChanged:Fire(view.userId, view)
			end
		end
		for userId in table.clone(self.stations) do
			if not seen[userId] then
				self.stations[userId] = nil
				self.StationChanged:Fire(userId, nil)
			end
		end
	elseif message.kind == "update" and isTable(message.station) then
		local view = message.station
		if type(view.userId) == "number" then
			self.stations[view.userId] = view
			self.StationChanged:Fire(view.userId, view)
		end
	elseif message.kind == "remove" and type(message.userId) == "number" then
		if self.stations[message.userId] then
			self.stations[message.userId] = nil
			self.StationChanged:Fire(message.userId, nil)
		end
	end
end

function ClientState.applyDyno(self: State, message: any)
	if not isTable(message) or type(message.userId) ~= "number" then
		return
	end
	if message.userId == self.userId then
		if message.kind == "start" then
			self.dyno = {
				userId = message.userId,
				active = true,
				startRpm = tonumber(message.startRpm) or 0,
				endRpm = tonumber(message.endRpm) or 0,
				redline = tonumber(message.redline) or 0,
				phase = "Warmup",
				target = 0,
				samples = {},
				result = nil,
				startedAt = self.clock(),
			}
		elseif message.kind == "progress" then
			local run = self.dyno
			if run then
				run.phase = if type(message.phase) == "string" then message.phase else run.phase
				run.target = tonumber(message.target) or run.target
				if isTable(message.samples) then
					for _, sample in message.samples do
						if #run.samples >= ClientState.MAX_DYNO_SAMPLES then
							break
						end
						table.insert(run.samples, sample)
					end
				end
			end
		elseif message.kind == "result" then
			local run = self.dyno
			if run then
				run.active = false
				run.result = message
				self.lastDyno = run
			end
			self.dyno = nil
		end
	end
	self.DynoMessage:Fire(message)
end

function ClientState.applyLeaderboards(self: State, data: any)
	if isTable(data) then
		self.leaderboards = data
		self.LeaderboardsChanged:Fire(data)
	end
end

function ClientState.applyNotify(self: State, message: any)
	if isTable(message) and type(message.text) == "string" then
		self.Notified:Fire(if type(message.kind) == "string" then message.kind else "Info", message.text)
	end
end

-- Local toast (validation hints, request failures).
function ClientState.notify(self: State, kind: string, text: string)
	self.Notified:Fire(kind, text)
end

--------------------------------------------------------------------------------
-- Queries
--------------------------------------------------------------------------------

function ClientState.serverNow(self: State): number
	return self.clock() + self.serverOffset
end

function ClientState.isLoaded(self: State): boolean
	return self.profile ~= nil
end

function ClientState.money(self: State): number
	local profile = self.profile
	return if profile then profile.money or 0 else 0
end

function ClientState.settings(self: State): { [string]: any }
	local profile = self.profile
	return if profile and profile.settings then profile.settings else {}
end

function ClientState.build(self: State, id: string?): { [string]: any }?
	local profile = self.profile
	if not profile or not id or not profile.builds then
		return nil
	end
	return profile.builds[id]
end

function ClientState.activeBuild(self: State): { [string]: any }?
	local profile = self.profile
	return if profile then ClientState.build(self, profile.activeBuild) else nil
end

-- Builds in the player's order (missing ids skipped).
function ClientState.buildList(self: State): { { [string]: any } }
	local list = {}
	local profile = self.profile
	if not profile then
		return list
	end
	for _, id in profile.buildOrder or {} do
		local build = profile.builds and profile.builds[id]
		if build then
			table.insert(list, build)
		end
	end
	return list
end

function ClientState.ownsEngine(self: State, engineId: string): boolean
	local profile = self.profile
	return profile ~= nil and profile.ownedEngines ~= nil and profile.ownedEngines[engineId] == true
end

-- Mirrors the server's ownership rule: a part bought for an engine type can
-- be fitted to every build of that type (universal parts to any engine), and
-- free factory parts are always available.
function ClientState.ownsPart(self: State, partId: string, engineId: string): boolean
	local part = PartCatalog.byId[partId]
	local engine = EngineDefinitions.byId[engineId]
	local profile = self.profile
	if not part or not engine or not profile then
		return false
	end
	if PartCatalog.priceFor(part, engine) <= 0 then
		return true
	end
	return profile.ownedParts ~= nil and profile.ownedParts[PartCatalog.ownershipKey(part, engineId)] == true
end

-- Display price of a part for an engine (the server charges its own copy of
-- this rule).
function ClientState.partPrice(_self: State, partId: string, engineId: string): number
	local part = PartCatalog.byId[partId]
	local engine = EngineDefinitions.byId[engineId]
	if not part or not engine then
		return 0
	end
	return PartCatalog.priceFor(part, engine)
end

-- Whether installing partId on an engine type needs a purchase first.
function ClientState.needsPurchase(self: State, partId: string, engineId: string): boolean
	return not ClientState.ownsPart(self, partId, engineId)
end

function ClientState.installTime(self: State, slot: string, removing: boolean?): number
	return Progression.installTime(slot, ClientState.settings(self).fastInstall == true, removing)
end

function ClientState.station(self: State, userId: number): { [string]: any }?
	return self.stations[userId]
end

function ClientState.ownStation(self: State): { [string]: any }?
	return self.stations[self.userId]
end

-- Whether the server still has install work queued or running.
function ClientState.busy(self: State): boolean
	return self.jobs.current ~= nil or #self.jobs.queued > 0
end

return ClientState
