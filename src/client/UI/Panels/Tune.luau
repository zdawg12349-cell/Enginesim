--!strict
-- ECU tuning. Every control writes the active tune slot through the server
-- (Ecu.applyPatch validates it) and the simulation, dyno and sound all use
-- the result. Settings unlock with the ECU tier. Includes the RPM x load
-- ignition and mixture maps, boost-by-RPM and diesel fuel tables, the tune
-- advisor's warnings and suggestions, and a comparison with the tune used
-- on the last dyno run.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Ecu = require(Shared.Engine.Ecu)
local TuneAdvisor = require(Shared.Engine.TuneAdvisor)
local Combustion = require(Shared.Engine.Combustion)
local Units = require(Shared.Engine.Units)
local UI = script.Parent.Parent
local Kit = require(UI.Kit)
local Theme = require(UI.Theme)
local Fmt = require(UI.Fmt)
local Panel = require(UI.Panel)
local MapEditor = require(UI.MapEditor)

local Tune = {}

Tune.SECTIONS = { "Basics", "Launch", "Boost", "Maps", "Advice", "Compare" }

local FUEL_ORDER = { "Pump91", "Pump95", "Pump98", "Race104", "E85", "Diesel", "DieselPremium" }

export type Setting = {
	key: string,
	section: string,
	kind: string, -- "slider" | "toggle" | "choice"
	step: number?,
	format: ((number, string) -> string)?,
	options: { { value: any, text: string } }?,
	turbo: boolean?,
	gasOnly: boolean?,
	variableCam: boolean?,
	help: string,
}

local function rpmText(v: number): string
	return Fmt.rpm(v)
end

Tune.SETTINGS = {
	{
		key = "fuelType",
		section = "Basics",
		kind = "choice",
		help = "Higher octane resists knock (more timing and boost). E85 cools the charge but needs about 30% more fuel: fit bigger injectors first.",
	},
	{
		key = "revLimit",
		section = "Basics",
		kind = "slider",
		step = 100,
		format = rpmText,
		help = "Where the limiter cuts. Past the valve-float, rod or seal limits the engine takes damage.",
	},
	{
		key = "idleRpm",
		section = "Basics",
		kind = "slider",
		step = 25,
		format = rpmText,
		help = "Target idle speed. Aggressive cams idle more smoothly a little higher.",
	},
	{
		key = "throttleResponse",
		section = "Basics",
		kind = "slider",
		step = 0.05,
		format = function(v: number): string
			return Fmt.percent(v)
		end,
		help = "How fast the electronic throttle follows the pedal.",
	},
	{
		key = "fuelTrim",
		section = "Basics",
		kind = "slider",
		step = 0.5,
		format = function(v: number): string
			return string.format("%+.1f%%", v)
		end,
		help = "Adds or removes fuel everywhere. Richer runs cooler and safer; leaner makes more power until it knocks or burns.",
	},
	{
		key = "timingOffset",
		section = "Basics",
		kind = "slider",
		step = 0.5,
		format = function(v: number): string
			return string.format("%+.1f°", v)
		end,
		help = "Shifts the whole ignition map. More advance makes torque up to best-torque timing, then knock.",
	},
	{
		key = "knockControl",
		section = "Basics",
		kind = "toggle",
		gasOnly = true,
		help = "Pulls timing when knock is detected. Turning it off risks pistons and head gaskets.",
	},
	{
		key = "decelFuelCut",
		section = "Basics",
		kind = "toggle",
		help = "Cuts fuel when you lift off. Off keeps fuel flowing for overrun crackle.",
	},
	{
		key = "overrunPops",
		section = "Basics",
		kind = "slider",
		step = 0.05,
		gasOnly = true,
		format = function(v: number): string
			return Fmt.percent(v)
		end,
		help = "Retarded spark and extra fuel on lift-off to burn fuel in the exhaust: pops and bangs, more exhaust heat.",
	},
	{
		key = "camCrossover",
		section = "Basics",
		kind = "slider",
		step = 50,
		variableCam = true,
		format = rpmText,
		help = "RPM where the variable cam switches to its high-lift profile.",
	},
	{
		key = "limiterType",
		section = "Launch",
		kind = "choice",
		options = {
			{ value = "FuelCut", text = "Fuel cut" },
			{ value = "IgnitionCut", text = "Ignition cut" },
			{ value = "Soft", text = "Soft" },
		},
		help = "Fuel cut is gentle; ignition cut bangs and heats the exhaust; soft cut retards timing before cutting.",
	},
	{
		key = "launchEnabled",
		section = "Launch",
		kind = "toggle",
		help = "Two-step: holding launch (Space / X) caps RPM at the launch RPM so boost can build.",
	},
	{
		key = "launchRpm",
		section = "Launch",
		kind = "slider",
		step = 100,
		format = rpmText,
		help = "RPM the two-step holds.",
	},
	{
		key = "launchRetard",
		section = "Launch",
		kind = "slider",
		step = 1,
		format = function(v: number): string
			return string.format("%d°", math.floor(v + 0.5))
		end,
		help = "Timing pulled on the two-step. More retard = hotter exhaust, faster spool, bigger flames.",
	},
	{
		key = "launchCut",
		section = "Launch",
		kind = "choice",
		options = { { value = "Ignition", text = "Ignition" }, { value = "Fuel", text = "Fuel" } },
		help = "Ignition-cut two-step fires unburnt fuel into the exhaust (flames); fuel cut is quiet.",
	},
	{
		key = "antiLag",
		section = "Launch",
		kind = "toggle",
		turbo = true,
		gasOnly = true,
		help = "Keeps the turbo spinning off throttle by burning fuel in the manifold. Fast spool, brutal on the turbo.",
	},
	{
		key = "boostOffset",
		section = "Boost",
		kind = "slider",
		step = 1,
		turbo = true,
		format = function(v: number, units: string): string
			return Fmt.boost(v, units)
		end,
		help = "Boost added on top of the wastegate spring or the boost table.",
	},
	{
		key = "overboostProtection",
		section = "Boost",
		kind = "toggle",
		turbo = true,
		help = "Cuts fuel if boost overshoots the limit (creep, spikes).",
	},
	{
		key = "overboostLimit",
		section = "Boost",
		kind = "slider",
		step = 5,
		turbo = true,
		format = function(v: number, units: string): string
			return Fmt.boost(v, units)
		end,
		help = "Boost at which the protection cuts.",
	},
} :: { Setting }

-- Lowest ECU tier that can change a setting (nil = none).
function Tune.requiredTier(key: string): number?
	for tier = 0, 3 do
		local caps = Ecu.CAPABILITIES[tier]
		if caps and caps[key] then
			return tier
		end
	end
	return nil
end

-- Settings that apply to an engine/spec (pure; tested).
function Tune.applicable(engine: any, spec: any): { Setting }
	local out = {}
	local diesel = engine.fuel == "Diesel"
	for _, setting in Tune.SETTINGS do
		if setting.turbo and not (spec and spec.isTurbo) then
			continue
		end
		if setting.gasOnly and diesel then
			continue
		end
		if setting.variableCam and not engine.variableCam then
			continue
		end
		table.insert(out, setting)
	end
	return out
end

-- Slider range for a setting at an ECU tier.
function Tune.range(engine: any, tier: number, key: string): (number, number)
	local limits = Ecu.limits(engine)
	local lim = limits[key] or { 0, 1 }
	local lo, hi = lim[1], lim[2]
	if key == "revLimit" then
		hi = math.min(hi, Ecu.maxRevLimit(engine, tier))
	elseif key == "timingOffset" and tier == 1 then
		lo, hi = -6, 4
	elseif key == "boostOffset" and tier == 1 then
		lo, hi = 0, 60
	end
	return lo, math.max(lo, hi)
end

function Tune.fuelOptions(engine: any): { { value: any, text: string } }
	local out = {}
	for _, id in FUEL_ORDER do
		local fuel = Combustion.FUELS[id]
		if fuel and fuel.diesel == (engine.fuel == "Diesel") then
			table.insert(out, { value = id, text = fuel.name })
		end
	end
	return out
end

function Tune.new(ctx: Panel.Ctx): Panel.Panel
	local root = Panel.root("Tune")
	local header = Kit.stack({ Name = "Header", Parent = root }, "y", 6)
	local body = Kit.scroll({ Name = "Body", Parent = root })
	local state = ctx.state
	local section = "Basics"
	local mapName = "ignition"
	local editor: MapEditor.MapEditor? = nil
	-- Cell selection per map, kept across refreshes (each change rebuilds).
	local selections: { [string]: { [string]: boolean } } = {}
	local confirmReset = false
	local panel: Panel.Panel

	local function layout()
		local ok, h = pcall(function()
			return header.AbsoluteSize.Y
		end)
		local height = if ok and h > 0 then h else 96
		body.Position = UDim2.new(0, 0, 0, height + 6)
		body.Size = UDim2.new(1, 0, 1, -(height + 6))
	end
	Kit.onChanged(header, "AbsoluteSize", layout)

	local function patch(p: { [string]: any }, done: ((boolean, any) -> ())?)
		ctx.request("TunePatch", { patch = p }, done)
	end

	local function settingRow(engine: any, tier: number, tune: any, setting: Setting, order: number)
		local card = Kit.card({ Name = "Setting_" .. setting.key, LayoutOrder = order, Parent = body }, 4)
		local need = Tune.requiredTier(setting.key)
		local allowed = need ~= nil and tier >= need
		local label = TuneAdvisor.SCALAR_LABELS[setting.key] or setting.key
		local value = tune[setting.key]
		if setting.kind == "slider" then
			local lo, hi = Tune.range(engine, tier, setting.key)
			local format = setting.format
			local units = ctx.units()
			local slider = Kit.slider(label, lo, hi, setting.step or 1, value, function(v: number): string
				return if format then format(v, units) else tostring(v)
			end, function(v: number, final: boolean)
				if final then
					patch({ kind = "set", key = setting.key, value = v })
				end
			end)
			slider.frame.Name = "Control"
			slider.frame.Parent = card
			slider.setEnabled(allowed)
		elseif setting.kind == "toggle" then
			local row = Kit.toggle(label, value == true, function(on: boolean)
				patch({ kind = "set", key = setting.key, value = on })
			end)
			row.Name = "Control"
			row.Parent = card
			local switch = row:FindFirstChild("Switch")
			if switch and not allowed then
				switch:SetAttribute("Disabled", true)
			end
		else
			Kit.label(label, { TextColor3 = Theme.colors.muted, TextSize = Theme.text.small, Parent = card })
			local options = setting.options or Tune.fuelOptions(engine)
			local row = Kit.choice(options, value, function(v: any)
				patch({ kind = "set", key = setting.key, value = v })
			end)
			row.Name = "Control"
			row.Parent = card
			if not allowed then
				row:SetAttribute("Disabled", true)
			end
		end
		Kit.muted(setting.help, { Parent = card })
		if not allowed then
			Kit.label(
				string.format("Needs a %s ECU or better.", if need then Ecu.TIER_NAMES[need] else "different"),
				{ Name = "Locked", TextColor3 = Theme.colors.warn, TextSize = Theme.text.small, Parent = card }
			)
		end
	end

	local function rpmLabels(tune: any): { string }
		local out = {}
		for i, rpm in tune.rpmAxis do
			out[i] = string.format("%.1f", rpm / 1000)
		end
		return out
	end

	local function mapsSection(engine: any, spec: any, tier: number, tune: any, findings: { any })
		local diesel = engine.fuel == "Diesel"
		local limits = Ecu.limits(engine)
		local allowed = tier >= 2
		if not allowed then
			Panel.empty(
				body,
				"Map editing needs a Standalone or Race ECU. Fit one in the ECU slot to edit timing and mixture cell by cell."
			)
		end
		local options = {
			{ value = "ignition", text = if diesel then "Injection timing" else "Ignition" },
			{ value = "afr", text = "Mixture (λ)" },
		}
		if spec and spec.isTurbo then
			table.insert(options, { value = "boost", text = "Boost" })
		end
		if diesel then
			table.insert(options, { value = "dieselFuel", text = "Fuel delivery" })
		end
		local tabs = Kit.choice(options, mapName, function(v: any)
			mapName = v
			panel.refresh()
		end)
		tabs.LayoutOrder = 1
		tabs.Parent = body
		local units = ctx.units()
		local loadLabels = {}
		for i, load in tune.loadAxis do
			loadLabels[i] = if diesel then Fmt.percent(load) else string.format("%.2f", load)
		end
		local opts: MapEditor.Options
		if mapName == "ignition" or mapName == "afr" then
			local lim = if mapName == "ignition" then limits.ignitionCell else limits.afrCell
			local map = tune[mapName]
			opts = {
				rows = Ecu.LOAD_POINTS,
				cols = Ecu.RPM_POINTS,
				rowLabels = loadLabels,
				colLabels = rpmLabels(tune),
				get = function(r: number, c: number): number
					return map[r][c]
				end,
				min = lim[1],
				max = lim[2],
				fine = if mapName == "ignition" then 0.5 else 0.01,
				coarse = if mapName == "ignition" then 2 else 0.05,
				format = function(v: number): string
					return if mapName == "ignition" then string.format("%.1f", v) else string.format("%.2f", v)
				end,
				color = function(v: number): Color3
					local f = (v - lim[1]) / math.max(lim[2] - lim[1], 1e-9)
					if mapName == "afr" then
						return MapEditor.blend(Color3.fromRGB(80, 140, 255), Color3.fromRGB(255, 110, 80), f)
					end
					return MapEditor.blend(Color3.fromRGB(90, 160, 255), Color3.fromRGB(255, 150, 40), f)
				end,
				apply = function(cells: { { number } })
					patch({ kind = "cells", map = mapName, cells = cells })
				end,
				enabled = allowed,
			}
		else
			local lim = if mapName == "boost" then limits.boostCell else limits.dieselFuelCell
			local row = tune[mapName]
			opts = {
				rows = 1,
				cols = Ecu.RPM_POINTS,
				rowLabels = { "" },
				colLabels = rpmLabels(tune),
				get = function(_r: number, c: number): number
					return row[c]
				end,
				min = lim[1],
				max = lim[2],
				fine = if mapName == "boost" then 2 else 0.01,
				coarse = if mapName == "boost" then 10 else 0.05,
				format = function(v: number): string
					return if mapName == "boost"
						then string.format("%d", math.floor(v + 0.5))
						else string.format("%.2f", v)
				end,
				color = function(v: number): Color3
					return MapEditor.blend(
						Color3.fromRGB(90, 160, 255),
						Color3.fromRGB(190, 120, 255),
						(v - lim[1]) / (lim[2] - lim[1])
					)
				end,
				apply = function(cells: { { number } })
					local values = table.clone(row)
					for _, cell in cells do
						values[cell[2]] = cell[3]
					end
					patch({ kind = "row", map = mapName, values = values })
				end,
				enabled = allowed,
			}
		end
		selections[mapName] = selections[mapName] or {}
		opts.selection = selections[mapName]
		local ed = MapEditor.new(opts)
		ed.frame.LayoutOrder = 2
		ed.frame.Parent = body
		editor = ed
		local flagged = {}
		for _, finding in findings do
			if finding.map == mapName and finding.cells then
				for _, cell in finding.cells do
					table.insert(flagged, cell)
				end
			end
		end
		ed.setFlagged(flagged)
		local legend = if mapName == "ignition"
			then "Degrees before top dead centre. Columns: RPM (×1000). Rows: " .. (if diesel
				then "fuel demand."
				else "manifold pressure ratio (1.00 = atmospheric).")
			elseif
				mapName == "afr"
			then "Lambda target (1.00 = stoichiometric; lower is richer). Red outlines: cells the advisor flags."
			elseif mapName == "boost" then "Boost target by RPM in kPa above atmospheric (" .. Fmt.boost(
				100,
				units
			) .. " = 100 kPa)."
			else "Fuel delivery limit by RPM (fraction of full rack)."
		Kit.muted(legend, { LayoutOrder = 3, Parent = body })
		Kit.muted("Select cells, then nudge them. The ring shows where the engine is running now.", {
			LayoutOrder = 4,
			Parent = body,
		})
	end

	local function adviceSection(findings: { any })
		if #findings == 0 then
			Kit.label("✓ No problems found with this tune for the current parts.", {
				TextColor3 = Theme.colors.good,
				LayoutOrder = 1,
				Parent = body,
			})
		end
		for i, finding in findings do
			local card = Kit.card({ Name = "Finding_" .. finding.code, LayoutOrder = i, Parent = body }, 4)
			Kit.pill(finding.level, Theme.statusColor(finding.level)).Parent = card
			Kit.label(finding.text, { TextSize = Theme.text.small, Parent = card })
			if finding.map and finding.cells then
				Kit.button("Show cells", function()
					section = "Maps"
					mapName = finding.map
					panel.refresh()
				end, "ghost", { Parent = card })
			end
		end
	end

	local function compareSection(build: any, tune: any)
		local previous = build.lastRunTune
		if not previous then
			Panel.empty(body, "Run the dyno to compare: the tune used for the last run is kept here.")
			return
		end
		local diff = TuneAdvisor.diff(previous, tune)
		local card = Kit.card({ Name = "Diff", LayoutOrder = 1, Parent = body }, 4)
		Kit.label(
			"CHANGES SINCE THE LAST DYNO RUN",
			{ FontFace = Theme.fontBold, TextColor3 = Theme.colors.faint, TextSize = Theme.text.small, Parent = card }
		)
		if diff.changed == 0 then
			Kit.muted("Nothing changed.", { Parent = card })
		end
		for _, change in diff.scalars do
			Kit.stat(
				change.label,
				string.format("%s → %s", tostring(change.from), tostring(change.to)),
				Theme.colors.accent
			).Parent =
				card
		end
		if diff.ignitionCells > 0 then
			Kit.stat("Ignition map", string.format("%d cells (max %+.1f°)", diff.ignitionCells, diff.ignitionMaxDelta)).Parent =
				card
		end
		if diff.afrCells > 0 then
			Kit.stat("Mixture map", string.format("%d cells (max %+.2f λ)", diff.afrCells, diff.afrMaxDelta)).Parent =
				card
		end
		if diff.boostCells > 0 then
			Kit.stat("Boost table", string.format("%d cells", diff.boostCells)).Parent = card
		end
		if diff.dieselFuelCells > 0 then
			Kit.stat("Fuel table", string.format("%d cells", diff.dieselFuelCells)).Parent = card
		end
		local results = build.results or {}
		if #results >= 1 then
			local last = results[1]
			local card2 = Kit.card({ Name = "Results", LayoutOrder = 2, Parent = body }, 4)
			Kit.label("LAST RUNS", {
				FontFace = Theme.fontBold,
				TextColor3 = Theme.colors.faint,
				TextSize = Theme.text.small,
				Parent = card2,
			})
			Kit.stat("Last run", Fmt.power(last.peakHp, ctx.units())).Parent = card2
			local before = results[2]
			if before then
				local delta = last.peakHp - before.peakHp
				Kit.stat("Run before", Fmt.power(before.peakHp, ctx.units())).Parent = card2
				Kit.stat(
					"Change",
					string.format("%+.1f hp", delta),
					if delta >= 0 then Theme.colors.good else Theme.colors.danger
				).Parent =
					card2
			end
		end
	end

	local function refresh()
		Kit.clear(header)
		Kit.clear(body)
		editor = nil
		local build, engine, spec = Panel.activeBuild(state)
		if not build or not engine then
			Panel.empty(body, "Select or create a build first.", "Builds", function()
				ctx.open("builds")
			end)
			layout()
			return
		end
		local tier = Panel.ecuTier(build)
		local slot = build.activeTune or 1
		local tune = build.tunes and build.tunes[slot]
		if not tune then
			Panel.empty(body, "This build has no tune data.")
			layout()
			return
		end

		-- Header: ECU, tune slots, actions.
		Kit.muted(
			string.format("%s ECU  ·  %s", Ecu.TIER_NAMES[tier] or "?", Panel.partName(build.installed.ECU)),
			{ Parent = header }
		)
		local slotOptions = {}
		for i = 1, #build.tunes do
			slotOptions[i] = { value = i, text = (build.tuneNames and build.tuneNames[i]) or ("Tune " .. i) }
		end
		local slots = Kit.choice(slotOptions, slot, function(v: any)
			ctx.request("SelectTune", { slot = v })
		end)
		slots.Name = "Slots"
		slots.Parent = header
		local sectionOptions = {}
		for _, name in Tune.SECTIONS do
			if name ~= "Boost" or (spec and spec.isTurbo) then
				table.insert(sectionOptions, { value = name, text = name })
			end
		end
		if section == "Boost" and not (spec and spec.isTurbo) then
			section = "Basics"
		end
		local tabs = Kit.choice(sectionOptions, section, function(v: any)
			section = v
			panel.refresh()
		end)
		tabs.Name = "Sections"
		tabs.Parent = header

		local findings: { any } = if spec then TuneAdvisor.analyze(spec, tune) else {}
		if section == "Maps" then
			mapsSection(engine, spec, tier, tune, findings)
		elseif section == "Advice" then
			adviceSection(findings)
		elseif section == "Compare" then
			compareSection(build, tune)
		else
			local order = 1
			for _, setting in Tune.applicable(engine, spec) do
				if setting.section == section then
					settingRow(engine, tier, tune, setting, order)
					order += 1
				end
			end
			if section == "Basics" then
				local dangers = 0
				for _, finding in findings do
					if finding.level == "Danger" then
						dangers += 1
					end
				end
				if dangers > 0 then
					Kit.button(string.format("⚠ %d serious issue(s): see Advice", dangers), function()
						section = "Advice"
						panel.refresh()
					end, "danger", { Name = "Dangers", LayoutOrder = 0, Parent = body })
				end
			end
		end

		-- Slot management.
		local manage = Kit.card({ Name = "Manage", LayoutOrder = 1000, Parent = body }, 6)
		Kit.label(
			"TUNE SLOT",
			{ FontFace = Theme.fontBold, TextColor3 = Theme.colors.faint, TextSize = Theme.text.small, Parent = manage }
		)
		Kit.textbox((build.tuneNames and build.tuneNames[slot]) or "", "Slot name", function(text: string)
			if build.tuneNames and text ~= build.tuneNames[slot] and #text > 0 then
				ctx.request("RenameTune", { slot = slot, name = text })
			end
		end, { Name = "TuneName", Parent = manage })
		local copies = {}
		for i = 1, #build.tunes do
			if i ~= slot then
				table.insert(
					copies,
					Kit.button("Copy to " .. ((build.tuneNames and build.tuneNames[i]) or i), function()
						ctx.request("CopyTune", { from = slot, to = i })
					end, "secondary", { Name = "CopyTo" .. i })
				)
			end
		end
		table.insert(
			copies,
			Kit.button(if confirmReset then "Confirm reset" else "Reset to factory", function()
				if confirmReset then
					confirmReset = false
					patch({ kind = "reset" })
				else
					confirmReset = true
					panel.refresh()
				end
			end, "danger", { Name = "Reset" })
		)
		Kit.buttonRow(copies).Parent = manage
		if state.dyno and state.dyno.active then
			Kit.label(
				"Tune changes are locked while the dyno is running.",
				{ TextColor3 = Theme.colors.warn, Parent = manage }
			)
		end
		layout()
	end

	panel = {
		id = "tune",
		title = "ECU tuning",
		frame = root,
		refresh = refresh,
		step = function(_dt: number)
			local ed = editor
			if
				not ed
				or (mapName ~= "ignition" and mapName ~= "afr" and mapName ~= "boost" and mapName ~= "dieselFuel")
			then
				return
			end
			local build, engine = Panel.activeBuild(state)
			local station = ctx.app and ctx.app.stations and ctx.app.stations:ownStation()
			local t = station and station.feed:get()
			if not build or not engine or not t or not t.running then
				ed.setMarker(nil, nil)
				return
			end
			local tune = build.tunes[build.activeTune or 1]
			local col = MapEditor.locate(tune.rpmAxis, t.rpm or 0)
			local load = if engine.fuel == "Diesel" then (t.throttle or 0) else (t.map or Units.P_ATM) / Units.P_ATM
			local row = if mapName == "boost" or mapName == "dieselFuel"
				then 1
				else MapEditor.locate(tune.loadAxis, load)
			ed.setMarker(row, col)
		end,
		watches = Panel.set("builds", "activeBuild", "settings"),
		closed = function()
			confirmReset = false
		end,
	}
	return panel
end

return Tune
