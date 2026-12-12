--!strict
-- Remote definitions. The server creates every remote at startup; clients
-- wait for them. All client -> server traffic goes through one validated
-- RemoteFunction ("Request", action + payload) or the throttle stream
-- ("EngineInput"); the server never invokes clients.

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Net = {}

Net.FOLDER = "Remotes"
Net.REQUEST = "Request"

-- Reliable server -> client events.
Net.EVENTS = {
	"Profile", -- profile snapshot / patches for the owner
	"Notify", -- toast messages
	"Station", -- public build data for engine stations (all players)
	"EngineEvents", -- discrete engine events (start, pops, BOV, failure...)
	"Dyno", -- dyno phase, live samples and results
	"Leaderboards", -- top lists
}

-- Unreliable streams.
Net.UNRELIABLE = {
	"EngineState", -- server -> clients, packed snapshots (StateCodec)
	"EngineInput", -- client -> server, throttle/launch
}

export type Remotes = {
	request: RemoteFunction,
	events: { [string]: RemoteEvent },
	unreliable: { [string]: UnreliableRemoteEvent },
}

local cached: Remotes? = nil

function Net.server(): Remotes
	assert(RunService:IsServer(), "Net.server() is server-only")
	if cached then
		return cached
	end
	local folder = Instance.new("Folder")
	folder.Name = Net.FOLDER
	local request = Instance.new("RemoteFunction")
	request.Name = Net.REQUEST
	request.Parent = folder
	local events = {}
	for _, name in Net.EVENTS do
		local remote = Instance.new("RemoteEvent")
		remote.Name = name
		remote.Parent = folder
		events[name] = remote
	end
	local unreliable = {}
	for _, name in Net.UNRELIABLE do
		local remote = Instance.new("UnreliableRemoteEvent")
		remote.Name = name
		remote.Parent = folder
		unreliable[name] = remote
	end
	folder.Parent = ReplicatedStorage
	local remotes: Remotes = { request = request, events = events, unreliable = unreliable }
	cached = remotes
	return remotes
end

function Net.client(): Remotes
	if cached then
		return cached
	end
	local folder = ReplicatedStorage:WaitForChild(Net.FOLDER)
	local request = folder:WaitForChild(Net.REQUEST) :: RemoteFunction
	local events = {}
	for _, name in Net.EVENTS do
		events[name] = folder:WaitForChild(name) :: RemoteEvent
	end
	local unreliable = {}
	for _, name in Net.UNRELIABLE do
		unreliable[name] = folder:WaitForChild(name) :: UnreliableRemoteEvent
	end
	local remotes: Remotes = { request = request, events = events, unreliable = unreliable }
	cached = remotes
	return remotes
end

return Net
