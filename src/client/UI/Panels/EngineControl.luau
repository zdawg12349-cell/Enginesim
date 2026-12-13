--!strict
-- Engine: start/stop and throttle control, live readings, active warnings
-- with their explanations, component health with the cause of any damage,
-- and repairs / rebuilds priced from the parts involved.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Damage = require(Shared.Engine.Damage)
local Compatibility = require(Shared.Engine.Compatibility)
local Progression = require(Shared.Data.Progression)
local Units = require(Shared.Engine.Units)
local UI = script.Parent.Parent
local Kit = require(UI.Kit)
local Theme = require(UI.Theme)
local Fmt = require(UI.Fmt)
local Panel = require(UI.Panel)

local EngineControl = {}

-- Live readings shown for a telemetry table (pure; tested).
function EngineControl.readings(t: { [string]: any }, units: string, diesel: boolean): { { string } }
	local rpm = t.rpm or 0
	local torque = t.torque or 0
	local hp = if rpm > 0 then Units.hpFromTorque(math.max(torque, 0), rpm) else 0
	local boost = math.max(0, (t.map or Units.P_ATM) - Units.P_ATM)
	local rows = {
		{ "Engine speed", Fmt.rpm(rpm) },
		{ "Throttle", Fmt.percent(t.throttle or 0) },
		{ "Torque", Fmt.torque(torque, units) },
		{ "Power", Fmt.power(hp, units) },
		{ "Coolant", Fmt.temp(t.coolant or 20, units) },
		{ "Oil temperature", Fmt.temp(t.oil or 20, units) },
		{ "Oil pressure", Fmt.pressureBar(t.oilPressure or 0, units) },
		{ "Exhaust gas", Fmt.temp(t.egt or 20, units) },
		{ "Mixture", Fmt.lambda(t.lambda or 1, diesel) },
		{ "Ignition timing", string.format("%.1f° BTDC", t.timing or 0) },
	}
	if t.turbos then
		table.insert(rows, { "Boost", Fmt.boost(boost, units) })
		table.insert(rows, { "Charge air", Fmt.temp(t.chargeTemp or 25, units) })
	end
	if (t.knockRetard or 0) > 0.05 then
		table.insert(rows, { "Knock retard", string.format("%.1f°", t.knockRetard) })
	end
	return rows
end

function EngineControl.new(ctx: Panel.Ctx): Panel.Panel
	local root, body = Panel.scrolling("Engine")
	local state = ctx.state
	local readingLabels: { [string]: TextLabel } = {}
	local statusLabel: TextLabel? = nil
	local panel: Panel.Panel

	local function telemetry(): { [string]: any }?
		local station = ctx.app and ctx.app.stations and ctx.app.stations:ownStation()
		return station and station.feed:get()
	end

	local function statusText(t: { [string]: any }?): (string, Color3)
		local details = state.engine
		if details and details.failed then
			return "FAILED — " .. tostring(details.failure or "engine damaged"), Theme.colors.danger
		elseif not t then
			return "Stopped", Theme.colors.muted
		elseif t.cranking then
			return "Cranking…", Theme.colors.warn
		elseif t.running then
			return if t.limiter then "Running — on the limiter" else "Running", Theme.colors.good
		end
		return "Stopped", Theme.colors.muted
	end

	local function refresh()
		Kit.clear(body)
		table.clear(readingLabels)
		local build, engine = Panel.activeBuild(state)
		if not build or not engine then
			Panel.empty(body, "Select or create a build first.", "Builds", function()
				ctx.open("builds")
			end)
			return
		end
		local details = state.engine
		local t = telemetry()
		local running = t ~= nil and (t.running or t.cranking)

		-- Control.
		local control = Kit.card({ Name = "Control", LayoutOrder = 0, Parent = body })
		local text, color = statusText(t)
		statusLabel =
			Kit.heading(text, { Name = "Status", TextColor3 = color, TextSize = Theme.text.label, Parent = control })
		local canStart, missing = Compatibility.canStart(engine, build.installed)
		local start = Kit.button(if running then "Stop engine" else "Start engine", function()
			ctx.request(if running then "StopEngine" else "StartEngine")
		end, if running then "danger" else "good", { Name = "StartStop" })
		if not running and not canStart then
			Kit.setEnabled(start, false, missing[1])
		end
		local controlling = ctx.app ~= nil and ctx.app.modes ~= nil and ctx.app.modes.engineControl == true
		local throttle = Kit.button(if controlling then "Release controls (F)" else "Take the throttle (F)", function()
			if ctx.app then
				ctx.app:setEngineControl(not controlling)
				panel.refresh()
			end
		end, "secondary", { Name = "Control" })
		Kit.buttonRow({ start, throttle }).Parent = control
		if not running and not canStart then
			for i, why in missing do
				if i > 3 then
					break
				end
				Kit.muted("• " .. why, { Parent = control })
			end
		end
		Kit.muted(
			if ctx.touch
				then "Hold the pedal on the right to rev; tap LAUNCH to arm launch control."
				else "W / ↑ / R2: throttle (Shift for half). Space / X: launch. 1–9: hold a throttle position, 0 releases.",
			{ Parent = control }
		)

		-- Live readings.
		local live = Kit.card({ Name = "Live", LayoutOrder = 1, Parent = body })
		Kit.label(
			"LIVE",
			{ FontFace = Theme.fontBold, TextColor3 = Theme.colors.faint, TextSize = Theme.text.small, Parent = live }
		)
		for _, row in EngineControl.readings(t or {}, ctx.units(), engine.fuel == "Diesel") do
			local statRow = Kit.stat(row[1], row[2])
			statRow.Parent = live
			readingLabels[row[1]] = statRow:FindFirstChild("Value") :: TextLabel
		end

		-- Warnings.
		local warnings = details and details.warnings or {}
		if #warnings > 0 then
			local card = Kit.card({ Name = "Warnings", LayoutOrder = 2, Parent = body })
			Kit.label("WARNINGS", {
				FontFace = Theme.fontBold,
				TextColor3 = Theme.colors.warn,
				TextSize = Theme.text.small,
				Parent = card,
			})
			for _, code in warnings do
				local info = Damage.WARNINGS[code]
				local severity = info and info.severity or 1
				Kit.label(info and info.text or code, {
					TextColor3 = if severity >= 3 then Theme.colors.danger else Theme.colors.warn,
					TextSize = Theme.text.small,
					Parent = card,
				})
			end
		end

		-- Health.
		local health = (details and details.health) or build.health or {}
		local causes = (details and details.causes) or {}
		local names = (details and details.componentNames) or {}
		local card = Kit.card({ Name = "Health", LayoutOrder = 3, Parent = body })
		Kit.label(
			"CONDITION",
			{ FontFace = Theme.fontBold, TextColor3 = Theme.colors.faint, TextSize = Theme.text.small, Parent = card }
		)
		for _, key in Damage.COMPONENTS do
			local value = health[key]
			if value ~= nil and (key ~= "Turbo" or build.installed.Turbo ~= nil) then
				local row = Kit.stack({ Name = "Health_" .. key, Parent = card }, "y", 2)
				Kit.stat(
					names[key] or key,
					string.format("%d%%", math.floor(value + 0.5)),
					Theme.healthColor(value / 100)
				).Parent =
					row
				local bar = Kit.bar(value / 100, Theme.healthColor(value / 100), 6)
				bar.Parent = row
				if causes[key] and value < 100 then
					Kit.muted(tostring(causes[key]), { TextColor3 = Theme.colors.warn, Parent = row })
				end
			end
		end
		local wear = (details and details.wear) or build.wear or 0
		Kit.stat("Wear (bearings, rings, seals)", string.format("%.1f%%", wear), Theme.healthColor(1 - wear / 100)).Parent =
			card
		Kit.muted(
			"Wear raises friction and oil consumption; a rebuild restores it. Damage only comes from what the engine did (heat, knock, over-revving, lean running).",
			{
				Parent = card,
			}
		)

		local repairCost = Progression.repairCost(engine, build.installed, health)
		local rebuildCost = Progression.rebuildCost(engine, build.installed, wear)
		local repair = Kit.button(
			if repairCost > 0 then "Repair " .. Fmt.money(repairCost) else "Nothing to repair",
			function()
				ctx.request("Repair")
			end,
			"primary",
			{ Name = "Repair" }
		)
		if repairCost <= 0 then
			Kit.setEnabled(repair, false, "Nothing needs repairing.")
		elseif state:money() < repairCost then
			Kit.setEnabled(repair, false, "Not enough money.")
		end
		local rebuild = Kit.button(
			if wear > 0.5 then "Rebuild " .. Fmt.money(rebuildCost) else "Rebuild (no wear)",
			function()
				ctx.request("Rebuild")
			end,
			"secondary",
			{ Name = "Rebuild" }
		)
		if wear <= 0.5 then
			Kit.setEnabled(rebuild, false, "The engine is not worn.")
		elseif state:money() < rebuildCost then
			Kit.setEnabled(rebuild, false, "Not enough money.")
		end
		Kit.buttonRow({ repair, rebuild }).Parent = card
		if running then
			Kit.muted("Stop the engine before repairing it.", { Parent = card })
		end
	end

	panel = {
		id = "engine",
		title = "Engine",
		frame = root,
		refresh = refresh,
		step = function(_dt: number)
			local t = telemetry()
			if statusLabel then
				local text, color = statusText(t)
				statusLabel.Text = text
				statusLabel.TextColor3 = color
			end
			local _, engine = Panel.activeBuild(state)
			if t and engine then
				for _, row in EngineControl.readings(t, ctx.units(), engine.fuel == "Diesel") do
					local label = readingLabels[row[1]]
					if label then
						label.Text = row[2]
					end
				end
			end
		end,
		watches = Panel.set("builds", "activeBuild", "engine", "money"),
	}
	return panel
end

return EngineControl
