--!nocheck
-- Interface: the pure helpers behind every panel, then the real panels,
-- HUD and interface root built around a real ClientState and a real
-- StationController (so the engine view behind paint previews and part
-- ghosts is the real one) with a fake app that records requests. Buttons
-- are pressed through Kit.fire (Lune has no GUI events); every button in
-- every panel must have a handler.

local roblox = require("@lune/roblox")
local Instance = roblox.Instance
local Vector2 = roblox.Vector2
local Vector3 = roblox.Vector3
local Enum = roblox.Enum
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

local Kit = client("UI/Kit")
local Fmt = client("UI/Fmt")
local Graph = client("UI/Graph")
local MapEditor = client("UI/MapEditor")
local Hud = client("UI/Hud")
local Interface = client("UI/Interface")
local Parts = client("UI/Panels/Parts")
local Checklist = client("UI/Panels/Checklist")
local Jobs = client("UI/Panels/Jobs")
local Tune = client("UI/Panels/Tune")
local Dyno = client("UI/Panels/Dyno")
local Airflow = client("UI/Panels/Airflow")
local Progress = client("UI/Panels/Progress")
local Engines = client("UI/Panels/Engines")
local EngineControl = client("UI/Panels/EngineControl")
local ClientState = client("Core/ClientState")
local StationController = client("Controllers/StationController")
local Profile = server("Profile")
local BuildOps = server("BuildOps")
local Context = server("Context")
local EngineDefinitions = shared("Data/EngineDefinitions")
local PartCatalog = shared("Data/PartCatalog")
local PartSlots = shared("Data/PartSlots")
local Progression = shared("Data/Progression")
local Compatibility = shared("Engine/Compatibility")
local Ecu = shared("Engine/Ecu")
local Units = shared("Engine/Units")

local NOW = 1_800_000_000
local ME = 1001
local OTHER = 2002
local OWN_BAY = 3

local workspace = F.game:GetService("Workspace")

------------------------------------------------------------------------------
-- Helpers
------------------------------------------------------------------------------

local function clock()
	return NOW
end

-- A sanitised profile with one build of engineId (stock parts installed
-- unless bare) and an ECU override.
local function makeProfile(engineId: string?, opts: any?): any
	opts = opts or {}
	local profile = Profile.sanitize(nil, NOW)
	profile.money = opts.money or 50000
	local ctx = Context.new(profile, NOW)
	local id = engineId or "i4_na_20"
	profile.ownedEngines[id] = true
	BuildOps.create(ctx, id, opts.name)
	local build = profile.builds[profile.activeBuild]
	if not opts.bare then
		build.installed = F.installed(id, opts.overrides)
	end
	return profile
end

local function descendants(root: Instance): { Instance }
	return root:GetDescendants()
end

local function find(root: Instance, name: string): any
	for _, child in descendants(root) do
		if child.Name == name then
			return child
		end
	end
	return nil
end

local function findAll(root: Instance, pattern: string): { any }
	local out = {}
	for _, child in descendants(root) do
		if string.match(child.Name, pattern) then
			table.insert(out, child)
		end
	end
	return out
end

-- The first button (or label) whose text is exactly `text`.
local function findText(root: Instance, text: string): any
	for _, child in descendants(root) do
		if (child:IsA("TextButton") or child:IsA("TextLabel")) and child.Text == text then
			return child
		end
	end
	return nil
end

local function hasText(root: Instance, needle: string): boolean
	for _, child in descendants(root) do
		if (child:IsA("TextButton") or child:IsA("TextLabel")) and string.find(child.Text, needle, 1, true) then
			return true
		end
	end
	return false
end

local function press(button: Instance?)
	assert(button, "button not found")
	-- The handler may rebuild the panel and destroy the button: name it first.
	local name = button:GetFullName()
	local ran = Kit.fire(button, "Activated")
	if ran == 0 then
		error("button has no handler: " .. name, 2)
	end
end

-- Every button must do something (no decorative controls).
local function expectNoDeadButtons(root: Instance, label: string)
	for _, child in descendants(root) do
		if child:IsA("GuiButton") then
			local handlers = Kit.handlerCount(child, "Activated") + Kit.handlerCount(child, "InputBegan")
			if handlers == 0 then
				error(string.format("%s: button %s has no handler", label, child:GetFullName()))
			end
		end
	end
end

-- Fake app around a real state mirror and station controller. Requests are
-- recorded and answered with `reply` (default ok).
local function makeApp(profile: any?, opts: any?): any
	opts = opts or {}
	local state = ClientState.new(ME, clock)
	local container = Instance.new("Folder")
	container.Name = "UiTest"
	container.Parent = workspace
	local stations = StationController.new({
		state = state,
		parent = container,
		serverNow = clock,
		input = function()
			return { throttle = 0 }
		end,
	})
	stations:bind()
	local app = {
		state = state,
		stations = stations,
		container = container,
		requests = {},
		calls = {},
		sounds = {},
		reply = { true, nil },
		modes = {
			inspectBay = nil,
			focusSlot = nil,
			engineControl = false,
			exploded = false,
			cutaway = false,
			slowMotion = false,
		},
		guiHit = { fn = nil },
		serverNow = clock,
		fakeInspected = nil,
	}
	app.remote = {
		send = function(_self, action, payload, callback)
			table.insert(app.requests, { action = action, payload = payload })
			if callback then
				callback(app.reply[1], app.reply[2])
			end
		end,
	}
	app.input = {
		setTouch = function(_self, v)
			table.insert(app.calls, { "touch", v })
		end,
		setLaunch = function(_self, on)
			table.insert(app.calls, { "launch", on })
		end,
	}
	app.audio = {
		playUi = function(_self, region)
			table.insert(app.sounds, region)
		end,
	}
	function app.ownBay(_self)
		return OWN_BAY
	end
	function app.inspect(self, bay, slot)
		self.modes.inspectBay = bay
		self.modes.focusSlot = slot
		table.insert(self.calls, { "inspect", bay, slot })
	end
	function app.inspectOwn(self, slot)
		self:inspect(OWN_BAY, slot)
	end
	function app.visit(self, userId)
		table.insert(self.calls, { "visit", userId })
	end
	function app.setEngineControl(self, on)
		self.modes.engineControl = on
		table.insert(self.calls, { "control", on })
	end
	function app.setViewMode(self, key, on)
		self.modes[key] = on
		table.insert(self.calls, { "view", key, on })
	end
	function app.inspectedStation(self)
		if self.fakeInspected then
			return self.fakeInspected
		end
		local bay = self.modes.inspectBay
		return if bay then self.stations:stationAtBay(bay) else nil
	end
	if profile then
		state:applyProfile({ kind = "full", data = profile, serverTime = NOW })
		local build = profile.builds[profile.activeBuild]
		state:applyStation({
			kind = "all",
			stations = {
				{
					userId = ME,
					displayName = "Me",
					bay = OWN_BAY,
					build = build and {
						private = false,
						id = build.id,
						name = build.name,
						engineId = build.engineId,
						installed = build.installed,
						paint = build.paint,
						bestHp = 0,
					},
				},
			},
		})
	end
	return app
end

local function lastRequest(app: any): any
	return app.requests[#app.requests]
end

local function makeInterface(app: any, opts: any?): any
	opts = opts or {}
	local gui = Instance.new("Folder")
	gui.Name = "PlayerGui"
	gui.Parent = app.container
	local size = opts.viewport or Vector2.new(1600, 900)
	return Interface.new({
		app = app,
		parent = gui,
		touch = opts.touch,
		viewport = function()
			return size
		end,
		clock = clock,
		serverNow = clock,
	})
end

local function cleanup(app: any, ui: any?)
	if ui then
		ui.destroy()
	end
	app.stations:destroy()
	app.container:Destroy()
end

T.suite("ui")

------------------------------------------------------------------------------
-- Pure helpers
------------------------------------------------------------------------------

T.it("formats values in metric and imperial units and never shows NaN", function()
	expect.equal(Fmt.power(300, "Imperial"), "300.0 hp", "imperial power")
	expect.truthy(string.find(Fmt.power(300, "Metric"), "224 kW", 1, true), "metric power adds kW")
	expect.truthy(string.find(Fmt.torque(100, "Metric"), "100", 1, true), "Nm")
	expect.near(Fmt.torqueValue(100, "Imperial"), 73.76, 0.05, "lb-ft")
	expect.truthy(string.find(Fmt.temp(100, "Imperial"), "212", 1, true), "°F")
	expect.truthy(string.find(Fmt.boost(100, "Metric"), "1.00 bar", 1, true), "bar")
	expect.truthy(string.find(Fmt.boost(100, "Imperial"), "14.5 psi", 1, true), "psi")
	for _, text in { Fmt.power(0 / 0, "Metric"), Fmt.temp(math.huge, "Metric"), Fmt.money(0 / 0), Fmt.rpm(-math.huge) } do
		expect.falsy(string.find(text, "nan", 1, true) or string.find(text, "inf", 1, true), "finite text: " .. text)
	end
	expect.equal(Fmt.money(1234567), "$1,234,567", "money")
end)

T.it("graph ticks, nice maxima and line segments", function()
	local ticks = Graph.ticks(0, 7000, 6)
	expect.equal(ticks[1], 0, "starts at min")
	expect.truthy(#ticks >= 4 and #ticks <= 9, "reasonable tick count")
	expect.truthy(ticks[#ticks] <= 7000, "inside range")
	expect.equal(#Graph.ticks(5, 5, 4), 1, "degenerate range")
	expect.greater(Graph.niceMax(287), 287, "nice max above the value")
	expect.equal(Graph.niceMax(0), 1, "zero")
	expect.equal(Graph.niceMax(0 / 0), 1, "NaN")
	local cx, cy, length, angle = Graph.segment(0, 0, 3, 4)
	expect.near(cx, 1.5, 1e-9, "centre x")
	expect.near(cy, 2, 1e-9, "centre y")
	expect.near(length, 5, 1e-9, "length")
	expect.near(angle, math.deg(math.atan2(4, 3)), 1e-9, "angle")
end)

T.it("map editor locates axis values and adjusts only selected cells within limits", function()
	expect.near(MapEditor.locate({ 1000, 2000, 4000 }, 3000), 2.5, 1e-9, "between points")
	expect.equal(MapEditor.locate({ 1000, 2000 }, 0), 1, "clamped low")
	expect.equal(MapEditor.locate({ 1000, 2000 }, 9000), 2, "clamped high")
	local grid = { { 10, 20 }, { 30, 39.5 } }
	local function get(r, c)
		return grid[r][c]
	end
	local changed = MapEditor.adjust(get, { ["1,1"] = true, ["2,2"] = true }, 1, 0, 40, 0.5)
	expect.equal(#changed, 2, "two cells")
	expect.equal(changed[1][3], 11, "first cell")
	expect.equal(changed[2][3], 40, "clamped at max")
	local none = MapEditor.adjust(function()
		return 40
	end, { ["1,1"] = true }, 1, 0, 40, 0.5)
	expect.equal(#none, 0, "unchanged cells are skipped")
end)

T.it("part cards explain fit, price, ownership and queued work", function()
	local profile = makeProfile("i4_na_20", { money = 100 })
	local app = makeApp(profile)
	local state = app.state
	local engine = EngineDefinitions.byId.i4_na_20
	local build = state:activeBuild()
	local projected = table.clone(build.installed)
	-- A paid intake the player cannot afford.
	local paid = nil
	for _, part in PartCatalog.bySlot.AirIntake do
		if part.price > 100 and Compatibility.checkInstall(engine, projected, "AirIntake", part.id) then
			paid = part
			break
		end
	end
	expect.truthy(paid, "a paid intake exists")
	local info = Parts.describe(state, engine, build, projected, "AirIntake", paid)
	expect.falsy(info.fits, "cannot afford")
	expect.truthy(string.find(info.reason, "Not enough money", 1, true), "money reason")
	state.profile.money = 1e6
	info = Parts.describe(state, engine, build, projected, "AirIntake", paid)
	expect.truthy(info.fits and info.action == "buyInstall", "buy and install")
	expect.truthy(string.find(info.actionText, Fmt.money(info.price), 1, true), "price on the button")
	-- A turbo cannot go on a naturally aspirated manifold: rejection explained.
	local turbo = PartCatalog.byId.turbo_small
	info = Parts.describe(state, engine, build, projected, "Turbo", turbo)
	expect.falsy(info.fits, "turbo rejected")
	expect.truthy(type(info.reason) == "string" and #info.reason > 10, "rejection explained: " .. tostring(info.reason))
	-- Queued install: projected differs from installed.
	projected.AirIntake = paid.id
	info = Parts.describe(state, engine, build, projected, "AirIntake", paid)
	expect.truthy(info.installed, "installed once the queue finishes")
	expect.equal(info.pending, "Install queued", "pending flag")
	local current = PartCatalog.byId[build.installed.AirIntake]
	info = Parts.describe(state, engine, build, projected, "AirIntake", current)
	expect.equal(info.pending, "Removal queued", "the part being swapped out")
	cleanup(app)
end)

T.it("checklist rows cover all 24 slots with a status for each", function()
	local engine = EngineDefinitions.byId.i4_t_20
	local rows = Checklist.rows(engine, F.installed("i4_t_20"))
	expect.equal(#rows, #PartSlots.list, "one row per slot")
	expect.equal(#rows, 24, "24 slots")
	for _, row in rows do
		expect.truthy(type(row.status) == "string", row.key .. " status")
		expect.truthy(type(row.name) == "string" and #row.name > 0, row.key .. " name")
	end
	local bare = Checklist.rows(engine, { Block = "block_stock" })
	local missing = 0
	for _, row in bare do
		if row.status ~= "Installed" then
			missing += 1
			expect.truthy(row.reason == nil or type(row.reason) == "string", "reason is text")
		end
	end
	expect.greater(missing, 10, "a bare block misses most parts")
end)

T.it("job progress and descriptions", function()
	local job = { action = "Install", slot = "Turbo", partId = "turbo_small", startedAt = 100, endsAt = 110 }
	local f, remaining = Jobs.progress(job, 104)
	expect.near(f, 0.4, 1e-9, "fraction")
	expect.near(remaining, 6, 1e-9, "remaining")
	f, remaining = Jobs.progress(job, 200)
	expect.equal(f, 1, "done")
	expect.equal(remaining, 0, "nothing left")
	local text = Jobs.describe(job, EngineDefinitions.byId.i4_t_20)
	expect.truthy(string.find(text, PartCatalog.byId.turbo_small.name, 1, true), "names the part: " .. text)
end)

T.it("tuning settings follow the engine, the turbo and the ECU tier", function()
	local na = EngineDefinitions.byId.i4_na_20
	local turbo = EngineDefinitions.byId.i4_t_20
	local diesel = EngineDefinitions.byId.d4_20
	expect.truthy(diesel, "diesel i4 exists")
	local function keys(engine, spec)
		local out = {}
		for _, setting in Tune.applicable(engine, spec) do
			out[setting.key] = true
		end
		return out
	end
	local naKeys = keys(na, F.spec("i4_na_20"))
	local turboKeys = keys(turbo, F.spec("i4_t_20"))
	local dieselKeys = keys(diesel, F.spec(diesel.id))
	expect.falsy(naKeys.boostOffset, "no boost settings without a turbo")
	expect.truthy(turboKeys.boostOffset, "boost settings with a turbo")
	expect.truthy(naKeys.knockControl, "knock control on petrol")
	expect.falsy(dieselKeys.knockControl, "no knock control on diesel")
	for _, setting in Tune.SETTINGS do
		local tier = Tune.requiredTier(setting.key)
		expect.truthy(tier ~= nil, setting.key .. " is changeable on some ECU")
		if setting.key ~= "fuelType" then
			expect.truthy(tier >= 1, setting.key .. " needs an aftermarket ECU")
		end
		expect.truthy(type(setting.help) == "string" and #setting.help > 20, setting.key .. " explained")
	end
	local lo1, hi1 = Tune.range(na, 1, "timingOffset")
	local lo2, hi2 = Tune.range(na, 2, "timingOffset")
	expect.truthy(lo1 >= -6 and hi1 <= 4, "piggyback timing window")
	expect.truthy(lo2 <= lo1 and hi2 >= hi1, "standalone has the full range")
	local _, rev1 = Tune.range(na, 1, "revLimit")
	expect.truthy(rev1 <= Ecu.maxRevLimit(na, 1), "rev limit capped by tier")
	for _, option in Tune.fuelOptions(diesel) do
		expect.truthy(
			string.find(option.value, "iesel", 1, true) or string.find(option.text, "iesel", 1, true),
			"diesel fuels only"
		)
	end
end)

T.it("dyno curves come from samples or stored results and give their peaks", function()
	local samples = {
		{ rpm = 2000, torque = 200, boost = 0 },
		{ rpm = 4000, torque = 220, boost = 0 },
		{ rpm = 6000, torque = 180, boost = 0 },
	}
	local curve = Dyno.curve(samples)
	expect.equal(#curve, 3, "three points")
	expect.near(curve[2][2], Units.hpFromTorque(220, 4000), 1e-6, "hp from torque")
	local hp, hpRpm, tq, tqRpm = Dyno.peaks(curve)
	expect.equal(tqRpm, 4000, "peak torque rpm")
	expect.near(tq, 220, 1e-9, "peak torque")
	expect.equal(hpRpm, 6000, "peak power at the top")
	expect.near(hp, Units.hpFromTorque(180, 6000), 1e-6, "peak power")
	local stored = Dyno.curve({ curve = { { 3000, 100, 250, 0 }, { 5000, 150, 210, 0 } } })
	expect.equal(#stored, 2, "stored curve")
	expect.equal(#Dyno.curve({ { rpm = "x" }, 5 }), 0, "garbage ignored")
end)

T.it("airflow diagrams follow every engine's turbo layout", function()
	local seen = {}
	for _, engine in EngineDefinitions.list do
		local spec = F.spec(engine.id)
		local nodes, edges = Airflow.diagram(engine, spec)
		local byId = {}
		for _, node in nodes do
			byId[node.id] = node
		end
		local config = spec.turboConfig
		seen[config] = true
		expect.truthy(byId.engine and byId.filter, engine.id .. " has the basics")
		local compressors = (if byId.comp1 then 1 else 0) + (if byId.comp2 then 1 else 0)
		local expected = if config == "NA" then 0 elseif config == "Single" then 1 else 2
		expect.equal(compressors, expected, engine.id .. " compressors for " .. config)
		for _, edge in edges do
			expect.truthy(byId[edge.from] and byId[edge.to], engine.id .. " edge ends exist")
		end
		if config == "Compound" then
			-- Air: LP (comp2) feeds HP (comp1); exhaust: HP turbine feeds LP.
			local lpToHp, hpToLp = false, false
			for _, edge in edges do
				if edge.from == "comp2" and edge.to == "comp1" then
					lpToHp = true
				end
				if edge.from == "turb1" and edge.to == "turb2" then
					hpToLp = true
				end
			end
			expect.truthy(lpToHp and hpToLp, engine.id .. " compound stages in series")
		end
	end
	for _, config in { "NA", "Single", "Twin", "Compound" } do
		expect.truthy(seen[config], config .. " covered by a stock engine")
	end
end)

T.it("daily challenges for the client view", function()
	local profile = makeProfile()
	local day = Progression.dayNumber(NOW)
	local list = Progress.challenges(profile, NOW)
	expect.equal(#list, #Progression.dailyChallenges(day), "today's challenges")
	local id = list[1].challenge.id
	profile.challenges = { day = day, progress = { [id] = 3 }, completed = { [id] = true }, claimed = {} }
	list = Progress.challenges(profile, NOW)
	expect.truthy(list[1].completed and not list[1].claimed, "completed, not claimed")
	expect.equal(list[1].progress, 3, "progress")
	list = Progress.challenges(profile, NOW + 86400)
	expect.falsy(list[1].completed, "a new day resets")
end)

T.it("hud helpers: scales, warning lights, pedal, start state and hints", function()
	expect.equal(Hud.rpmScale(7000), 8000, "scale above the redline")
	expect.equal(Hud.rpmScale(8800), 10000, "high-rev scale")
	expect.equal(Hud.boostScale(0, 0), 100, "minimum boost scale")
	expect.truthy(Hud.boostScale(200, 180) >= 250, "boost scale above target")
	local lights = Hud.indicators({
		limiter = true,
		launch = false,
		knockRetard = 2,
		coolant = 115,
		running = true,
		rpm = 3000,
		oilPressure = 0.2,
		surge = 0.5,
		cutFraction = 0.5,
	})
	local keys = {}
	for _, light in lights do
		keys[light.key] = true
	end
	expect.truthy(keys.limiter and keys.knock and keys.hot and keys.oil and keys.surge, "lights on")
	expect.falsy(keys.cut, "limiter cut is not shown as fuel cut")
	expect.equal(#Hud.indicators({ running = true, rpm = 900, oilPressure = 2, coolant = 85 }), 0, "healthy idle")
	expect.equal(Hud.pedalValue(100, 100, 200), 1, "top is full throttle")
	expect.equal(Hud.pedalValue(300, 100, 200), 0, "bottom is closed")
	expect.near(Hud.pedalValue(150, 100, 200), 0.75, 1e-9, "three quarters")
	expect.equal(Hud.pedalValue(0 / 0, 0, 100), 0, "NaN closed")
	expect.equal(Hud.pedalValue(50, 0, 0), 0, "zero height")

	local bare = makeApp(makeProfile("i4_na_20", { bare = true }))
	local label, enabled, reason = Hud.startState(bare.state, nil)
	expect.equal(label, "Start", "start label")
	expect.falsy(enabled, "incomplete engine cannot start")
	expect.truthy(type(reason) == "string" and #reason > 5, "reason given")
	expect.truthy(string.find(Hud.hint(bare.state, bare.modes, false, nil), "Checklist", 1, true), "hint: checklist")
	cleanup(bare)

	local ready = makeApp(makeProfile("i4_na_20"))
	_, enabled = Hud.startState(ready.state, nil)
	expect.truthy(enabled, "complete engine can start")
	expect.truthy(string.find(Hud.hint(ready.state, ready.modes, true, nil), "Tap Start", 1, true), "touch hint")
	local running = { running = true, rpm = 900 }
	label, enabled = Hud.startState(ready.state, running)
	expect.equal(label, "Stop", "stop label while running")
	expect.truthy(enabled, "can stop")
	expect.truthy(string.find(Hud.hint(ready.state, ready.modes, false, running), "F", 1, true), "hint: take control")
	ready.state.jobs =
		{ current = { action = "Install", slot = "AirIntake", startedAt = NOW, endsAt = NOW + 5 }, queued = {} }
	_, enabled, reason = Hud.startState(ready.state, nil)
	expect.falsy(enabled, "cannot start while installing")
	expect.truthy(string.find(reason, "installation", 1, true), "install reason")
	local bar = Hud.topBar(ready.state, NOW + 2)
	expect.truthy(string.find(bar.job, "3s", 1, true), "job countdown: " .. bar.job)
	expect.truthy(string.find(bar.progress, "/", 1, true), "progress")
	cleanup(ready)

	local none = makeApp(nil)
	expect.equal(Hud.hint(none.state, none.modes, false, nil), nil, "no hint before loading")
	cleanup(none)
end)

T.it("interface helpers: compact layout, scale, hit tests, badges and refresh routing", function()
	expect.truthy(Interface.isCompact(Vector2.new(844, 390)), "phone landscape")
	expect.falsy(Interface.isCompact(Vector2.new(1920, 1080)), "desktop")
	expect.equal(Interface.scaleFor(Vector2.new(1920, 1080)), 1, "full scale on desktop")
	local phone = Interface.scaleFor(Vector2.new(844, 390))
	expect.truthy(phone >= 0.7 and phone < 1, "scaled down on a phone")
	expect.equal(Interface.scaleFor(Vector2.new(0, 0)), 1, "no viewport yet")
	expect.truthy(Interface.pointIn(Vector2.new(5, 5), Vector2.new(0, 0), Vector2.new(10, 10)), "inside")
	expect.falsy(Interface.pointIn(Vector2.new(11, 5), Vector2.new(0, 0), Vector2.new(10, 10)), "outside")
	expect.truthy(Interface.needsRefresh({ money = true }, { money = true, stats = true }), "watched")
	expect.falsy(Interface.needsRefresh({ money = true }, { stats = true }), "not watched")

	local app = makeApp(makeProfile())
	local badges = Interface.badges(app.state, NOW)
	expect.equal(badges.progress, "1", "daily reward claimable")
	expect.equal(badges.jobs, nil, "no jobs")
	app.state.profile.daily.lastClaimDay = Progression.dayNumber(NOW)
	app.state.jobs = { current = { action = "Install" }, queued = { {}, {} } }
	app.state.engine = { failed = true, warnings = {} }
	badges = Interface.badges(app.state, NOW)
	expect.equal(badges.progress, nil, "claimed today")
	expect.equal(badges.jobs, "3", "current plus queued")
	expect.equal(badges.engine, "!", "engine problem")
	cleanup(app)

	expect.equal(#Interface.SECTIONS, 13, "13 panels (plus the HUD)")
	local ids = {}
	for _, section in Interface.SECTIONS do
		expect.falsy(ids[section.id], section.id .. " unique")
		ids[section.id] = true
	end
end)

T.it("drags follow the pointer until release and ignore other fingers", function()
	local moves, stops = {}, 0
	local finger = { UserInputType = Enum.UserInputType.Touch, Position = Vector3.new(0, 0, 0) }
	local other = { UserInputType = Enum.UserInputType.Touch, Position = Vector3.new(9, 9, 0) }
	Kit.beginDrag(finger, function(position)
		table.insert(moves, position.Y)
	end, function()
		stops += 1
	end)
	expect.truthy(Kit.isDragging(), "dragging")
	Kit.dragChanged({ UserInputType = Enum.UserInputType.Touch, Position = Vector3.new(0, 40, 0) })
	expect.equal(#moves, 0, "another touch is ignored")
	finger.Position = Vector3.new(0, 25, 0)
	Kit.dragChanged(finger)
	expect.equal(moves[1], 25, "the dragging finger moves")
	Kit.dragEnded(other)
	expect.truthy(Kit.isDragging(), "another finger lifting does not end it")
	Kit.dragEnded(finger)
	expect.falsy(Kit.isDragging(), "ended")
	expect.equal(stops, 1, "stop ran once")
	-- Mouse drags end on button release.
	Kit.beginDrag(nil, function() end, function()
		stops += 1
	end)
	Kit.dragChanged({ UserInputType = Enum.UserInputType.Keyboard, Position = Vector3.new() })
	Kit.dragEnded({ UserInputType = Enum.UserInputType.MouseButton1, Position = Vector3.new() })
	expect.equal(stops, 2, "mouse release")
	expect.falsy(Kit.isDragging(), "no drag left")
end)

------------------------------------------------------------------------------
-- Panels through the interface
------------------------------------------------------------------------------

T.it("opens every panel without errors and every button has a handler", function()
	local profile = makeProfile("i4_t_20", { overrides = { ECU = "ecu_standalone" } })
	local app = makeApp(profile)
	local ui = makeInterface(app)
	expect.equal(#findAll(ui.nav, "^Nav_"), 13, "13 navigation buttons")
	expectNoDeadButtons(ui.gui, "interface")
	for _, section in Interface.SECTIONS do
		ui.open(section.id)
		local panel = ui.current()
		expect.truthy(panel and panel.id == section.id, section.id .. " open")
		expect.truthy(panel.frame.Parent == ui.content, section.id .. " shown in the host")
		expect.truthy(ui.host.Visible, section.id .. " host visible")
		expect.greater(#panel.frame:GetDescendants(), 3, section.id .. " has content")
		expectNoDeadButtons(panel.frame, section.id)
		ui.step(0.2)
	end
	-- Tune sections and map editor.
	ui.open("tune")
	local tunePanel = ui.current()
	for _, name in Tune.SECTIONS do
		local tab = findText(tunePanel.frame, name)
		if tab then
			press(tab)
			expectNoDeadButtons(tunePanel.frame, "tune " .. name)
		end
	end
	-- Toggling a nav button closes its panel.
	press(ui.navButtons.tune)
	expect.equal(ui.current(), nil, "closed by its nav button")
	expect.falsy(ui.host.Visible, "host hidden")
	ui.open("builds")
	press(ui.closeButton)
	expect.equal(ui.current(), nil, "closed by the close button")
	cleanup(app, ui)
end)

T.it("builds panel sends build requests", function()
	local profile = makeProfile("i4_na_20")
	profile.ownedEngines.i4_t_20 = true
	local app = makeApp(profile)
	local ui = makeInterface(app)
	ui.open("builds")
	local frame = ui.current().frame
	local buildId = profile.activeBuild
	press(find(frame, "Duplicate"))
	expect.equal(lastRequest(app).action, "DuplicateBuild", "duplicate")
	expect.equal(lastRequest(app).payload.buildId, buildId, "duplicate id")
	press(find(frame, "Privacy"))
	expect.equal(lastRequest(app).action, "SetPrivate", "privacy")
	expect.equal(lastRequest(app).payload.private, true, "make private")
	local delete = find(frame, "Delete")
	local before = #app.requests
	press(delete)
	expect.equal(#app.requests, before, "delete asks for confirmation first")
	press(find(ui.current().frame, "Delete"))
	expect.equal(lastRequest(app).action, "DeleteBuild", "confirmed delete")
	press(find(ui.current().frame, "Engine_i4_t_20") or find(ui.current().frame, "NewBuild"))
	local create = find(ui.current().frame, "Create")
	if create then
		press(create)
	end
	local sawNew = false
	for _, r in app.requests do
		if r.action == "NewBuild" then
			sawNew = true
		end
	end
	expect.truthy(sawNew, "new build requested")
	cleanup(app, ui)
end)

T.it("engine shop explains why an engine cannot be bought", function()
	local profile = makeProfile("i4_na_20", { money = 10 })
	local app = makeApp(profile)
	local ui = makeInterface(app)
	local toasts = {}
	app.state.Notified:Connect(function(kind, text)
		table.insert(toasts, { kind, text })
	end)
	ui.open("engines")
	local frame = ui.current().frame
	local buy = find(frame, "Buy")
	expect.truthy(buy, "buy button")
	expect.truthy(buy:GetAttribute("Disabled"), "disabled without money")
	press(buy)
	expect.equal(#toasts, 1, "pressing a disabled button explains why")
	expect.truthy(#toasts[1][2] > 5, "reason text: " .. toasts[1][2])
	expect.equal(#app.requests, 0, "nothing sent")
	ui.step(0.1)
	expect.equal(ui.hud.toastCount(), 1, "toast shown")
	for _, engine in EngineDefinitions.list do
		local facts = Engines.facts(engine)
		expect.truthy(#facts >= 4, engine.id .. " facts")
	end
	cleanup(app, ui)
end)

T.it("checklist rows open the parts panel and parts install with auto-buy", function()
	local profile = makeProfile("i4_na_20")
	local app = makeApp(profile)
	local ui = makeInterface(app)
	ui.open("checklist")
	expect.equal(app.modes.inspectBay, OWN_BAY, "opening the checklist frames the own engine")
	press(find(ui.current().frame, "Row_AirIntake"))
	expect.equal(ui.current().id, "parts", "row opens parts")
	local frame = ui.current().frame
	local engine = EngineDefinitions.byId.i4_na_20
	local build = app.state:activeBuild()
	local target = nil
	for _, part in PartCatalog.bySlot.AirIntake do
		local info = Parts.describe(app.state, engine, build, build.installed, "AirIntake", part)
		if info.fits and info.action == "buyInstall" then
			target = part
			break
		end
	end
	expect.truthy(target, "an affordable upgrade")
	local card = find(frame, "Part_" .. target.id)
	expect.truthy(card, "card for the part")
	press(find(card, "Install"))
	local r = lastRequest(app)
	expect.equal(r.action, "Install", "install request")
	expect.equal(r.payload.slot, "AirIntake", "slot")
	expect.equal(r.payload.partId, target.id, "part")
	expect.equal(r.payload.autoBuy, true, "auto-buy")
	-- Preview puts a ghost on the real engine view.
	local preview = find(card, "Preview")
	if preview then
		press(preview)
		expect.truthy(app.calls[#app.calls][1] == "inspect", "preview frames the slot")
	end
	ui.close()
	cleanup(app, ui)
end)

T.it("tune panel patches settings and keeps the map selection across refreshes", function()
	local profile = makeProfile("i4_na_20", { overrides = { ECU = "ecu_standalone" } })
	local app = makeApp(profile)
	local ui = makeInterface(app)
	ui.open("tune")
	local frame = ui.current().frame
	local card = find(frame, "Setting_timingOffset")
	expect.truthy(card, "timing setting")
	press(find(card, "Plus"))
	local r = lastRequest(app)
	expect.equal(r.action, "TunePatch", "tune patch")
	expect.equal(r.payload.patch.kind, "set", "set patch")
	expect.equal(r.payload.patch.key, "timingOffset", "key")
	expect.greater(r.payload.patch.value, 0, "advanced")

	press(findText(frame, "Maps"))
	local editor = find(frame, "MapEditor")
	expect.truthy(editor, "map editor")
	press(find(editor, "SelectAll"))
	press(find(editor, "FineUp"))
	r = lastRequest(app)
	expect.equal(r.payload.patch.kind, "cells", "cell patch")
	expect.equal(r.payload.patch.map, "ignition", "ignition map")
	expect.greater(#r.payload.patch.cells, 10, "many cells changed")
	local selectedBefore = #findAll(editor, "^Cell_")
	-- The server's answer arrives as a build patch: the panel rebuilds.
	local build = table.clone(app.state:activeBuild())
	build.name = "Retuned"
	app.state:applyProfile({ kind = "patch", data = { builds = { [build.id] = build } } })
	ui.step(0.5)
	local rebuilt = find(ui.current().frame, "MapEditor")
	expect.truthy(rebuilt and rebuilt ~= editor, "editor rebuilt")
	local selected = 0
	for _, cell in findAll(rebuilt, "^Cell_") do
		if cell:GetAttribute("Selected") then
			selected += 1
		end
	end
	expect.equal(selected, selectedBefore, "selection kept")
	cleanup(app, ui)
end)

T.it("refreshes wait for a drag to finish", function()
	local app = makeApp(makeProfile())
	local ui = makeInterface(app)
	ui.open("settings")
	local before = find(ui.current().frame, "Volume_master")
	Kit.beginDrag(nil, function() end, function() end)
	app.state:applyProfile({ kind = "patch", data = { settings = app.state:settings() } })
	ui.step(0.5)
	expect.equal(find(ui.current().frame, "Volume_master"), before, "not rebuilt mid-drag")
	Kit.dragEnded({ UserInputType = Enum.UserInputType.MouseButton1 })
	ui.step(0.5)
	expect.truthy(find(ui.current().frame, "Volume_master") ~= before, "rebuilt after the drag")
	cleanup(app, ui)
end)

T.it("rebuilding panels and destroying the interface leaves no recorded handlers behind", function()
	local baseline = Kit.registrySize()
	local app = makeApp(makeProfile("i4_t_20", { overrides = { ECU = "ecu_standalone" } }))
	local ui = makeInterface(app)
	for _, id in { "builds", "parts", "tune", "dyno", "settings", "checklist" } do
		ui.open(id)
		ui.step(0.2)
	end
	local opened = Kit.registrySize()
	for _ = 1, 5 do
		local build = table.clone(app.state:activeBuild())
		app.state:applyProfile({ kind = "patch", data = { builds = { [build.id] = build } } })
		ui.step(0.5)
	end
	expect.equal(Kit.registrySize(), opened, "refreshes replace handlers instead of adding")
	cleanup(app, ui)
	expect.equal(Kit.registrySize(), baseline, "destroy forgets everything")
end)

T.it("settings send volumes, units and toggles", function()
	local app = makeApp(makeProfile())
	local ui = makeInterface(app)
	ui.open("settings")
	local frame = ui.current().frame
	expect.equal(#findAll(frame, "^Volume_"), 6, "six volume sliders")
	press(find(find(frame, "Volume_master"), "Plus"))
	local r = lastRequest(app)
	expect.equal(r.action, "SetSettings", "settings request")
	expect.near(r.payload.volumes.master, 0.85, 1e-6, "master up one step")
	expect.near(app.state:settings().volumes.master, 0.85, 1e-6, "applied locally at once")
	press(find(find(frame, "Units"), "Option2"))
	expect.equal(lastRequest(app).payload.units, "Imperial", "imperial")
	press(find(find(frame, "Toggle_fastInstall"), "Switch"))
	expect.equal(lastRequest(app).payload.fastInstall, true, "fast install on")
	expect.truthy(find(frame, "AudioMissing"), "silent game explained while audio is not uploaded")
	cleanup(app, ui)
end)

T.it("paint previews on the engine, charges on apply and restores on close", function()
	local app = makeApp(makeProfile("i4_na_20"))
	local ui = makeInterface(app)
	local view = app.stations:ownStation().view
	ui.open("paint")
	local frame = ui.current().frame
	press(find(frame, "Color_Red"))
	expect.equal(view.paint.Block and view.paint.Block.color, "Red", "previewed on the engine")
	expect.equal(#app.requests, 0, "preview is free")
	press(find(ui.current().frame, "Apply"))
	local r = lastRequest(app)
	expect.equal(r.action, "Paint", "paint request")
	expect.equal(r.payload.zone, "Block", "zone")
	expect.equal(r.payload.color, "Red", "colour")
	ui.close()
	expect.equal(view.paint.Block, nil, "preview removed (build unpainted)")

	ui.open("paint")
	press(findText(ui.current().frame, "Bay"))
	local option = find(ui.current().frame, "Option_Epoxy")
	expect.truthy(option, "bay option")
	press(option)
	r = lastRequest(app)
	expect.equal(r.action, "SetWorkshop", "bay request")
	expect.equal(r.payload.key, "floor", "floor")
	expect.equal(r.payload.value, "Epoxy", "epoxy")
	expect.truthy(find(ui.current().frame, "Option_Concrete"):GetAttribute("Disabled"), "current option disabled")
	cleanup(app, ui)
end)

T.it("dyno panel runs, draws live curves and shows the result", function()
	local app = makeApp(makeProfile("i4_na_20"))
	local ui = makeInterface(app)
	ui.open("dyno")
	press(find(ui.current().frame, "RunAbort"))
	expect.equal(lastRequest(app).action, "RunDyno", "run requested")
	app.state:applyDyno({ kind = "start", userId = ME, startRpm = 2000, endRpm = 7000, redline = 7000 })
	ui.step(0.2)
	local samples = {}
	for rpm = 2000, 7000, 250 do
		table.insert(samples, { rpm = rpm, torque = 180 + 20 * math.sin(rpm / 2000), boost = 0 })
	end
	app.state:applyDyno({ kind = "progress", userId = ME, phase = "Sweep", target = 7000, samples = samples })
	ui.step(0.2)
	local lines = find(ui.current().frame, "Lines")
	expect.truthy(lines and #lines:GetChildren() > 10, "live curves drawn")
	local curve = Dyno.curve(samples)
	local peakHp, peakHpRpm, peakTq, peakTqRpm = Dyno.peaks(curve)
	app.state:applyDyno({
		kind = "result",
		userId = ME,
		valid = true,
		reward = 750,
		summary = {
			peakHp = peakHp,
			peakHpRpm = peakHpRpm,
			peakTorque = peakTq,
			peakTorqueRpm = peakTqRpm,
			maxEgt = 820,
			minLambda = 0.86,
			curve = curve,
		},
	})
	ui.step(0.2)
	local result = find(ui.current().frame, "Result")
	expect.truthy(result, "result card")
	expect.truthy(find(result, "PeakHp"), "peak power")
	expect.truthy(hasText(result, "$750"), "payout shown")
	cleanup(app, ui)
end)

T.it("progress, leaderboards and engine panels send their requests", function()
	local app = makeApp(makeProfile("i4_na_20"))
	local ui = makeInterface(app)
	ui.open("progress")
	press(find(ui.current().frame, "ClaimDaily"))
	expect.equal(lastRequest(app).action, "ClaimDaily", "daily claim")

	app.state:applyLeaderboards({
		boards = { Overall = { { rank = 1, userId = OTHER, name = "Rival", hp = 412, engine = "NA V10" } } },
		names = { Overall = "Overall" },
		order = { "Overall" },
	})
	app.state:applyStation({
		kind = "update",
		station = {
			userId = OTHER,
			displayName = "Rival",
			bay = 5,
			build = { private = true, engineId = "v10_na_52", name = "Private build" },
		},
	})
	ui.open("boards")
	local frame = ui.current().frame
	expect.truthy(hasText(frame, "Rival"), "entry shown")
	expect.truthy(hasText(frame, "Private build"), "private build stays covered")
	local visits = findAll(frame, "^Visit$")
	expect.truthy(#visits >= 2, "own and rival stations")
	local visited = false
	for _, button in visits do
		if button.Text == "Visit" then
			press(button)
			visited = true
		end
	end
	expect.truthy(visited, "visit pressed")
	local saw = false
	for _, call in app.calls do
		if call[1] == "visit" and call[2] == OTHER then
			saw = true
		end
	end
	expect.truthy(saw, "visited the rival")
	expect.equal(ui.current(), nil, "panel closes to show the engine")

	ui.open("engine")
	press(find(ui.current().frame, "StartStop"))
	expect.equal(lastRequest(app).action, "StartEngine", "start")
	expect.truthy(find(ui.current().frame, "Repair"):GetAttribute("Disabled"), "nothing to repair on a new engine")
	local rows = EngineControl.readings({ rpm = 3000, torque = 200, map = 180, turbos = { 1 } }, "Metric", false)
	local hasBoost = false
	for _, row in rows do
		if row[1] == "Boost" then
			hasBoost = true
			expect.truthy(string.find(row[2], "bar", 1, true), "boost in bar")
		end
	end
	expect.truthy(hasBoost, "boost row for turbo engines")
	cleanup(app, ui)
end)

------------------------------------------------------------------------------
-- HUD
------------------------------------------------------------------------------

T.it("hud shows the build, toasts, gauges and drives the mode buttons", function()
	local app = makeApp(makeProfile("i4_t_20"))
	local ui = makeInterface(app)
	local hud = ui.hud
	ui.step(0.3)
	expect.truthy(hasText(hud.topBar, "i4") or hasText(hud.topBar, EngineDefinitions.byId.i4_t_20.name), "build name")
	expect.truthy(hasText(hud.topBar, "$"), "money")
	for i = 1, Hud.MAX_TOASTS + 3 do
		app.state:notify("Info", "toast " .. i)
	end
	expect.equal(hud.toastCount(), Hud.MAX_TOASTS, "toasts capped")
	-- Gauges for an inspected, running engine.
	app.fakeInspected = {
		own = true,
		userId = ME,
		name = "Me",
		feed = {
			get = function()
				return {
					running = true,
					rpm = 7400,
					throttle = 1,
					torque = 250,
					map = 230,
					boostTarget = 120,
					turbos = { 90000 },
					coolant = 96,
					oil = 110,
					oilPressure = 4,
					egt = 880,
					lambda = 0.82,
					limiter = true,
				}
			end,
		},
	}
	-- The same running engine is the player's own (Start/Stop follows it).
	app.stations.ownStation = function()
		return app.fakeInspected
	end
	hud.refreshClock = 0
	ui.step(0.3)
	expect.truthy(hud.gauges.Visible, "gauges visible")
	expect.truthy(find(hud.gauges, "Light_limiter"), "limiter light")
	local rpm = find(find(hud.gauges, "Rpm"), "Value")
	expect.equal(rpm.Text, "7400", "rpm readout")
	expect.truthy(find(hud.gauges, "Boost").Visible, "boost meter for a turbo engine")
	-- Mode buttons call the app.
	press(hud.buttons.inspect)
	expect.equal(app.modes.inspectBay, OWN_BAY, "inspect")
	press(hud.buttons.control)
	expect.truthy(app.modes.engineControl, "control on")
	hud.refreshClock = 0
	ui.step(0.3)
	expect.truthy(hud.buttons.views.exploded.Visible, "view buttons while inspecting")
	press(hud.buttons.views.cutaway)
	expect.truthy(app.modes.cutaway, "cutaway")
	press(hud.buttons.start)
	expect.equal(lastRequest(app).action, "StopEngine", "stop while running")
	cleanup(app, ui)
end)

T.it("touch controls appear in engine control and release on exit", function()
	local app = makeApp(makeProfile("i4_na_20"))
	local ui = makeInterface(app, { touch = true })
	local hud = ui.hud
	ui.step(0.3)
	expect.falsy(hud.touch.Visible, "hidden without engine control")
	app.modes.engineControl = true
	hud.refreshClock = 0
	ui.step(0.3)
	expect.truthy(hud.touch.Visible, "pedal shown")
	Kit.fire(hud.launch, "InputBegan", { UserInputType = Enum.UserInputType.Touch, Position = Vector3.new() })
	expect.equal(app.calls[#app.calls][1], "launch", "launch pressed")
	expect.equal(app.calls[#app.calls][2], true, "launch on")
	Kit.fire(hud.launch, "InputEnded", { UserInputType = Enum.UserInputType.Touch, Position = Vector3.new() })
	expect.equal(app.calls[#app.calls][2], false, "launch released")
	app.modes.engineControl = false
	hud.refreshClock = 0
	ui.step(0.3)
	expect.falsy(hud.touch.Visible, "hidden again")
	local released = false
	for _, call in app.calls do
		if call[1] == "touch" and call[2] == 0 then
			released = true
		end
	end
	expect.truthy(released, "pedal released when hidden")
	cleanup(app, ui)
end)

T.it("compact layout moves the navigation to the bottom and the panel into a sheet", function()
	local app = makeApp(makeProfile("i4_na_20"))
	local ui = makeInterface(app, { viewport = Vector2.new(844, 390), touch = true })
	expect.equal(ui.nav.Position.Y.Scale, 1, "nav along the bottom")
	expect.equal(ui.nav.Size.X.Scale, 1, "full width")
	ui.open("builds")
	expect.equal(ui.host.Size.X.Scale, 1, "sheet spans the width")
	ui.step(0.3)
	expect.falsy(ui.hud.modes.Visible, "mode buttons hidden behind the sheet")
	ui.close()
	ui.hud.refreshClock = 0
	ui.step(0.3)
	expect.truthy(ui.hud.modes.Visible, "mode buttons back")
	local scale = ui.gui:FindFirstChildOfClass("UIScale")
	expect.truthy(scale.Scale < 1, "scaled for the phone")
	cleanup(app, ui)
end)
