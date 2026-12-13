--!strict
-- Client bootstrap: connects the server streams to the client state, then
-- runs the stations (engine models, install animation), effects, audio,
-- camera, input and interface every frame.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared.Net.Net)

local Client = script.Parent
local App = require(Client.Core.App)
local Interface = require(Client.UI.Interface)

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

-- Touch controls (throttle pedal, launch button) on touch-first devices;
-- keyboards and gamepads drive the engine directly.
local interface = Interface.new({
	app = app,
	parent = app.playerGui,
	touch = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled,
})
app:onStep(interface.step)

RunService:BindToRenderStep("EngineWorkshop", Enum.RenderPriority.Camera.Value + 1, function(dt: number)
	app:step(dt)
end)
