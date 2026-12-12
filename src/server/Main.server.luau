--!strict
-- Server bootstrap: creates the remotes, then initialises and starts every
-- service in dependency order.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared.Net.Net)
local WorkshopLayout = require(Shared.Data.WorkshopLayout)

local Services = script.Parent.Services
local PlayerDataService = require(Services.PlayerDataService)
local WorkshopService = require(Services.WorkshopService)
local LeaderboardService = require(Services.LeaderboardService)
local BuildService = require(Services.BuildService)
local EngineService = require(Services.EngineService)
local RequestRouter = require(Services.RequestRouter)

-- One bay per player.
pcall(function()
	(Players :: any).MaxPlayers = WorkshopLayout.BAY_COUNT
end)

local remotes = Net.server()

local order: { any } = {
	PlayerDataService,
	WorkshopService,
	LeaderboardService,
	BuildService,
	EngineService,
	RequestRouter,
}

for _, service in order do
	service.init(remotes)
end
-- Start everything that listens for players before players are processed.
for i = #order, 1, -1 do
	order[i].start()
end
