--!strict
-- Turbo / airflow diagram of the active build: where the air goes from the
-- filter to the cylinders and out through the exhaust, with the real
-- layout (naturally aspirated, single, twin or compound turbos), the
-- intercooler, wastegate bypass and blow-off valve, and live values from
-- the simulation on each component. Flow dots move with the mass flow.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Units = require(Shared.Engine.Units)
local UI = script.Parent.Parent
local Kit = require(UI.Kit)
local Theme = require(UI.Theme)
local Fmt = require(UI.Fmt)
local Panel = require(UI.Panel)
local Graph = require(UI.Graph)

local Airflow = {}

export type Node = { id: string, label: string, x: number, y: number, kind: string, unit: number? }
export type Edge = { from: string, to: string, kind: string } -- "air" | "charge" | "exhaust" | "bypass" | "vent"

-- Diagram of a build (pure; tested). Coordinates are fractions of the
-- canvas; intake runs left to right along the top, exhaust right to left
-- along the bottom.
function Airflow.diagram(engine: any, spec: any): ({ Node }, { Edge })
	local nodes: { Node } = {}
	local edges: { Edge } = {}
	local function node(id: string, label: string, x: number, y: number, kind: string, unit: number?)
		table.insert(nodes, { id = id, label = label, x = x, y = y, kind = kind, unit = unit })
	end
	local function edge(from: string, to: string, kind: string)
		table.insert(edges, { from = from, to = to, kind = kind })
	end
	local config = spec.turboConfig or "NA"
	local diesel = engine.fuel == "Diesel"
	local intakeEnd = if spec.itb then "Individual throttles" elseif diesel then "Intake manifold" else "Throttle body"

	node("filter", "Air filter", 0.08, 0.16, "intake")
	node("engine", engine.name, 0.86, 0.5, "engine")
	node("throttle", intakeEnd, 0.70, 0.16, "throttle")
	edge("throttle", "engine", "charge")
	node("tail", if spec.sound and spec.sound.hasMuffler then "Muffler" else "Open exhaust", 0.08, 0.84, "tail")

	if config == "NA" then
		edge("filter", "throttle", "air")
		node("headers", if spec.equalLength then "Equal-length headers" else "Exhaust manifold", 0.62, 0.84, "exhaust")
		edge("engine", "headers", "exhaust")
		node("pipe", "Down-pipe & cat", 0.35, 0.84, "exhaust")
		edge("headers", "pipe", "exhaust")
		edge("pipe", "tail", "exhaust")
		return nodes, edges
	end

	local hasIc = (spec.intercooler and spec.intercooler.effectiveness or 0) > 0
	if hasIc then
		node(
			"ic",
			if spec.intercooler.airToWater then "Water intercooler" else "Intercooler",
			0.52,
			0.16,
			"intercooler"
		)
		edge("ic", "throttle", "charge")
	end
	local chargeTarget = if hasIc then "ic" else "throttle"
	node("manifold", "Exhaust manifold", 0.66, 0.84, "exhaust")
	edge("engine", "manifold", "exhaust")
	node("pipe", "Down-pipe", 0.14 + 0.1, 0.84, "exhaust")
	edge("pipe", "tail", "exhaust")

	if config == "Compound" then
		-- Series: LP compressor feeds the HP compressor; exhaust drives HP then LP.
		node("comp2", "LP compressor", 0.22, 0.16, "compressor", 2)
		node("comp1", "HP compressor", 0.37, 0.16, "compressor", 1)
		edge("filter", "comp2", "air")
		edge("comp2", "comp1", "charge")
		edge("comp1", chargeTarget, "charge")
		node("turb1", "HP turbine", 0.5, 0.84, "turbine", 1)
		node("turb2", "LP turbine", 0.37, 0.84, "turbine", 2)
		edge("manifold", "turb1", "exhaust")
		edge("turb1", "turb2", "exhaust")
		edge("turb2", "pipe", "exhaust")
		node("wastegate", "Wastegate", 0.44, 0.66, "wastegate")
		edge("manifold", "wastegate", "bypass")
		edge("wastegate", "pipe", "bypass")
	elseif config == "Twin" then
		node("comp1", "Compressor A", 0.3, 0.08, "compressor", 1)
		node("comp2", "Compressor B", 0.3, 0.26, "compressor", 2)
		edge("filter", "comp1", "air")
		edge("filter", "comp2", "air")
		edge("comp1", chargeTarget, "charge")
		edge("comp2", chargeTarget, "charge")
		node("turb1", "Turbine A", 0.45, 0.76, "turbine", 1)
		node("turb2", "Turbine B", 0.45, 0.92, "turbine", 2)
		edge("manifold", "turb1", "exhaust")
		edge("manifold", "turb2", "exhaust")
		edge("turb1", "pipe", "exhaust")
		edge("turb2", "pipe", "exhaust")
		node("wastegate", "Wastegates", 0.58, 0.64, "wastegate")
		edge("manifold", "wastegate", "bypass")
		edge("wastegate", "pipe", "bypass")
	else
		node("comp1", "Compressor", 0.3, 0.16, "compressor", 1)
		edge("filter", "comp1", "air")
		edge("comp1", chargeTarget, "charge")
		node("turb1", "Turbine", 0.45, 0.84, "turbine", 1)
		edge("manifold", "turb1", "exhaust")
		edge("turb1", "pipe", "exhaust")
		node(
			"wastegate",
			if spec.wastegate and spec.wastegate.external then "External wastegate" else "Wastegate",
			0.55,
			0.64,
			"wastegate"
		)
		edge("manifold", "wastegate", "bypass")
		edge("wastegate", "pipe", "bypass")
	end
	-- The turbine shaft drives the compressor of the same unit.
	for _, n in nodes do
		if n.kind == "turbine" then
			edge(n.id, "comp" .. tostring(n.unit), "shaft")
		end
	end
	local bov = spec.bov and spec.bov.kind or "None"
	if bov ~= "None" then
		node("bov", "Blow-off valve (" .. bov .. ")", 0.52, 0.36, "bov")
		edge(chargeTarget, "bov", "vent")
	end
	if spec.wastegate and spec.wastegate.vented then
		node("screamer", "Screamer pipe", 0.56, 0.5, "vent")
		edge("wastegate", "screamer", "vent")
	end
	return nodes, edges
end

local EDGE_COLORS = {
	air = Color3.fromRGB(120, 180, 255),
	charge = Color3.fromRGB(80, 150, 255),
	exhaust = Color3.fromRGB(255, 120, 60),
	bypass = Color3.fromRGB(255, 180, 80),
	vent = Color3.fromRGB(200, 200, 210),
	shaft = Color3.fromRGB(140, 140, 150),
}

function Airflow.new(ctx: Panel.Ctx): Panel.Panel
	local root, body = Panel.scrolling("Airflow")
	local state = ctx.state
	local canvas: Frame? = nil
	local values: { [string]: TextLabel } = {}
	local dots: { { frame: Frame, edge: Edge, a: Vector2, b: Vector2, phase: number } } = {}
	local positions: { [string]: Vector2 } = {}
	local nodesById: { [string]: Node } = {}
	local currentKey = ""
	local panel: Panel.Panel

	local function size(frame: Frame): (number, number)
		local ok, s = pcall(function()
			return frame.AbsoluteSize
		end)
		if ok and s and s.X > 10 then
			return s.X, s.Y
		end
		return 420, 340
	end

	local function draw(engine: any, spec: any)
		Kit.clear(body)
		table.clear(values)
		table.clear(dots)
		table.clear(positions)
		table.clear(nodesById)
		local nodes, edges = Airflow.diagram(engine, spec)
		local frame = Kit.new("Frame", {
			Name = "Diagram",
			BackgroundColor3 = Theme.colors.background,
			BorderSizePixel = 0,
			Size = UDim2.new(1, 0, 0, 340),
			LayoutOrder = 1,
			ClipsDescendants = true,
			Parent = body,
		}, { Kit.corner(8) })
		canvas = frame
		for _, n in nodes do
			nodesById[n.id] = n
		end
		local edgeFrames: { { frame: Frame, edge: Edge } } = {}
		for _, e in edges do
			if nodesById[e.from] and nodesById[e.to] then
				local line = Kit.new("Frame", {
					Name = "Edge_" .. e.from .. "_" .. e.to,
					BackgroundColor3 = EDGE_COLORS[e.kind] or Theme.colors.stroke,
					BackgroundTransparency = if e.kind == "shaft" then 0.5 else 0.25,
					BorderSizePixel = 0,
					AnchorPoint = Vector2.new(0.5, 0.5),
					Parent = frame,
				})
				table.insert(edgeFrames, { frame = line, edge = e })
				if e.kind ~= "shaft" then
					for k = 1, 2 do
						local dot = Kit.new("Frame", {
							BackgroundColor3 = EDGE_COLORS[e.kind],
							BorderSizePixel = 0,
							Size = UDim2.new(0, 6, 0, 6),
							AnchorPoint = Vector2.new(0.5, 0.5),
							ZIndex = 2,
							Parent = frame,
						}, { Kit.corner(3) })
						table.insert(
							dots,
							{ frame = dot, edge = e, a = Vector2.new(0, 0), b = Vector2.new(0, 0), phase = (k - 1) / 2 }
						)
					end
				end
			end
		end
		-- Lines are placed in pixels, so they follow the canvas size.
		local function relayout()
			local width, height = size(frame)
			for _, n in nodes do
				positions[n.id] = Vector2.new(n.x * width, n.y * height)
			end
			for _, item in edgeFrames do
				local a, b = positions[item.edge.from], positions[item.edge.to]
				local cx, cy, length, angle = Graph.segment(a.X, a.Y, b.X, b.Y)
				item.frame.Position = UDim2.new(0, cx, 0, cy)
				item.frame.Size = UDim2.new(0, length, 0, if item.edge.kind == "shaft" then 2 else 4)
				item.frame.Rotation = angle
			end
			for _, dot in dots do
				dot.a = positions[dot.edge.from]
				dot.b = positions[dot.edge.to]
			end
		end
		relayout()
		Kit.onChanged(frame, "AbsoluteSize", relayout)
		for _, n in nodes do
			local box = Kit.new("Frame", {
				Name = "Node_" .. n.id,
				BackgroundColor3 = if n.kind == "engine" then Theme.colors.accentDark else Theme.colors.raised,
				BorderSizePixel = 0,
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.new(n.x, 0, n.y, 0),
				Size = UDim2.new(0, if n.kind == "engine" then 96 else 92, 0, 40),
				ZIndex = 3,
				Parent = frame,
			}, { Kit.corner(6), Kit.stroke(), Kit.padding(3, 4), Kit.list("y", 0) })
			Kit.label(n.label, {
				TextSize = 10,
				FontFace = Theme.fontMedium,
				TextXAlignment = Enum.TextXAlignment.Center,
				ZIndex = 3,
				Parent = box,
			})
			values[n.id] = Kit.label("", {
				Name = "Value",
				TextSize = 10,
				TextColor3 = Theme.colors.muted,
				TextXAlignment = Enum.TextXAlignment.Center,
				ZIndex = 3,
				Parent = box,
			})
		end

		-- Explanation of this layout.
		local card = Kit.card({ Name = "Explain", LayoutOrder = 2, Parent = body }, 4)
		local config = spec.turboConfig or "NA"
		local text = if config == "NA"
			then "Naturally aspirated: the pistons draw air in at atmospheric pressure. Power depends on how well the intake, cams and exhaust let the engine breathe."
			elseif
				config == "Single"
			then "One turbocharger: exhaust spins the turbine, which drives the compressor on the same shaft. The wastegate bypasses exhaust around the turbine to hold the boost target."
			elseif
				config == "Twin"
			then "Parallel twin turbos: each bank drives its own smaller turbo. Smaller wheels spin up faster than one big unit of the same total flow."
			else "Compound (series) turbos: the large low-pressure stage feeds the small high-pressure stage, so pressure ratios multiply. Instant response from the small stage, high-RPM airflow from the large one."
		Kit.label(text, { TextSize = Theme.text.small, TextColor3 = Theme.colors.muted, Parent = card })
		for i, unit in spec.turbos or {} do
			Kit.stat(
				string.format("Turbo %d%s", i, if unit.stage then " (" .. unit.stage .. " stage)" else ""),
				string.format(
					"PR %.1f, %s bearing, %s rpm max",
					unit.prMax or 0,
					tostring(unit.bearing or "?"),
					Fmt.thousands(unit.maxRpm or 0)
				)
			).Parent =
				card
		end
		if spec.isTurbo then
			Kit.stat("Intercooler", string.format("%.0f%% effective", (spec.intercooler.effectiveness or 0) * 100)).Parent =
				card
			Kit.stat("Blow-off valve", (spec.bov and spec.bov.kind) or "None").Parent = card
			if (spec.bov and spec.bov.kind or "None") == "None" then
				Kit.muted(
					"No blow-off valve: lifting off at boost makes the compressor surge (flutter), which wears the turbo.",
					{ Parent = card }
				)
			end
		end
	end

	local function refresh()
		local build, engine, spec = Panel.activeBuild(state)
		if not build or not engine or not spec then
			currentKey = ""
			Kit.clear(body)
			Panel.empty(body, "Select or create a build first.", "Builds", function()
				ctx.open("builds")
			end)
			return
		end
		local parts = {}
		for slot, partId in build.installed do
			table.insert(parts, slot .. "=" .. partId)
		end
		table.sort(parts)
		local key = engine.id .. table.concat(parts, ",")
		if key ~= currentKey or not canvas then
			currentKey = key
			draw(engine, spec)
		end
	end

	panel = {
		id = "turbo",
		title = "Airflow & turbo",
		frame = root,
		refresh = refresh,
		step = function(dt: number)
			local station = ctx.app and ctx.app.stations and ctx.app.stations:ownStation()
			local t = (station and station.feed:get()) or {}
			local units = ctx.units()
			local running = t.running == true
			local boost = math.max(0, (t.map or Units.P_ATM) - Units.P_ATM)
			local turbos = t.turbos or {}
			local function set(id: string, text: string)
				local label = values[id]
				if label then
					label.Text = text
				end
			end
			set("filter", if running then Fmt.percent(t.throttle or 0) .. " pedal" else "")
			set("engine", if running then Fmt.rpm(t.rpm or 0) else "stopped")
			set("throttle", if running then Fmt.boost(boost, units) else "")
			set("ic", Fmt.temp(t.chargeTemp or 25, units))
			set("comp1", if turbos[1] then Fmt.percent(turbos[1]) .. " speed" else "")
			set("comp2", if turbos[2] then Fmt.percent(turbos[2]) .. " speed" else "")
			-- Turbines share their compressor's shaft.
			set("turb1", if turbos[1] then Fmt.percent(turbos[1]) .. " speed" else "")
			set("turb2", if turbos[2] then Fmt.percent(turbos[2]) .. " speed" else "")
			set("headers", Fmt.temp(t.egt or 20, units))
			set("manifold", Fmt.temp(t.egt or 20, units))
			set("wastegate", Fmt.percent(t.wastegate or 0) .. " open")
			set("bov", if (t.bov or 0) > 0.05 then "venting" else "closed")
			if (t.surge or 0) > 0.2 then
				set("comp1", "SURGE")
			end
			-- Flow animation: speed follows engine air flow (RPM x manifold pressure).
			local flow = if running
				then math.clamp((t.rpm or 0) / 7000 * ((t.map or Units.P_ATM) / Units.P_ATM), 0.05, 3)
				else 0
			for _, dot in dots do
				local rate = flow
				if dot.edge.kind == "bypass" then
					rate *= (t.wastegate or 0)
				elseif dot.edge.kind == "vent" then
					rate *= (t.bov or 0) + (t.wastegate or 0) * 0.5
				end
				dot.phase = (dot.phase + dt * rate * 0.8) % 1
				dot.frame.Visible = rate > 0.01
				local p = dot.a:Lerp(dot.b, dot.phase)
				dot.frame.Position = UDim2.new(0, p.X, 0, p.Y)
			end
		end,
		watches = Panel.set("builds", "activeBuild"),
		closed = function()
			currentKey = ""
		end,
	}
	return panel
end

return Airflow
