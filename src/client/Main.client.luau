--!strict
-- Client bootstrap: connects the server streams to the client state, then
-- runs the stations (engine models, install animation), effects, audio,
-- camera, input and interface every frame.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared.Net.Net)

local Client = script.Parent
local App = require(Client.Core.App)

local player = Players.LocalPlayer
local remotes = Net.client()

local folder = Instance.new("Folder")
folder.Name = "ClientStations"
folder.Parent = Workspace

local app = App.new({
	player = player,
	remotes = remotes,
	parent = folder,
	camera = Workspace.CurrentCamera,
	playerGui = player:WaitForChild("PlayerGui") :: PlayerGui,
	serverNow = function()
		return Workspace:GetServerTimeNow()
	end,
	isStudio = RunService:IsStudio(),
})

app:connect()
app:start()

RunService:BindToRenderStep("EngineWorkshop", Enum.RenderPriority.Camera.Value + 1, function(dt: number)
	app:step(dt)
end)
