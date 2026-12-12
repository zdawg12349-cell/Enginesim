--!strict
-- Authoritative engine runtime. Each player's active build runs in a server
-- EngineSimulation; clients only send throttle/launch input and requests.
-- The server streams packed state (~12 Hz) and discrete events (pops, BOV,
-- start, failure...) to everyone for audio and animation, except private
-- builds, whose state goes to the owner only. Dyno runs drive the same
-- simulation, so the dyno, sound and animation always agree.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local BuildModel = require(Shared.Engine.BuildModel)
local EngineSimulation = require(Shared.Engine.EngineSimulation)
local Dyno = require(Shared.Engine.Dyno)
local StateCodec = require(Shared.Net.StateCodec)
local Progression = require(Shared.Data.Progression)
local Damage = require(Shared.Engine.Damage)
local Validate = require(Shared.Util.Validate)

local Core = script.Parent.Parent.Core
local BuildOps = require(Core.BuildOps)
local Economy = require(Core.Economy)
local RateLimiter = require(Core.RateLimiter)
local PlayerDataService = require(script.Parent.PlayerDataService)
local BuildService = require(script.Parent.BuildService)
local WorkshopService = require(script.Parent.WorkshopService)
local LeaderboardService = require(script.Parent.LeaderboardService)

local EngineService = {}

EngineService.BROADCAST_HZ = 12
EngineService.INPUT_TIMEOUT = 0.6
EngineService.PERSIST_SECONDS = 20

type Session = {
	player: Player,
	buildId: string,
	sim: any,
	throttle: number,
	launch: boolean,
	lastInput: number,
	dyno: any?,
	dynoTuneSlot: number,
	lastPersist: number,
	lastPhase: string?,
	pendingEvents: { any },
}

local remotes: any = nil
local sessions: { [Player]: Session } = {}
-- Per player, not per session: switching builds must not skip the cooldown.
local dynoCooldownUntil: { [Player]: number } = {}
local inputLimiter = RateLimiter.new(40, 60)

function EngineService.session(player: Player): Session?
	return sessions[player]
end

local function activeBuild(player: Player): any?
	local profile = PlayerDataService.get(player)
	if not profile or not profile.activeBuild then
		return nil
	end
	return profile.builds[profile.activeBuild]
end

local function isEngineActive(sim: any): boolean
	local s = sim.s
	return s.running or s.cranking or s.rpm > 1
end

-- Writes live condition (health, wear) back into the build.
local function persist(session: Session)
	session.lastPersist = os.clock()
	local player = session.player
	PlayerDataService.run(player, function(ctx)
		local build = BuildOps.get(ctx, session.buildId)
		if not build then
			return
		end
		local changed = math.abs((build.wear or 0) - session.sim.wear) > 0.01
		for key, value in session.sim.health do
			if build.health[key] ~= value then
				changed = true
			end
		end
		if changed then
			build.health = table.clone(session.sim.health)
			build.wear = session.sim.wear
			BuildOps.markBuild(ctx, build)
		end
	end)
end

-- Copies live condition into a profile without syncing (used while saving).
local function flushInto(profile: any, session: Session)
	local build = profile.builds[session.buildId]
	if build then
		build.health = table.clone(session.sim.health)
		build.wear = session.sim.wear
	end
end

-- Creates or refreshes the simulation for the player's active build.
local function refresh(player: Player)
	local build = activeBuild(player)
	local session = sessions[player]
	if not build then
		if session then
			persist(session)
			sessions[player] = nil
		end
		return
	end
	local spec = BuildModel.derive(build.engineId, build.installed)
	local tune = build.tunes[build.activeTune]
	if session and session.buildId == build.id then
		if isEngineActive(session.sim) then
			-- Only the tune can change while running (installs need a stopped engine).
			session.sim:setTune(tune)
		else
			session.sim:setBuild(spec, tune)
			session.sim:setHealth(build.health, build.wear)
			if not session.sim:isDamaged() then
				session.sim:repair()
			end
		end
		return
	end
	if session then
		session.sim:stop()
		persist(session)
	end
	local sim = EngineSimulation.new(spec, tune, { authoritative = true, health = build.health, wear = build.wear })
	sessions[player] = {
		player = player,
		buildId = build.id,
		sim = sim,
		throttle = 0,
		launch = false,
		lastInput = 0,
		dyno = nil,
		dynoTuneSlot = build.activeTune,
		lastPersist = os.clock(),
		lastPhase = nil,
		pendingEvents = {},
	}
end

--------------------------------------------------------------------------------
-- Commands
--------------------------------------------------------------------------------

-- Whether parts may be changed right now (used by BuildService).
function EngineService.workAllowed(player: Player): (boolean, string?)
	local session = sessions[player]
	if session then
		if session.dyno then
			return false, "Finish the dyno run first."
		end
		if isEngineActive(session.sim) then
			return false, "Stop the engine before working on it."
		end
	end
	return true, nil
end

function EngineService.startEngine(player: Player): (boolean, string?)
	local session = sessions[player]
	if not session then
		return false, "No build selected."
	end
	if session.dyno then
		return false, "The dyno is controlling the engine."
	end
	if BuildService.hasWork(player) then
		return false, "Wait for the installation work to finish."
	end
	local ok, reason = session.sim:start()
	if not ok then
		return false, reason
	end
	PlayerDataService.run(player, function(ctx)
		Economy.stat(ctx, "starts", 1)
		Economy.progress(ctx, "start", 1)
	end)
	return true, nil
end

function EngineService.stopEngine(player: Player): (boolean, string?)
	local session = sessions[player]
	if not session then
		return false, "No build selected."
	end
	if session.dyno then
		return false, "Abort the dyno run to stop the engine."
	end
	session.sim:stop()
	session.throttle = 0
	persist(session)
	return true, nil
end

local function requireStopped(player: Player): (boolean, string?)
	local session = sessions[player]
	if session and (session.dyno or isEngineActive(session.sim)) then
		return false, "Stop the engine first."
	end
	return true, nil
end

function EngineService.repair(player: Player): (boolean, string?)
	local ok, reason = requireStopped(player)
	if not ok then
		return false, reason
	end
	local session = sessions[player]
	if session then
		persist(session)
	end
	local done, why = PlayerDataService.run(player, function(ctx)
		local build = BuildOps.active(ctx)
		if not build then
			return false, "No build selected."
		end
		return BuildOps.repair(ctx, build)
	end)
	if done and session then
		session.sim:repair()
		persist(session)
	end
	return done, why
end

function EngineService.rebuild(player: Player): (boolean, string?)
	local ok, reason = requireStopped(player)
	if not ok then
		return false, reason
	end
	local session = sessions[player]
	if session then
		persist(session)
	end
	local done, why = PlayerDataService.run(player, function(ctx)
		local build = BuildOps.active(ctx)
		if not build then
			return false, "No build selected."
		end
		return BuildOps.rebuild(ctx, build)
	end)
	if done and session then
		session.sim.wear = 0
	end
	return done, why
end

-- Validated throttle stream from the owner.
local function onInput(player: Player, throttle: any, launch: any)
	if not inputLimiter:allow(player) then
		return
	end
	local session = sessions[player]
	if not session or session.dyno then
		return
	end
	local ok = Validate.number(throttle, 0, 1)
	if not ok then
		return
	end
	session.throttle = throttle
	session.launch = launch == true
	session.lastInput = os.clock()
end

--------------------------------------------------------------------------------
-- Dyno
--------------------------------------------------------------------------------

local function fireDyno(session: Session, message: { [string]: any })
	local build = activeBuild(session.player)
	message.userId = session.player.UserId
	if build and not build.private then
		remotes.events.Dyno:FireAllClients(message)
	else
		remotes.events.Dyno:FireClient(session.player, message)
	end
end

function EngineService.runDyno(player: Player): (boolean, string?)
	local session = sessions[player]
	local build = activeBuild(player)
	if not session or not build then
		return false, "No build selected."
	end
	if session.dyno then
		return false, "A dyno run is already in progress."
	end
	if BuildService.hasWork(player) then
		return false, "Wait for the installation work to finish."
	end
	if not session.sim.spec.canStart then
		return false, session.sim.spec.blockers[1] or "The engine is not fully assembled."
	end
	if session.sim.s.failed then
		return false, "The engine is broken. Repair it first."
	end
	local wait = (dynoCooldownUntil[player] or 0) - os.clock()
	if wait > 0 then
		return false, string.format("The dyno is cooling down (%d s).", math.ceil(wait))
	end
	session.throttle = 0
	session.dyno = Dyno.new(session.sim)
	session.dynoTuneSlot = build.activeTune
	session.lastPhase = nil
	fireDyno(session, {
		kind = "start",
		startRpm = session.dyno.startRpm,
		endRpm = session.dyno.endRpm,
		redline = session.sim.spec.engine.redline,
	})
	return true, nil
end

function EngineService.abortDyno(player: Player): (boolean, string?)
	local session = sessions[player]
	if not session or not session.dyno then
		return false, "No dyno run in progress."
	end
	Dyno.abort(session.dyno, "Run aborted.")
	return true, nil
end

local function finishDyno(session: Session)
	local run = session.dyno
	session.dyno = nil
	dynoCooldownUntil[session.player] = os.clock() + Progression.DYNO_COOLDOWN
	session.sim.thermalScale = 1
	local result = run.result
	local player = session.player
	persist(session)
	local summary = nil
	local reward = 0
	if result.valid then
		PlayerDataService.run(player, function(ctx)
			local build = BuildOps.get(ctx, session.buildId)
			if not build then
				return
			end
			local label = build.tuneNames[session.dynoTuneSlot] or "Run"
			summary = BuildOps.summarize(result, session.dynoTuneSlot, ctx.now, label)
			reward = Economy.dynoPayout(ctx, build, result)
			summary.reward = reward
			BuildOps.recordResult(ctx, build, summary)
		end)
		LeaderboardService.submit(player, result)
	end
	fireDyno(session, {
		kind = "result",
		valid = result.valid,
		reason = result.invalidReason,
		summary = summary,
		reward = reward,
		damageTaken = result.damageTaken,
		failure = result.failure,
	})
end

local function stepDyno(session: Session, dt: number)
	local run = session.dyno
	Dyno.update(run, dt)
	local samples = Dyno.takeNewSamples(run)
	if run.phase ~= session.lastPhase or #samples > 0 then
		session.lastPhase = run.phase
		fireDyno(session, { kind = "progress", phase = run.phase, target = run.target, samples = samples })
	end
	if run.phase == "Done" or run.phase == "Aborted" then
		finishDyno(session)
	end
end

--------------------------------------------------------------------------------
-- Stepping and replication
--------------------------------------------------------------------------------

local function handleEvents(session: Session)
	local events = session.sim:drainEvents()
	for _, event in events do
		table.insert(session.pendingEvents, event)
		if event.t == "Failure" or (event.t == "Stall" and session.sim.s.failed) then
			local message = session.sim.s.failure or "The engine failed."
			PlayerDataService.notify(session.player, "Failure", message)
			PlayerDataService.run(session.player, function(ctx)
				Economy.stat(ctx, "failures", 1)
			end)
			persist(session)
		end
	end
	if #session.pendingEvents > 64 then
		-- Keep the newest events; older cosmetic ones are not worth sending.
		local trimmed = table.move(session.pendingEvents, #session.pendingEvents - 63, #session.pendingEvents, 1, {})
		session.pendingEvents = trimmed
	end
end

local function step(dt: number)
	local now = os.clock()
	for _, session in sessions do
		if session.dyno then
			stepDyno(session, dt)
		else
			local sim = session.sim
			if isEngineActive(sim) then
				if now - session.lastInput > EngineService.INPUT_TIMEOUT then
					session.throttle = 0
					session.launch = false
				end
				sim:update(dt, { throttle = session.throttle, launch = session.launch })
			else
				sim:restCool(dt)
			end
		end
		handleEvents(session)
		if now - session.lastPersist > EngineService.PERSIST_SECONDS and isEngineActive(session.sim) then
			persist(session)
		end
	end
end

local function broadcast()
	local public = {}
	local publicEvents = {}
	for player, session in sessions do
		local sim = session.sim
		local build = activeBuild(player)
		local active = isEngineActive(sim) or session.dyno ~= nil
		local events = session.pendingEvents
		session.pendingEvents = {}
		if active or #events > 0 then
			local entry = { userId = player.UserId, snap = sim:snapshot() }
			if build and build.private then
				remotes.unreliable.EngineState:FireClient(player, StateCodec.encode({ entry }))
				if #events > 0 then
					remotes.events.EngineEvents:FireClient(player, { { userId = player.UserId, events = events } })
				end
			else
				table.insert(public, entry)
				if #events > 0 then
					table.insert(publicEvents, { userId = player.UserId, events = events })
				end
			end
		end
	end
	if #public > 0 then
		remotes.unreliable.EngineState:FireAllClients(StateCodec.encode(public))
	end
	if #publicEvents > 0 then
		remotes.events.EngineEvents:FireAllClients(publicEvents)
	end
end

-- Full live detail for the owner's UI (warnings, health, damage causes).
function EngineService.details(player: Player): { [string]: any }?
	local session = sessions[player]
	if not session then
		return nil
	end
	local sim = session.sim
	local causes = table.clone(sim.damageCause)
	local names = {}
	for _, key in Damage.COMPONENTS do
		names[key] = Damage.componentName(sim.spec.engine, key)
	end
	return {
		health = sim.health,
		wear = sim.wear,
		warnings = sim:activeWarnings(),
		causes = causes,
		componentNames = names,
		failed = sim.s.failed,
		failure = sim.s.failure,
		dyno = session.dyno ~= nil,
	}
end

function EngineService.init(remoteSet: any)
	remotes = remoteSet
end

function EngineService.start()
	BuildService.setBusyCheck(EngineService.workAllowed)
	PlayerDataService.Loaded:Connect(function(player: Player)
		refresh(player)
	end)
	PlayerDataService.Changed:Connect(function(player: Player, dirty: any)
		local profile = PlayerDataService.get(player)
		local session = sessions[player]
		if not profile then
			return
		end
		if dirty.activeBuild or (dirty.builds and (not session or dirty.builds[session.buildId])) then
			refresh(player)
		end
	end)
	PlayerDataService.BeforeSave:Connect(function(player: Player, profile: any)
		local session = sessions[player]
		if session then
			flushInto(profile, session)
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		-- The final save may run before or after this handler; write the live
		-- condition into the profile now so either order keeps it.
		local session = sessions[player]
		local profile = PlayerDataService.get(player)
		if session and profile then
			flushInto(profile, session)
		end
		sessions[player] = nil
		dynoCooldownUntil[player] = nil
		inputLimiter:forget(player)
	end)
	remotes.unreliable.EngineInput.OnServerEvent:Connect(onInput)
	RunService.Heartbeat:Connect(function(dt)
		step(math.min(dt, 0.1))
	end)
	task.spawn(function()
		local interval = 1 / EngineService.BROADCAST_HZ
		while true do
			task.wait(interval)
			broadcast()
		end
	end)
	-- Owner detail panel (health, warnings) at 2 Hz.
	task.spawn(function()
		while true do
			task.wait(0.5)
			for player, session in sessions do
				if isEngineActive(session.sim) or session.dyno then
					remotes.events.Profile:FireClient(player, { kind = "engine", data = EngineService.details(player) })
				end
			end
		end
	end)
	-- Engine state changes are visible to other players' stations.
	WorkshopService.BayAssigned:Connect(function(player: Player)
		refresh(player)
	end)
end

return EngineService
