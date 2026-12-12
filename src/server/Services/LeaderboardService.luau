--!strict
-- Global leaderboards: Overall, Naturally Aspirated, Stock Block and Diesel.
-- Only results produced by the server's own dyno simulation are submitted,
-- so clients cannot post numbers. Each entry stores the player's best power
-- and the engine that made it, packed into one OrderedDataStore integer:
--   value = floor(hp * 10) * 32 + engineIndex
-- Studio uses separate "_STUDIO" boards.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local DataStoreService = game:GetService("DataStoreService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local EngineDefinitions = require(Shared.Data.EngineDefinitions)
local Validate = require(Shared.Util.Validate)

local LeaderboardService = {}

LeaderboardService.BOARDS = { "Overall", "NA", "StockBlock", "Diesel" }
LeaderboardService.BOARD_NAMES = {
	Overall = "Overall Power",
	NA = "Naturally Aspirated",
	StockBlock = "Stock Block",
	Diesel = "Diesel",
}
LeaderboardService.TOP_COUNT = 50
LeaderboardService.REFRESH_SECONDS = 60
LeaderboardService.MAX_PLAUSIBLE_HP = 5000

local remotes: any = nil
local stores: { [string]: any } = {}
local cache: { [string]: { any } } = {}
local nameCache: { [number]: string } = {}

local function suffix(): string
	return if RunService:IsStudio() then "_STUDIO" else ""
end

function LeaderboardService.encode(hp: number, engineId: string): number
	local index = 0
	for i, engine in EngineDefinitions.list do
		if engine.id == engineId then
			index = i
		end
	end
	return math.floor(hp * 10) * 32 + index
end

function LeaderboardService.decode(value: number): (number, string?)
	local index = value % 32
	local hp = (value - index) / 32 / 10
	local engine = EngineDefinitions.list[index]
	return hp, engine and engine.id
end

-- Boards a result qualifies for.
function LeaderboardService.boardsFor(result: any): { string }
	local list = { "Overall" }
	if result.naturallyAspirated then
		table.insert(list, "NA")
	end
	if result.stockBlock then
		table.insert(list, "StockBlock")
	end
	if result.diesel then
		table.insert(list, "Diesel")
	end
	return list
end

function LeaderboardService.submit(player: Player, result: any)
	if not result.valid or not Validate.finite(result.peakHp) then
		return
	end
	if result.peakHp <= 0 or result.peakHp > LeaderboardService.MAX_PLAUSIBLE_HP then
		return
	end
	local value = LeaderboardService.encode(result.peakHp, result.engineId)
	local key = tostring(player.UserId)
	for _, board in LeaderboardService.boardsFor(result) do
		local store = stores[board]
		if store then
			task.spawn(function()
				local ok, err = pcall(function()
					store:UpdateAsync(key, function(old: any): any
						if type(old) == "number" and old >= value then
							return nil
						end
						return value
					end)
				end)
				if not ok then
					warn("[Leaderboard] submit failed: " .. tostring(err))
				end
			end)
		end
	end
end

local function nameOf(userId: number): string
	local cached = nameCache[userId]
	if cached then
		return cached
	end
	local player = Players:GetPlayerByUserId(userId)
	if player then
		nameCache[userId] = player.DisplayName
		return player.DisplayName
	end
	local ok, name = pcall(function()
		return Players:GetNameFromUserIdAsync(userId)
	end)
	local result = if ok and type(name) == "string" then name else ("Player " .. userId)
	nameCache[userId] = result
	return result
end

local function refresh()
	for _, board in LeaderboardService.BOARDS do
		local store = stores[board]
		if store then
			local ok, page = pcall(function()
				return store:GetSortedAsync(false, LeaderboardService.TOP_COUNT):GetCurrentPage()
			end)
			if ok and type(page) == "table" then
				local list = {}
				for rank, entry in page do
					local userId = tonumber(entry.key)
					if userId and type(entry.value) == "number" then
						local hp, engineId = LeaderboardService.decode(entry.value)
						local engine = engineId and EngineDefinitions.byId[engineId]
						table.insert(list, {
							rank = rank,
							userId = userId,
							name = nameOf(userId),
							hp = hp,
							engine = if engine then engine.name else "?",
						})
					end
				end
				cache[board] = list
			elseif not ok then
				warn("[Leaderboard] refresh failed: " .. tostring(page))
			end
		end
	end
	if remotes then
		remotes.events.Leaderboards:FireAllClients(LeaderboardService.snapshot())
	end
end

function LeaderboardService.snapshot(): { [string]: any }
	return { boards = cache, names = LeaderboardService.BOARD_NAMES, order = LeaderboardService.BOARDS }
end

function LeaderboardService.init(remoteSet: any)
	remotes = remoteSet
	for _, board in LeaderboardService.BOARDS do
		local ok, store = pcall(function()
			return DataStoreService:GetOrderedDataStore("Leaderboard_" .. board .. "_v1" .. suffix())
		end)
		if ok then
			stores[board] = store
		else
			warn("[Leaderboard] unavailable: " .. tostring(store))
		end
		cache[board] = {}
	end
end

function LeaderboardService.start()
	task.spawn(function()
		while true do
			refresh()
			task.wait(LeaderboardService.REFRESH_SECONDS)
		end
	end)
end

return LeaderboardService
