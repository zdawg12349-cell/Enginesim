--!nocheck
-- Client core: the state mirror (profile patches, stations, jobs, dyno
-- runs), the request wrapper, the telemetry feed (smoothing, extrapolation,
-- local prediction), the throttle pedal logic, the station controller and
-- the pure parts of the camera and effects controllers.

local roblox = require("@lune/roblox")
local Vector3 = roblox.Vector3
local Instance = roblox.Instance
local T = require("../TestLib")
local F = require("../Fixtures")
local expect = T.expect
local Harness = F.Harness

local req = Harness.newRequire(F.game)
local function client(path: string): any
	return req(Harness.find(F.game, "StarterPlayer/StarterPlayerScripts/Client/" .. path))
end
local function server(path: string): any
	return req(Harness.find(F.game, "ServerScriptService/Server/Core/" .. path))
end
local function shared(path: string): any
	return req(Harness.find(F.game, "ReplicatedStorage/Shared/" .. path))
end

local ClientState = client("Core/ClientState")
local Remote = client("Core/Remote")
local TelemetryFeed = client("Core/TelemetryFeed")
local InputController = client("Controllers/InputController")
local StationController = client("Controllers/StationController")
local CameraController = client("Controllers/CameraController")
local EffectsController = client("Controllers/EffectsController")
local Profile = server("Profile")
local BuildOps = server("BuildOps")
local Context = server("Context")
local Economy = server("Economy")
local StateCodec = shared("Net/StateCodec")
local BuildModel = shared("Engine/BuildModel")
local Ecu = shared("Engine/Ecu")
local EngineSimulation = shared("Engine/EngineSimulation")
local PartCatalog = shared("Data/PartCatalog")
local EngineDefinitions = shared("Data/EngineDefinitions")
local Compatibility = shared("Engine/Compatibility")

local NOW = 1_800_000_000
local ME = 1001
local OTHER = 2002

local workspace = F.game:GetService("Workspace")
local container = Instance.new("Folder")
container.Name = "ClientCoreTest"
container.Parent = workspace

local function clock()
	return NOW
end

local function profileWithBuild(engineId: string?): any
	local profile = Profile.sanitize(nil, NOW)
	local ctx = Context.new(profile, NOW)
	if engineId and engineId ~= "i4_na_20" then
		profile.money = 1e9
		profile.ownedEngines[engineId] = true
	end
	BuildOps.create(ctx, engineId or "i4_na_20", nil)
	return profile
end

local function stockBuild(profile: any): any
	local build = profile.builds[profile.activeBuild]
	build.installed = table.clone(EngineDefinitions.byId[build.engineId].stock)
	return build
end

T.suite("client_core")

------------------------------------------------------------------------------
-- ClientState
------------------------------------------------------------------------------

T.it("applies a full profile, then section and build patches", function()
	local state = ClientState.new(ME, clock)
	local changes = {}
	state.Changed:Connect(function(sections, builds)
		table.insert(changes, { sections = sections, builds = builds })
	end)
	local profile = profileWithBuild()
	local firstId = profile.activeBuild
	state:applyProfile({ kind = "full", data = profile, serverTime = NOW + 5 })
	expect.truthy(state:isLoaded(), "loaded")
	expect.equal(state:serverNow(), NOW + 5, "server clock offset")
	expect.equal(#changes, 1, "one change for the full profile")
	expect.truthy(changes[1].sections.money and changes[1].builds[firstId], "full marks everything")
	expect.equal(state:activeBuild().id, firstId, "active build")

	state:applyProfile({ kind = "patch", data = { money = 1234 }, serverTime = NOW + 5 })
	expect.equal(state:money(), 1234, "money patched")
	expect.truthy(changes[2].sections.money and next(changes[2].builds) == nil, "money only")

	local renamed = table.clone(profile.builds[firstId])
	renamed.name = "Renamed"
	state:applyProfile({ kind = "patch", data = { builds = { [firstId] = renamed } } })
	expect.equal(state:activeBuild().name, "Renamed", "build replaced")
	expect.truthy(changes[3].builds[firstId], "build id reported")

	-- Deleting the active build: builds[id] = false and activeBuild = false.
	state:applyProfile({
		kind = "patch",
		data = { builds = { [firstId] = false }, activeBuild = false, buildOrder = {} },
	})
	expect.equal(state:activeBuild(), nil, "no active build")
	expect.equal(state.profile.builds[firstId], nil, "build removed")
	expect.equal(#state:buildList(), 0, "build list empty")
end)

T.it("ignores malformed messages and patches before the profile", function()
	local state = ClientState.new(ME, clock)
	state:applyProfile(nil)
	state:applyProfile({ kind = "patch", data = { money = 5 } })
	state:applyProfile({ kind = "full", data = "nope" })
	state:applyStation("bad")
	state:applyStation({ kind = "update", station = { userId = "x" } })
	state:applyDyno({ kind = "start" })
	expect.falsy(state:isLoaded(), "still unloaded")
	expect.equal(next(state.stations), nil, "no stations")
end)

T.it("tracks the job queue, engine details, stations and toasts", function()
	local state = ClientState.new(ME, clock)
	local jobs, details, toasts, stationEvents = 0, 0, {}, {}
	state.JobsChanged:Connect(function()
		jobs += 1
	end)
	state.EngineChanged:Connect(function()
		details += 1
	end)
	state.Notified:Connect(function(kind, text)
		table.insert(toasts, kind .. ":" .. text)
	end)
	state.StationChanged:Connect(function(userId, view)
		table.insert(stationEvents, { userId, view ~= nil })
	end)
	state:applyProfile({
		kind = "jobs",
		data = { current = { action = "Install", slot = "Turbo" }, queued = { { action = "Remove" } } },
	})
	expect.equal(jobs, 1, "jobs signal")
	expect.truthy(state:busy(), "busy with work")
	state:applyProfile({ kind = "jobs", data = { current = nil, queued = {} } })
	expect.falsy(state:busy(), "idle")
	state:applyProfile({ kind = "engine", data = { health = {}, warnings = { "Knock" } } })
	expect.equal(details, 1, "engine details")
	expect.equal(state.engine.warnings[1], "Knock", "details stored")
	state:applyNotify({ kind = "Purchase", text = "Bought" })
	state:applyNotify({ text = 5 })
	expect.equal(#toasts, 1, "only valid toasts")
	expect.equal(toasts[1], "Purchase:Bought", "toast text")

	state:applyStation({
		kind = "all",
		stations = { { userId = ME, bay = 1 }, { userId = OTHER, bay = 2 } },
	})
	expect.truthy(state:ownStation() and state:station(OTHER), "both stations")
	state:applyStation({ kind = "all", stations = { { userId = OTHER, bay = 2 } } })
	expect.equal(state:ownStation(), nil, "a station missing from 'all' is removed")
	state:applyStation({ kind = "remove", userId = OTHER, bay = 2 })
	expect.equal(state:station(OTHER), nil, "removed")
	local last = stationEvents[#stationEvents]
	expect.truthy(last[1] == OTHER and last[2] == false, "removal reported")
end)

T.it("collects the own dyno run and leaves other players' runs alone", function()
	local state = ClientState.new(ME, clock)
	local seen = 0
	state.DynoMessage:Connect(function()
		seen += 1
	end)
	state:applyDyno({ userId = OTHER, kind = "start", startRpm = 1000, endRpm = 7000, redline = 7000 })
	expect.equal(state.dyno, nil, "other run not tracked as own")
	state:applyDyno({ userId = ME, kind = "start", startRpm = 1500, endRpm = 7200, redline = 7000 })
	expect.truthy(state.dyno and state.dyno.active, "own run started")
	state:applyDyno({
		userId = ME,
		kind = "progress",
		phase = "Sweep",
		target = 3000,
		samples = { { rpm = 2000, torque = 150 }, { rpm = 2100, torque = 152 } },
	})
	expect.equal(state.dyno.phase, "Sweep", "phase")
	expect.equal(#state.dyno.samples, 2, "samples appended")
	state:applyDyno({ userId = ME, kind = "result", valid = true, summary = { peakHp = 140 } })
	expect.equal(state.dyno, nil, "run finished")
	expect.equal(state.lastDyno.result.summary.peakHp, 140, "result kept")
	expect.equal(seen, 4, "every message forwarded")
end)

T.it("mirrors the server's part ownership and prices exactly", function()
	local profile = profileWithBuild()
	local ctx = Context.new(profile, NOW)
	profile.money = 1e9
	-- Buy a handful of parts the server way.
	local bought = 0
	for _, part in PartCatalog.list do
		if bought >= 6 then
			break
		end
		if Compatibility.fitsEngine(part, EngineDefinitions.byId.i4_na_20) and part.price > 0 then
			if Economy.buyPart(ctx, part.id, "i4_na_20") then
				bought += 1
			end
		end
	end
	expect.greater(bought, 0, "bought parts")
	local state = ClientState.new(ME, clock)
	state:applyProfile({ kind = "full", data = profile })
	local mismatches = 0
	for _, engineId in { "i4_na_20", "v12_shogun", "d6_30" } do
		local engine = EngineDefinitions.byId[engineId]
		for _, part in PartCatalog.list do
			if state:ownsPart(part.id, engineId) ~= Profile.ownsPart(profile, part.id, engineId) then
				mismatches += 1
			end
			if state:partPrice(part.id, engineId) ~= PartCatalog.priceFor(part, engine) then
				mismatches += 1
			end
		end
	end
	expect.equal(mismatches, 0, "client ownership and prices match the server")
	expect.truthy(state:ownsEngine("i4_na_20"), "starter engine owned")
	expect.falsy(state:ownsEngine("v12_shogun"), "SHOGUN not owned")
end)

------------------------------------------------------------------------------
-- Remote
------------------------------------------------------------------------------

T.it("wraps requests: answers, reasons, errors and double sends", function()
	local failures = {}
	local inFlight = nil
	local remote
	remote = Remote.new(function(action, payload)
		if action == "Boom" then
			error("network down")
		elseif action == "Junk" then
			return 42
		elseif action == "No" then
			return { ok = false, reason = "Not enough money." }
		elseif action == "Nested" then
			inFlight = { remote:request("Nested") }
			return { ok = true, data = "outer" }
		end
		return { ok = true, data = payload and payload.value }
	end, function(action, reason)
		table.insert(failures, action .. ":" .. reason)
	end)
	local ok, value = remote:request("Echo", { value = 7 })
	expect.truthy(ok and value == 7, "success data")
	ok, value = remote:request("No")
	expect.truthy(not ok and value == "Not enough money.", "server reason")
	ok, value = remote:request("Boom")
	expect.falsy(ok, "network error is a failure")
	expect.truthy(type(value) == "string" and not value:find("network down"), "no raw error text")
	ok = remote:request("Junk")
	expect.falsy(ok, "malformed answer")
	ok, value = remote:request("Nested")
	expect.truthy(ok and value == "outer", "outer request")
	expect.falsy(inFlight[1], "the same action is not sent twice at once")
	expect.falsy(remote:isPending("Nested"), "pending cleared")
	-- A blocked double send is silent (no error toast for a double click).
	expect.equal(#failures, 3, "failures reported (No, Boom, Junk)")
end)

------------------------------------------------------------------------------
-- TelemetryFeed
------------------------------------------------------------------------------

T.it("smooths packets toward the server state and winds down when they stop", function()
	local feed = TelemetryFeed.new()
	local snap = { rpm = 3000, throttle = 0.5, map = 90, torque = 120, coolant = 85, running = true }
	for _ = 1, 30 do
		feed:step(1 / 60)
		if _ % 5 == 0 then
			feed:push(snap)
		end
	end
	local out = feed:get()
	expect.near(out.rpm, 3000, 30, "rpm converged")
	expect.near(out.throttle, 0.5, 0.01, "throttle")
	expect.truthy(out.running, "running flag")
	-- No packets for longer than STALE: treated as stopped.
	for _ = 1, 150 do
		feed:step(1 / 60)
	end
	expect.less(out.rpm, 50, "spun down")
	expect.falsy(out.running, "stopped")
end)

T.it("extrapolates a rising RPM between packets", function()
	local feed = TelemetryFeed.new()
	-- 12 Hz packets of a 2000 rpm/s sweep.
	local rpm = 2000
	local lagSum, lagCount = 0, 0
	for frame = 1, 120 do
		if frame % 5 == 1 then
			feed:push({ rpm = rpm, running = true })
		end
		feed:step(1 / 60)
		local truth = 2000 + 2000 * (frame / 60)
		rpm = truth
		if frame > 40 then
			lagSum += truth - feed:get().rpm
			lagCount += 1
		end
	end
	-- Without extrapolation the display lags a whole packet (~170 rpm)
	-- plus the easing; with it the mean lag stays small.
	expect.less(lagSum / lagCount, 160, "mean lag behind the sweep")
end)

T.it("predicts the own engine locally and converges on the server", function()
	local engineId = "i4_na_20"
	local installed = F.installed(engineId)
	local spec = BuildModel.derive(engineId, installed)
	local tune = Ecu.defaultTune(engineId)
	local server = EngineSimulation.new(spec, tune, { authoritative = true })
	F.warmStart(server)
	local feed = TelemetryFeed.new()
	feed:setPrediction(TelemetryFeed.buildKey(engineId, installed), spec, tune, nil, 0)
	expect.truthy(feed:hasPrediction(), "prediction on")
	local input = { throttle = 0 }
	-- Idle together for a second.
	for frame = 1, 60 do
		server:update(1 / 60, { throttle = 0 })
		if frame % 5 == 0 then
			feed:push(server:snapshot())
		end
		feed:step(1 / 60, input)
	end
	local idle = feed:get().rpm
	expect.near(idle, server.s.rpm, 150, "idle matches the server")
	-- The pedal goes down: the prediction answers before any packet.
	input.throttle = 1
	feed:step(1 / 60, input)
	feed:step(1 / 60, input)
	feed:step(1 / 60, input)
	expect.greater(feed:get().rpm, idle + 20, "revs rise immediately")
	-- Server and prediction rev together.
	for frame = 1, 30 do
		server:update(1 / 60, { throttle = 1 })
		if frame % 5 == 0 then
			feed:push(server:snapshot())
		end
		feed:step(1 / 60, input)
	end
	expect.near(feed:get().rpm, server.s.rpm, 600, "close to the server while revving")
	-- Same build key: only the tune changes.
	local sim = feed.sim
	feed:setPrediction(TelemetryFeed.buildKey(engineId, installed), spec, tune, nil, 0)
	expect.equal(feed.sim, sim, "simulation kept")
	feed:setPrediction(nil)
	expect.falsy(feed:hasPrediction(), "prediction off")
end)

T.it("build keys ignore table order and change with parts", function()
	local a = TelemetryFeed.buildKey("i4_na_20", { Block = "x", Turbo = "y" })
	local b = TelemetryFeed.buildKey("i4_na_20", { Turbo = "y", Block = "x" })
	local c = TelemetryFeed.buildKey("i4_na_20", { Turbo = "z", Block = "x" })
	expect.equal(a, b, "same parts")
	expect.truthy(a ~= c, "different parts")
end)

------------------------------------------------------------------------------
-- Input
------------------------------------------------------------------------------

T.it("eases the pedal and keeps the server input alive without flooding", function()
	expect.equal(InputController.target({ key = 1, hold = 0.3, trigger = 0.6, touch = 0, launch = false }), 1)
	expect.equal(InputController.target({ key = 0, hold = 0.3, trigger = 0.6, touch = 0.2, launch = false }), 0.6)
	local v = 0
	v = InputController.advance(v, 1, 1 / 60)
	expect.near(v, InputController.RISE_RATE / 60, 1e-9, "rises at the pedal rate")
	v = InputController.advance(1, 0, 0.05)
	expect.near(v, 1 - InputController.FALL_RATE * 0.05, 1e-9, "falls at the release rate")
	expect.equal(InputController.advance(0.5, 0.5, 1), 0.5, "settled")

	-- Drive the controller (enabled flag set directly: binding needs Roblox).
	local now = 0
	local sent = {}
	local input = InputController.new({
		send = function(t, l)
			table.insert(sent, { t = t, l = l, at = now })
		end,
		clock = function()
			return now
		end,
	})
	input.enabled = true
	input:setRunning(true)
	input.sources.key = 1
	for _ = 1, 120 do
		now += 1 / 60
		input:step(1 / 60)
	end
	expect.near(input:current().throttle, 1, 1e-9, "full throttle")
	local rate = #sent / 2
	expect.less(rate, InputController.SEND_HZ + 1, "send rate capped")
	expect.greater(rate, 1 / InputController.KEEPALIVE - 1, "keep-alive while held")
	-- Released: sends the drop to zero, then goes quiet.
	input.sources.key = 0
	for _ = 1, 60 do
		now += 1 / 60
		input:step(1 / 60)
	end
	expect.equal(sent[#sent].t, 0, "final zero sent")
	local count = #sent
	for _ = 1, 120 do
		now += 1 / 60
		input:step(1 / 60)
	end
	expect.equal(#sent, count, "quiet at idle")
	-- Disabled: everything releases.
	input.sources.key = 1
	input.enabled = false
	now += 1
	input:step(1)
	expect.equal(input:current().throttle, 0, "disabled = no throttle")
end)

------------------------------------------------------------------------------
-- StationController
------------------------------------------------------------------------------

T.it("builds stations from station messages and the own profile", function()
	local state = ClientState.new(ME, clock)
	local serverTime = NOW
	local controller = StationController.new({
		state = state,
		parent = container,
		serverNow = function()
			return serverTime
		end,
		input = function()
			return { throttle = 0 }
		end,
	})
	controller:bind()
	local changed = 0
	controller.StationChanged:Connect(function()
		changed += 1
	end)
	-- Own profile: a fully stock, private build (the owner still sees it).
	local profile = profileWithBuild()
	local build = stockBuild(profile)
	build.private = true
	state:applyProfile({ kind = "full", data = profile })
	-- Another player: a public build with a partial install.
	local otherInstalled = { Block = "block_i4_na_20" }
	otherInstalled = F.installed("v10_na_52", nil)
	otherInstalled.Muffler = nil
	state:applyStation({
		kind = "all",
		stations = {
			{ userId = ME, bay = 1, build = { private = true, engineId = build.engineId, name = "Private build" } },
			{
				userId = OTHER,
				bay = 3,
				build = {
					private = false,
					id = "b1",
					name = "Ten",
					engineId = "v10_na_52",
					installed = otherInstalled,
					paint = {},
				},
			},
		},
	})
	local own = controller:ownStation()
	local other = controller:station(OTHER)
	expect.truthy(own and other, "two stations")
	expect.equal(own.bay, 1, "own bay")
	expect.equal(controller:stationAtBay(3), other, "lookup by bay")
	expect.equal(own.view.installed.Pistons, build.installed.Pistons, "own private build shown in full")
	expect.falsy(own.view.private, "owner sees no cover")
	expect.truthy(own.feed:hasPrediction(), "own engine predicted")
	expect.equal(other.view.installed.Muffler, nil, "other build mirrored")
	expect.falsy(other.feed:hasPrediction(), "others are smoothed only")
	expect.greater(changed, 1, "changes reported")

	-- A job for the other station animates; the own job arrives via jobs.
	local job = {
		action = "Install",
		slot = "Muffler",
		partId = EngineDefinitions.byId.v10_na_52.stock.Muffler,
		startedAt = NOW,
		endsAt = NOW + 2,
		duration = 2,
	}
	state:applyStation({
		kind = "update",
		station = {
			userId = OTHER,
			bay = 3,
			build = {
				private = false,
				engineId = "v10_na_52",
				name = "Ten",
				installed = otherInstalled,
				paint = {},
			},
			job = job,
		},
	})
	expect.truthy(other.animator.job, "job playing")
	serverTime = NOW + 1
	controller:step(1 / 60, Vector3.new(0, 10, 0))
	-- Finished: the server's update carries the installed muffler.
	local done = table.clone(otherInstalled)
	done.Muffler = job.partId
	serverTime = NOW + 2.1
	state:applyStation({
		kind = "update",
		station = {
			userId = OTHER,
			bay = 3,
			build = { private = false, engineId = "v10_na_52", name = "Ten", installed = done, paint = {} },
			job = nil,
		},
	})
	controller:step(1 / 60, Vector3.new(0, 10, 0))
	expect.equal(other.animator.job, nil, "job handed over")
	expect.equal(other.view.installed.Muffler, job.partId, "muffler installed")

	state:applyProfile({
		kind = "jobs",
		data = {
			current = {
				action = "Remove",
				slot = "Muffler",
				startedAt = NOW + 2,
				endsAt = NOW + 3,
				duration = 1,
			},
			queued = {},
		},
	})
	expect.truthy(own.animator.job and own.animator.job.action == "Remove", "own job from the queue")

	-- Telemetry: packets go to the right feed.
	local packet = StateCodec.encode({
		{ userId = OTHER, snap = { rpm = 2500, throttle = 0.2, running = true } },
	})
	controller:onState(packet)
	expect.near(other.feed.snap.rpm, 2500, 0.5, "packet routed")
	controller:onState("garbage")

	-- Engine events reach listeners with their station.
	local events = {}
	controller.EngineEvent:Connect(function(userId, event, station)
		table.insert(events, { userId, event.t, station })
	end)
	controller:onEvents({ { userId = OTHER, events = { { t = "Pop", i = 0.5 }, { t = 3 } } }, "junk" })
	expect.equal(#events, 1, "valid events only")
	expect.truthy(events[1][1] == OTHER and events[1][3] == other, "event with station")

	-- Dyno: the absorber cart appears for the run and goes after it.
	state:applyDyno({ userId = OTHER, kind = "progress", phase = "Sweep", target = 3000, samples = {} })
	expect.truthy(other.dyno and other.view.dyno, "late join to a dyno run shows the cart")
	state:applyDyno({ userId = OTHER, kind = "result", valid = true })
	expect.falsy(other.dyno or other.view.dyno, "cart removed")

	-- The other player leaves.
	state:applyStation({ kind = "remove", userId = OTHER, bay = 3 })
	expect.equal(controller:station(OTHER), nil, "station removed")
	expect.equal(other.view.model.Parent, nil, "model destroyed")
	-- Moving bays recreates the station.
	state:applyStation({ kind = "update", station = { userId = ME, bay = 2, build = nil } })
	expect.equal(controller:ownStation().bay, 2, "own station moved")
	controller:destroy()
	expect.equal(next(controller.stations), nil, "all destroyed")
end)

------------------------------------------------------------------------------
-- Camera and effects (pure parts)
------------------------------------------------------------------------------

T.it("orbits at the requested distance, looking at the focus, above the floor", function()
	local focus = Vector3.new(10, 4, -3)
	local cf = CameraController.orbitCFrame(focus, 0.7, math.rad(25), 12, nil)
	expect.near((cf.Position - focus).Magnitude, 12, 1e-3, "distance")
	local toward = (focus - cf.Position).Unit
	expect.near(cf.LookVector:Dot(toward), 1, 1e-4, "looks at the focus")
	local low = CameraController.orbitCFrame(focus, 0, math.rad(-60), 20, 0)
	expect.near(low.Position.Y, CameraController.FLOOR_CLEARANCE, 1e-4, "kept above the floor")
	local dir = Vector3.new(-1, 0, 0)
	local yaw = CameraController.yawToward(dir)
	local side = CameraController.orbitCFrame(focus, yaw, 0, 10, nil)
	expect.near(((side.Position - focus).Unit):Dot(dir), 1, 1e-4, "yawToward puts the camera on that side")
end)

T.it("derives exhaust smoke and steam from the engine state", function()
	local stopped = EffectsController.exhaustSmoke({ running = false, lambda = 0.7 }, false)
	expect.equal(stopped, 0, "no smoke when stopped")
	local richDiesel, color = EffectsController.exhaustSmoke(
		{ running = true, lambda = 1.08, loadFraction = 1, rpm = 2500, coolant = 85 },
		true
	)
	expect.greater(richDiesel, 0.3, "over-fuelled diesel smokes")
	expect.less(color.R, 0.2, "black smoke")
	local leanDiesel = EffectsController.exhaustSmoke(
		{ running = true, lambda = 2.2, loadFraction = 0.2, rpm = 900, coolant = 85 },
		true
	)
	expect.equal(leanDiesel, 0, "lean diesel is clean")
	local richPetrol = EffectsController.exhaustSmoke({ running = true, lambda = 0.7, rpm = 4000, coolant = 90 }, false)
	expect.greater(richPetrol, 0.1, "very rich petrol smokes grey")
	local cold, white = EffectsController.exhaustSmoke({ running = true, lambda = 1, rpm = 900, coolant = 15 }, false)
	expect.greater(cold, 0.05, "cold vapour")
	expect.greater(white.R, 0.8, "white vapour")
	expect.equal(EffectsController.steam({ coolant = 95 }), 0, "no steam when warm")
	expect.greater(EffectsController.steam({ coolant = 120 }), 0.4, "steam when overheating")
end)
