--!strict
-- Dyno: warm-up and a full-throttle sweep run by the same simulation that
-- drives the sound and animation. Live power/torque curves, peaks, the
-- result with its payout, and comparison with earlier runs.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Units = require(Shared.Engine.Units)
local UI = script.Parent.Parent
local Kit = require(UI.Kit)
local Theme = require(UI.Theme)
local Fmt = require(UI.Fmt)
local Panel = require(UI.Panel)
local Graph = require(UI.Graph)

local Dyno = {}

Dyno.PHASES = {
	Starting = "Starting the engine",
	Warmup = "Warming up to operating temperature",
	Stabilize = "Stabilising at the start RPM",
	Sweep = "Full-throttle sweep",
	Cooldown = "Cooling down",
	Done = "Finished",
	Aborted = "Aborted",
}

-- Curve points { rpm, hp, torqueNm, boost } from live samples or a stored
-- result (pure; tested).
function Dyno.curve(source: any): { { number } }
	local out = {}
	if type(source) ~= "table" then
		return out
	end
	if source.curve then
		for _, p in source.curve do
			table.insert(out, { p[1], p[2], p[3], p[4] or 0 })
		end
	else
		for _, s in source do
			if type(s) == "table" and type(s.rpm) == "number" then
				table.insert(
					out,
					{ s.rpm, s.hp or Units.hpFromTorque(s.torque or 0, s.rpm), s.torque or 0, s.boost or 0 }
				)
			end
		end
		table.sort(out, function(a, b)
			return a[1] < b[1]
		end)
	end
	return out
end

-- Peak power and torque of a curve: hp, hpRpm, torque, torqueRpm.
function Dyno.peaks(curve: { { number } }): (number, number, number, number)
	local hp, hpRpm, tq, tqRpm = 0, 0, 0, 0
	for _, p in curve do
		if p[2] > hp then
			hp, hpRpm = p[2], p[1]
		end
		if p[3] > tq then
			tq, tqRpm = p[3], p[1]
		end
	end
	return hp, hpRpm, tq, tqRpm
end

function Dyno.new(ctx: Panel.Ctx): Panel.Panel
	local root, body = Panel.scrolling("Dyno")
	local state = ctx.state
	local graph = Graph.new({ height = 230, xLabel = "RPM" })
	local showIndex = 1
	local compareIndex: number? = 2
	local liveCount = -1
	local liveLabel: TextLabel? = nil
	local panel: Panel.Panel

	local function draw(main: { { number } }, other: { { number } }?, redline: number)
		local units = ctx.units()
		local series: { Graph.Series } = {}
		local function add(curve: { { number } }, dim: boolean)
			local hp, tq = {}, {}
			for _, p in curve do
				table.insert(hp, { p[1], p[2] })
				table.insert(tq, { p[1], Fmt.torqueValue(p[3], units) })
			end
			table.insert(series, {
				points = hp,
				color = if dim then Theme.colors.previous else Theme.colors.power,
				axis = "left",
				thickness = if dim then 2 else 3,
				transparency = if dim then 0.35 else 0,
			})
			table.insert(series, {
				points = tq,
				color = if dim then Theme.colors.previous else Theme.colors.torque,
				axis = "right",
				thickness = if dim then 2 else 3,
				transparency = if dim then 0.35 else 0,
			})
		end
		if other then
			add(other, true)
		end
		add(main, false)
		local maxHp, maxTq = 0, 0
		local minRpm, maxRpm = math.huge, 0
		for _, curve in { main, other or {} } do
			for _, p in curve do
				maxHp = math.max(maxHp, p[2])
				maxTq = math.max(maxTq, Fmt.torqueValue(p[3], units))
				minRpm = math.min(minRpm, p[1])
				maxRpm = math.max(maxRpm, p[1])
			end
		end
		if minRpm == math.huge then
			minRpm, maxRpm = 1000, math.max(redline, 2000)
		end
		minRpm = math.floor(minRpm / 500) * 500
		maxRpm = math.max(math.ceil(maxRpm / 500) * 500, minRpm + 1000)
		graph.setLabels("RPM", "hp", Fmt.torqueUnit(units))
		graph.set(series, { minRpm, maxRpm }, Graph.niceMax(maxHp), Graph.niceMax(maxTq))
	end

	local function resultCard(result: any, order: number)
		local units = ctx.units()
		local card = Kit.card({ Name = "Result", LayoutOrder = order, Parent = body }, 4)
		local summary = result.summary
		if not result.valid then
			Kit.label("Run not counted: " .. tostring(result.reason or "invalid"), {
				Name = "Invalid",
				TextColor3 = Theme.colors.danger,
				Parent = card,
			})
		end
		if summary then
			Kit.heading(
				Fmt.power(summary.peakHp, units),
				{ Name = "PeakHp", TextColor3 = Theme.colors.power, Parent = card }
			)
			Kit.stat("Peak power at", Fmt.rpm(summary.peakHpRpm)).Parent = card
			Kit.stat(
				"Peak torque",
				Fmt.torque(summary.peakTorque, units) .. " @ " .. Fmt.rpm(summary.peakTorqueRpm),
				Theme.colors.torque
			).Parent =
				card
			if summary.maxBoost and summary.maxBoost > 1 then
				Kit.stat("Max boost", Fmt.boost(summary.maxBoost, units), Theme.colors.boost).Parent = card
			end
			Kit.stat("Max exhaust temperature", Fmt.temp(summary.maxEgt or 0, units)).Parent = card
			Kit.stat("Richest mixture", Fmt.lambda(summary.minLambda or 1, summary.diesel)).Parent = card
			if (summary.knockSeconds or 0) > 0.05 then
				Kit.stat("Knock", string.format("%.1f s", summary.knockSeconds), Theme.colors.warn).Parent = card
			end
		end
		if result.valid and (result.reward or 0) > 0 then
			Kit.stat("Payout", Fmt.money(result.reward), Theme.colors.good).Parent = card
		end
		if (result.damageTaken or 0) > 0.5 then
			Kit.stat("Damage during the run", string.format("%.0f health", result.damageTaken), Theme.colors.danger).Parent =
				card
		end
		if result.failure then
			Kit.label(tostring(result.failure), { TextColor3 = Theme.colors.danger, Parent = card })
		end
	end

	local function refresh()
		-- The graph persists across refreshes: take it out before clearing.
		graph.frame.Parent = nil
		Kit.clear(body)
		liveLabel = nil
		liveCount = -1
		local build, engine = Panel.activeBuild(state)
		if not build or not engine then
			Panel.empty(body, "Select or create a build first.", "Builds", function()
				ctx.open("builds")
			end)
			return
		end
		local run = state.dyno
		local running = run ~= nil and run.active

		local control = Kit.card({ Name = "Control", LayoutOrder = 0, Parent = body }, 6)
		liveLabel = Kit.heading(
			if running then Dyno.PHASES[run.phase] or run.phase else "Ready",
			{ Name = "Phase", TextSize = Theme.text.label, Parent = control }
		)
		local button = Kit.button(if running then "Abort run" else "Run dyno", function()
			ctx.request(if running then "AbortDyno" else "RunDyno")
		end, if running then "danger" else "primary", { Name = "RunAbort" })
		Kit.buttonRow({ button }).Parent = control
		Kit.muted(
			"The run warms the engine up, holds the start RPM, then sweeps at full throttle to the rev limit. Power is computed from measured torque: hp = lb-ft × RPM / 5252.",
			{ Parent = control }
		)

		graph.frame.LayoutOrder = 1
		graph.frame.Parent = body
		local results = build.results or {}
		local units = ctx.units()
		if running then
			draw(Dyno.curve(run.samples), nil, engine.redline)
		elseif results[showIndex] then
			local other = if compareIndex and compareIndex ~= showIndex then results[compareIndex] else nil
			draw(Dyno.curve(results[showIndex]), if other then Dyno.curve(other) else nil, engine.redline)
		else
			draw({}, nil, engine.redline)
		end
		local legend = Kit.stack({ LayoutOrder = 2, Parent = body }, "x", 10)
		legend.Size = UDim2.new(1, 0, 0, 20)
		Kit.pill("Power (hp)", Theme.colors.power).Parent = legend
		Kit.pill("Torque (" .. Fmt.torqueUnit(units) .. ")", Theme.colors.torque).Parent = legend
		if not running and compareIndex and results[compareIndex] and compareIndex ~= showIndex then
			Kit.pill("Comparison", Theme.colors.previous).Parent = legend
		end

		local last = state.lastDyno
		if not running and last and last.result then
			resultCard(last.result, 3)
		end

		if #results > 0 then
			local history = Kit.card({ Name = "History", LayoutOrder = 4, Parent = body }, 4)
			Kit.label("SAVED RUNS (this build)", {
				FontFace = Theme.fontBold,
				TextColor3 = Theme.colors.faint,
				TextSize = Theme.text.small,
				Parent = history,
			})
			for i, result in results do
				local row = Kit.stack({ Name = "Run" .. i, Parent = history }, "y", 2)
				Kit.stat(
					string.format("%d. %s", i, result.label or ("Run " .. i)),
					Fmt.power(result.peakHp, units) .. "  ·  " .. Fmt.torque(result.peakTorque, units),
					if i == showIndex then Theme.colors.accent else Theme.colors.text
				).Parent =
					row
				local show = Kit.button("Show", function()
					showIndex = i
					if compareIndex == i then
						compareIndex = nil
					end
					panel.refresh()
				end, if i == showIndex then "primary" else "ghost", { Name = "Show" })
				local compare = Kit.button(if compareIndex == i then "Comparing" else "Compare", function()
					compareIndex = if compareIndex == i then nil else i
					panel.refresh()
				end, if compareIndex == i then "secondary" else "ghost", { Name = "Compare" })
				Kit.buttonRow({ show, compare }).Parent = row
			end
			if build.bestResult then
				Kit.stat("Best ever on this build", Fmt.power(build.bestResult.peakHp, units), Theme.colors.good).Parent =
					history
			end
		end
	end

	panel = {
		id = "dyno",
		title = "Dyno",
		frame = root,
		refresh = refresh,
		step = function(_dt: number)
			local run = state.dyno
			if run and run.active then
				local label = liveLabel
				if label then
					local text = Dyno.PHASES[run.phase] or run.phase
					if run.phase == "Sweep" and #run.samples > 0 then
						local last = run.samples[#run.samples]
						text ..= string.format("  ·  %s  ·  %.0f hp", Fmt.rpm(last.rpm), last.hp or 0)
					end
					label.Text = text
				end
				if #run.samples ~= liveCount then
					liveCount = #run.samples
					local _, engine = Panel.activeBuild(state)
					draw(Dyno.curve(run.samples), nil, if engine then engine.redline else 7000)
				end
			end
		end,
		watches = Panel.set("builds", "activeBuild", "dyno", "settings"),
		opened = function()
			showIndex = 1
			compareIndex = 2
		end,
	}
	return panel
end

return Dyno
