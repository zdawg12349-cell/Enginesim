--!strict
-- Builds the workshop, assigns each player an engine bay and broadcasts the
-- public view of every bay ("stations") so all players can see each other's
-- engines. Private builds are shown as a covered engine: no parts, paint,
-- tune or telemetry leave the server for them.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local WorkshopLayout = require(Shared.Data.WorkshopLayout)
local Signal = require(Shared.Util.Signal)

local WorkshopBuilder = require(script.Parent.Parent.World.WorkshopBuilder)
local PlayerDataService = require(script.Parent.PlayerDataService)

local WorkshopService = {}

WorkshopService.BayAssigned = Signal.new() -- (player, bayIndex)

local remotes: any = nil
local bayOwner: { [number]: Player } = {}
local playerBay: { [Player]: number } = {}
local bayModels: { Model } = {}
-- Optional provider for the current install job (set by BuildService).
local jobProvider: ((Player) -> any)? = nil

function WorkshopService.setJobProvider(fn: (Player) -> any)
	jobProvider = fn
end

function WorkshopService.bayOf(player: Player): number?
	return playerBay[player]
end

function WorkshopService.ownerOf(bayIndex: number): Player?
	return bayOwner[bayIndex]
end

local function setBoard(index: number, text: string)
	local bay = bayModels[index]
	local board = bay and bay:FindFirstChild("NameBoard")
	local gui = board and board:FindFirstChild("Label")
	local label = gui and gui:FindFirstChild("Owner")
	if label and label:IsA("TextLabel") then
		label.Text = text
	end
end

-- Applies the owner's bay look (or the default for an open bay).
local function applyLook(index: number, player: Player?)
	local bay = bayModels[index]
	if not bay then
		return
	end
	local profile = player and PlayerDataService.get(player)
	WorkshopBuilder.applyBayLook(bay, profile and profile.workshop)
end

-- Public view of a player's station.
function WorkshopService.view(player: Player): { [string]: any }?
	local bay = playerBay[player]
	local profile = PlayerDataService.get(player)
	if not bay or not profile then
		return nil
	end
	local build = profile.activeBuild and profile.builds[profile.activeBuild]
	local buildView = nil
	if build then
		if build.private then
			buildView = { private = true, engineId = build.engineId, name = "Private build" }
		else
			buildView = {
				private = false,
				id = build.id,
				name = build.name,
				engineId = build.engineId,
				installed = build.installed,
				paint = build.paint,
				bestHp = build.bestResult and build.bestResult.peakHp or 0,
			}
		end
	end
	local job = nil
	if jobProvider and build and not build.private then
		job = jobProvider(player)
	end
	return {
		userId = player.UserId,
		displayName = player.DisplayName,
		bay = bay,
		build = buildView,
		job = job,
	}
end

function WorkshopService.broadcast(player: Player)
	local view = WorkshopService.view(player)
	if view and remotes then
		remotes.events.Station:FireAllClients({ kind = "update", station = view })
		local name = player.DisplayName
		local build = view.build
		setBoard(view.bay, string.format("%s  ·  %s", name:upper(), if build then build.name:upper() else "EMPTY"))
	end
end

local function sendAll(player: Player)
	local list = {}
	for other in playerBay do
		local view = WorkshopService.view(other)
		if view then
			table.insert(list, view)
		end
	end
	remotes.events.Station:FireClient(player, { kind = "all", stations = list })
end

local function moveToBay(player: Player)
	local bay = playerBay[player]
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if bay and root and root:IsA("BasePart") then
		root.CFrame = WorkshopLayout.BAYS[bay] * CFrame.new(0, 3, -10)
	end
end

local function assign(player: Player)
	if playerBay[player] then
		return
	end
	for i = 1, WorkshopLayout.BAY_COUNT do
		if not bayOwner[i] then
			bayOwner[i] = player
			playerBay[player] = i
			player:SetAttribute("Bay", i)
			applyLook(i, player)
			moveToBay(player)
			WorkshopService.BayAssigned:Fire(player, i)
			sendAll(player)
			WorkshopService.broadcast(player)
			return
		end
	end
	-- More players than bays (server size is configured to the bay count):
	-- the player can still visit other bays.
	sendAll(player)
end

local function release(player: Player)
	local bay = playerBay[player]
	if bay then
		bayOwner[bay] = nil
		playerBay[player] = nil
		setBoard(bay, string.format("BAY %d  ·  OPEN", bay))
		applyLook(bay, nil)
		if remotes then
			remotes.events.Station:FireAllClients({ kind = "remove", userId = player.UserId, bay = bay })
		end
	end
end

function WorkshopService.init(remoteSet: any)
	remotes = remoteSet
	local _, bays = WorkshopBuilder.build()
	bayModels = bays
end

function WorkshopService.start()
	PlayerDataService.Loaded:Connect(function(player: Player)
		assign(player)
	end)
	PlayerDataService.Changed:Connect(function(player: Player, dirty: any)
		if dirty.activeBuild or dirty.builds then
			WorkshopService.broadcast(player)
		end
		local bay = playerBay[player]
		if dirty.workshop and bay then
			applyLook(bay, player)
		end
	end)
	Players.PlayerRemoving:Connect(release)
	-- Move characters to their bay when they spawn.
	local function hookCharacter(player: Player)
		player.CharacterAdded:Connect(function(character)
			character:WaitForChild("HumanoidRootPart", 5)
			task.defer(moveToBay, player)
		end)
	end
	Players.PlayerAdded:Connect(hookCharacter)
	for _, player in Players:GetPlayers() do
		hookCharacter(player)
	end
end

return WorkshopService
