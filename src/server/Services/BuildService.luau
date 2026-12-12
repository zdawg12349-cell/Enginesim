--!strict
-- Timed part installation. Installing or removing a part is a server-timed
-- job: the client plays the animated install (positioning, bolts, torque
-- sequence) over the job's duration while the server waits, then the server
-- re-validates and applies the change. Jobs queue up (e.g. "assemble stock"),
-- and fast-install mode shortens every job.

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

local Core = script.Parent.Parent.Core
local BuildOps = require(Core.BuildOps)
local PlayerDataService = require(script.Parent.PlayerDataService)
local WorkshopService = require(script.Parent.WorkshopService)

local BuildService = {}

BuildService.MAX_QUEUE = 30

type Plan = BuildOps.Plan
type Job = { plan: Plan, startedAt: number, endsAt: number }
type State = { queue: { Plan }, current: Job? }

local remotes: any = nil
local states: { [Player]: State } = {}
-- Returns ok, reason: whether the player's engine allows work right now.
local busyCheck: ((Player) -> (boolean, string?))? = nil

function BuildService.setBusyCheck(fn: (Player) -> (boolean, string?))
	busyCheck = fn
end

local function serverNow(): number
	return Workspace:GetServerTimeNow()
end

local function stateOf(player: Player): State
	local state = states[player]
	if not state then
		state = { queue = {}, current = nil }
		states[player] = state
	end
	return state
end

function BuildService.hasWork(player: Player): boolean
	local state = states[player]
	return state ~= nil and (state.current ~= nil or #state.queue > 0)
end

local function planView(plan: Plan): { [string]: any }
	return {
		action = plan.action,
		slot = plan.slot,
		partId = plan.partId,
		replacing = plan.replacing,
		duration = plan.duration,
	}
end

-- Current job as seen by every client (for the install animation).
function BuildService.currentJob(player: Player): { [string]: any }?
	local state = states[player]
	local job = state and state.current
	if not job then
		return nil
	end
	local view = planView(job.plan)
	view.startedAt = job.startedAt
	view.endsAt = job.endsAt
	return view
end

local function sendJobs(player: Player)
	local state = stateOf(player)
	local queued = {}
	for _, plan in state.queue do
		table.insert(queued, planView(plan))
	end
	remotes.events.Profile:FireClient(player, {
		kind = "jobs",
		data = { current = BuildService.currentJob(player), queued = queued },
	})
end

local function startNext(player: Player)
	local state = stateOf(player)
	if state.current or #state.queue == 0 then
		return
	end
	local plan = table.remove(state.queue, 1) :: Plan
	local now = serverNow()
	state.current = { plan = plan, startedAt = now, endsAt = now + plan.duration }
	sendJobs(player)
	WorkshopService.broadcast(player)
end

-- Installed parts after all queued jobs complete.
local function projected(player: Player, build: any): { [string]: string }
	local installed = table.clone(build.installed)
	local state = stateOf(player)
	if state.current then
		BuildOps.project(installed, state.current.plan)
	end
	for _, plan in state.queue do
		BuildOps.project(installed, plan)
	end
	return installed
end

local function guard(player: Player): (boolean, string?)
	if busyCheck then
		return busyCheck(player)
	end
	return true, nil
end

local function enqueue(player: Player, plans: { Plan }): (boolean, string?)
	local state = stateOf(player)
	if #state.queue + #plans > BuildService.MAX_QUEUE then
		return false, "Too many jobs queued. Wait for the current work to finish."
	end
	for _, plan in plans do
		table.insert(state.queue, plan)
	end
	startNext(player)
	sendJobs(player)
	return true, nil
end

function BuildService.install(player: Player, slot: any, partId: any, autoBuy: any): (boolean, string?)
	local ok, reason = guard(player)
	if not ok then
		return false, reason
	end
	-- Check capacity before planning: planning may buy the part.
	if #stateOf(player).queue >= BuildService.MAX_QUEUE then
		return false, "Too many jobs queued. Wait for the current work to finish."
	end
	return PlayerDataService.run(player, function(ctx)
		local build = BuildOps.active(ctx)
		if not build then
			return false, "Select a build first."
		end
		local planned, plan = BuildOps.planInstall(ctx, build, projected(player, build), slot, partId, autoBuy == true)
		if not planned then
			return false, plan
		end
		return enqueue(player, { plan })
	end)
end

function BuildService.remove(player: Player, slot: any): (boolean, string?)
	local ok, reason = guard(player)
	if not ok then
		return false, reason
	end
	return PlayerDataService.run(player, function(ctx)
		local build = BuildOps.active(ctx)
		if not build then
			return false, "Select a build first."
		end
		local planned, plan = BuildOps.planRemove(ctx, build, projected(player, build), slot)
		if not planned then
			return false, plan
		end
		return enqueue(player, { plan })
	end)
end

-- Queues every missing factory part in assembly order.
function BuildService.assembleStock(player: Player): (boolean, string?)
	local ok, reason = guard(player)
	if not ok then
		return false, reason
	end
	return PlayerDataService.run(player, function(ctx)
		local build = BuildOps.active(ctx)
		if not build then
			return false, "Select a build first."
		end
		local view = projected(player, build)
		local plans = {}
		for _, item in BuildOps.stockOrder(ctx, build, view) do
			local planned, plan = BuildOps.planInstall(ctx, build, view, item.slot, item.partId, false)
			if planned then
				BuildOps.project(view, plan)
				table.insert(plans, plan)
			end
		end
		if #plans == 0 then
			return false, "Every slot with a factory part is already filled."
		end
		return enqueue(player, plans)
	end)
end

-- Queues removal of everything down to the bare block.
function BuildService.teardown(player: Player): (boolean, string?)
	local ok, reason = guard(player)
	if not ok then
		return false, reason
	end
	return PlayerDataService.run(player, function(ctx)
		local build = BuildOps.active(ctx)
		if not build then
			return false, "Select a build first."
		end
		local view = projected(player, build)
		local plans = {}
		for _, slot in BuildOps.teardownOrder(build, view) do
			local planned, plan = BuildOps.planRemove(ctx, build, view, slot)
			if planned then
				BuildOps.project(view, plan)
				table.insert(plans, plan)
			end
		end
		if #plans == 0 then
			return false, "Only the bare block is left."
		end
		return enqueue(player, plans)
	end)
end

-- Cancels queued jobs and the job in progress (bought parts stay owned).
function BuildService.cancel(player: Player): (boolean, string?)
	local state = states[player]
	if not state or (not state.current and #state.queue == 0) then
		return false, "No work in progress."
	end
	state.queue = {}
	state.current = nil
	sendJobs(player)
	WorkshopService.broadcast(player)
	return true, nil
end

local function complete(player: Player)
	local state = states[player]
	local job = state and state.current
	if not state or not job then
		return
	end
	state.current = nil
	local ok, reason = PlayerDataService.run(player, function(ctx)
		return BuildOps.applyPlan(ctx, job.plan)
	end)
	if not ok then
		PlayerDataService.notify(player, "Error", "Could not finish the job: " .. tostring(reason))
		-- Later jobs probably depended on this one.
		state.queue = {}
	end
	startNext(player)
	sendJobs(player)
	WorkshopService.broadcast(player)
end

function BuildService.init(remoteSet: any)
	remotes = remoteSet
end

function BuildService.start()
	WorkshopService.setJobProvider(BuildService.currentJob)
	PlayerDataService.Changed:Connect(function(player: Player, dirty: any)
		-- Switching or deleting the build cancels its pending work.
		if dirty.activeBuild or dirty.buildOrder then
			local state = states[player]
			local profile = PlayerDataService.get(player)
			if state and profile then
				local job = state.current
				local plan = if job then job.plan else state.queue[1]
				if plan and plan.buildId ~= profile.activeBuild then
					state.queue = {}
					state.current = nil
					sendJobs(player)
				end
			end
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		states[player] = nil
	end)
	task.spawn(function()
		while true do
			task.wait(0.05)
			local now = serverNow()
			for player, state in states do
				local job = state.current
				if job and now >= job.endsAt then
					complete(player)
				end
			end
		end
	end)
end

return BuildService
