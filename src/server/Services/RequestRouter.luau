--!strict
-- The single entry point for client requests (RemoteFunction "Request").
-- Every call is rate limited, the action must be on the whitelist below, the
-- payload must be a plain table of bounded size, and each handler validates
-- its own fields. Handlers return ok, reasonOrData; the client receives
-- { ok = boolean, reason = string?, data = any? }. Errors inside a handler
-- are caught and never leak server details.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Validate = require(Shared.Util.Validate)
local Progression = require(Shared.Data.Progression)

local Core = script.Parent.Parent.Core
local RateLimiter = require(Core.RateLimiter)
local Economy = require(Core.Economy)
local BuildOps = require(Core.BuildOps)
local Profile = require(Core.Profile)
local PlayerDataService = require(script.Parent.PlayerDataService)
local BuildService = require(script.Parent.BuildService)
local EngineService = require(script.Parent.EngineService)
local LeaderboardService = require(script.Parent.LeaderboardService)

local RequestRouter = {}

local limiter = RateLimiter.new(10, 25)

type Handler = (Player, { [string]: any }) -> (boolean, any)

local function withBuild(player: Player, fn: (ctx: any, build: any) -> (boolean, any)): (boolean, any)
	return PlayerDataService.run(player, function(ctx)
		local build = BuildOps.active(ctx)
		if not build then
			return false, "Select a build first."
		end
		return fn(ctx, build)
	end)
end

local function stoppedOrReason(player: Player): (boolean, string?)
	return EngineService.workAllowed(player)
end

local handlers: { [string]: Handler } = {
	GetProfile = function(player)
		local profile = PlayerDataService.get(player)
		if not profile then
			return false, "Your data is still loading."
		end
		return true, { profile = profile, serverTime = os.time(), jobs = BuildService.currentJob(player) }
	end,

	BuyEngine = function(player, p)
		return PlayerDataService.run(player, function(ctx)
			local ok, reason = Economy.buyEngine(ctx, p.engineId)
			if not ok then
				return false, reason
			end
			if #ctx.profile.buildOrder < Progression.MAX_BUILDS and stoppedOrReason(player) then
				BuildOps.create(ctx, p.engineId, nil)
			end
			return true, nil
		end)
	end,

	BuyPart = function(player, p)
		return PlayerDataService.run(player, function(ctx)
			local build = BuildOps.active(ctx)
			local engineId = if type(p.engineId) == "string" then p.engineId elseif build then build.engineId else nil
			return Economy.buyPart(ctx, p.partId, engineId)
		end)
	end,

	Install = function(player, p)
		return BuildService.install(player, p.slot, p.partId, p.autoBuy)
	end,
	Remove = function(player, p)
		return BuildService.remove(player, p.slot)
	end,
	AssembleStock = function(player)
		return BuildService.assembleStock(player)
	end,
	Teardown = function(player)
		return BuildService.teardown(player)
	end,
	CancelJobs = function(player)
		return BuildService.cancel(player)
	end,

	NewBuild = function(player, p)
		local ok, reason = stoppedOrReason(player)
		if not ok then
			return false, reason
		end
		return PlayerDataService.run(player, function(ctx)
			local created, result = BuildOps.create(ctx, p.engineId, p.name)
			return created, if created then result.id else result
		end)
	end,
	SelectBuild = function(player, p)
		local ok, reason = stoppedOrReason(player)
		if not ok then
			return false, reason
		end
		return PlayerDataService.run(player, function(ctx)
			return BuildOps.select(ctx, p.buildId)
		end)
	end,
	RenameBuild = function(player, p)
		return PlayerDataService.run(player, function(ctx)
			return BuildOps.rename(ctx, p.buildId, p.name)
		end)
	end,
	DuplicateBuild = function(player, p)
		local ok, reason = stoppedOrReason(player)
		if not ok then
			return false, reason
		end
		return PlayerDataService.run(player, function(ctx)
			local done, result = BuildOps.duplicate(ctx, p.buildId)
			return done, if done then result.id else result
		end)
	end,
	DeleteBuild = function(player, p)
		local profile = PlayerDataService.get(player)
		if profile and profile.activeBuild == p.buildId then
			local ok, reason = stoppedOrReason(player)
			if not ok then
				return false, reason
			end
		end
		return PlayerDataService.run(player, function(ctx)
			return BuildOps.delete(ctx, p.buildId)
		end)
	end,
	SetPrivate = function(player, p)
		return PlayerDataService.run(player, function(ctx)
			return BuildOps.setPrivate(ctx, p.buildId, p.private)
		end)
	end,
	Paint = function(player, p)
		return PlayerDataService.run(player, function(ctx)
			local build = BuildOps.active(ctx)
			if not build then
				return false, "Select a build first."
			end
			return BuildOps.paint(ctx, build.id, p.zone, p.color, p.finish)
		end)
	end,

	StartEngine = function(player)
		return EngineService.startEngine(player)
	end,
	StopEngine = function(player)
		return EngineService.stopEngine(player)
	end,
	Repair = function(player)
		return EngineService.repair(player)
	end,
	Rebuild = function(player)
		return EngineService.rebuild(player)
	end,
	RunDyno = function(player)
		return EngineService.runDyno(player)
	end,
	AbortDyno = function(player)
		return EngineService.abortDyno(player)
	end,
	GetDetails = function(player)
		return true, EngineService.details(player)
	end,

	TunePatch = function(player, p)
		local session = EngineService.session(player)
		if session and session.dyno then
			return false, "Tune changes are locked during a dyno run."
		end
		return withBuild(player, function(ctx, build)
			return BuildOps.patchTune(ctx, build, p.patch)
		end)
	end,
	SelectTune = function(player, p)
		local session = EngineService.session(player)
		if session and session.dyno then
			return false, "Tune changes are locked during a dyno run."
		end
		return withBuild(player, function(ctx, build)
			return BuildOps.selectTune(ctx, build, p.slot)
		end)
	end,
	RenameTune = function(player, p)
		return withBuild(player, function(ctx, build)
			return BuildOps.renameTune(ctx, build, p.slot, p.name)
		end)
	end,
	CopyTune = function(player, p)
		return withBuild(player, function(ctx, build)
			return BuildOps.copyTune(ctx, build, p.from, p.to)
		end)
	end,

	ClaimDaily = function(player)
		return PlayerDataService.run(player, function(ctx)
			return Economy.claimDaily(ctx)
		end)
	end,
	ClaimChallenge = function(player, p)
		return PlayerDataService.run(player, function(ctx)
			return Economy.claimChallenge(ctx, p.id)
		end)
	end,

	SetSettings = function(player, p)
		return PlayerDataService.run(player, function(ctx)
			local settings = ctx.profile.settings
			if p.fastInstall ~= nil then
				if type(p.fastInstall) ~= "boolean" then
					return false, "Invalid setting."
				end
				settings.fastInstall = p.fastInstall
			end
			if p.units ~= nil then
				if p.units ~= "Metric" and p.units ~= "Imperial" then
					return false, "Invalid units."
				end
				settings.units = p.units
			end
			for _, key in { "showHints", "reducedMotion" } do
				if p[key] ~= nil then
					if type(p[key]) ~= "boolean" then
						return false, "Invalid setting."
					end
					settings[key] = p[key]
				end
			end
			if p.volumes ~= nil then
				local ok = Validate.plainTable(p.volumes, #Profile.VOLUME_KEYS)
				if not ok then
					return false, "Invalid volumes."
				end
				for key, value in p.volumes do
					if not table.find(Profile.VOLUME_KEYS, key) or not Validate.number(value, 0, 1) then
						return false, "Invalid volume."
					end
				end
				for key, value in p.volumes do
					settings.volumes[key] = value
				end
			end
			ctx.dirty.settings = true
			return true, nil
		end)
	end,

	SetWorkshop = function(player, p)
		return PlayerDataService.run(player, function(ctx)
			return Economy.setWorkshop(ctx, p.key, p.value)
		end)
	end,

	GetLeaderboards = function()
		return true, LeaderboardService.snapshot()
	end,
}

RequestRouter.ACTIONS = {}
for action in handlers do
	table.insert(RequestRouter.ACTIONS, action)
end
table.sort(RequestRouter.ACTIONS)

local function respond(ok: boolean, value: any): { [string]: any }
	if ok then
		return { ok = true, data = value }
	end
	return { ok = false, reason = if type(value) == "string" then value else "Request failed." }
end

function RequestRouter.handle(player: Player, action: any, payload: any): { [string]: any }
	if type(action) ~= "string" or #action > 32 then
		return respond(false, "Invalid request.")
	end
	local handler = handlers[action]
	if not handler then
		return respond(false, "Unknown request.")
	end
	if not limiter:allow(player) then
		return respond(false, "Slow down a little.")
	end
	if payload == nil then
		payload = {}
	end
	local okPayload = Validate.plainTable(payload, 16)
	if not okPayload then
		return respond(false, "Invalid request data.")
	end
	local results = table.pack(pcall(handler, player, payload))
	if not results[1] then
		warn(string.format("[Request] %s from %d errored: %s", action, player.UserId, tostring(results[2])))
		return respond(false, "Something went wrong. Please try again.")
	end
	return respond(results[2] == true, results[3])
end

function RequestRouter.init(remoteSet: any)
	remoteSet.request.OnServerInvoke = RequestRouter.handle
end

function RequestRouter.start()
	Players.PlayerRemoving:Connect(function(player)
		limiter:forget(player)
	end)
end

return RequestRouter
