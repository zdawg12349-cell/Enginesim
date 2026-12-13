--!strict
-- Engine shop: the 17 engines by category with their character, numbers,
-- price and unlock requirements.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local EngineDefinitions = require(Shared.Data.EngineDefinitions)
local BuildModel = require(Shared.Engine.BuildModel)
local Progression = require(Shared.Data.Progression)
local UI = script.Parent.Parent
local Kit = require(UI.Kit)
local Theme = require(UI.Theme)
local Fmt = require(UI.Fmt)
local Panel = require(UI.Panel)

local Engines = {}

Engines.CATEGORIES = { "Gasoline", "Diesel", "Special" }

local ASPIRATION = {
	NA = "Naturally aspirated",
	Single = "Single turbo",
	Twin = "Twin turbo",
	Compound = "Compound turbo",
}

-- Summary numbers of an engine with its factory parts.
function Engines.facts(engine: any): { { string } }
	local spec = BuildModel.derive(engine.id, engine.stock)
	local layout
	if engine.architecture == "Rotary" then
		layout = string.format("%d-rotor Wankel", engine.cylinders)
	elseif engine.architecture == "Boxer" then
		layout = string.format("Flat-%d", engine.cylinders)
	elseif engine.architecture == "V" then
		layout = string.format("%d° V%d", engine.bankAngle or 90, engine.cylinders)
	else
		layout = string.format("Inline-%d", engine.cylinders)
	end
	return {
		{ "Layout", layout },
		{ "Displacement", Fmt.displacement(spec.displacement or 0) },
		{ "Aspiration", ASPIRATION[spec.turboConfig] or spec.turboConfig or "—" },
		{ "Fuel", engine.fuel },
		{ "Idle / redline", string.format("%s / %s", Fmt.thousands(engine.idleRpm), Fmt.rpm(engine.redline)) },
	}
end

function Engines.new(ctx: Panel.Ctx): Panel.Panel
	local root, body = Panel.scrolling("Engines")
	local state = ctx.state
	local category = "Gasoline"
	local expanded: { [string]: boolean } = {}
	local factCache: { [string]: { { string } } } = {}
	local panel: Panel.Panel

	local function engineCard(engine: any, order: number)
		local card = Kit.card({ Name = engine.id, LayoutOrder = order, Parent = body })
		Kit.heading(engine.name, { TextSize = Theme.text.label, Parent = card })
		Kit.muted(engine.tagline or "", { Parent = card })
		local owned = state:ownsEngine(engine.id)
		local profile = state.profile
		local unlocked, why = Progression.engineUnlocked(profile, engine)
		local status = Kit.stack({ Parent = card }, "x", 6)
		status.Size = UDim2.new(1, 0, 0, 22)
		if owned then
			Kit.pill("Owned", Theme.colors.good).Parent = status
		elseif not unlocked then
			Kit.pill("Locked", Theme.colors.faint).Parent = status
		end
		Kit.pill(if engine.price > 0 then Fmt.money(engine.price) else "Free", Theme.colors.accent).Parent = status

		if expanded[engine.id] then
			Kit.label(engine.description or "", { TextColor3 = Theme.colors.muted, Parent = card })
			local facts = factCache[engine.id]
			if not facts then
				facts = Engines.facts(engine)
				factCache[engine.id] = facts
			end
			for _, fact in facts do
				Kit.stat(fact[1], fact[2]).Parent = card
			end
		end
		if not unlocked and not owned and why then
			Kit.label(why, { TextColor3 = Theme.colors.warn, TextSize = Theme.text.small, Parent = card })
		end

		local buttons = {}
		table.insert(
			buttons,
			Kit.button(if expanded[engine.id] then "Less" else "Details", function()
				expanded[engine.id] = not expanded[engine.id]
				panel.refresh()
			end, "ghost", { Name = "Details" })
		)
		if owned then
			local build = Kit.button("New build", function()
				ctx.request("NewBuild", { engineId = engine.id }, function(ok: boolean)
					if ok then
						ctx.open("checklist")
					end
				end)
			end, "primary", { Name = "NewBuild" })
			if #state:buildList() >= Progression.MAX_BUILDS then
				Kit.setEnabled(build, false, "Build limit reached.")
			end
			table.insert(buttons, build)
		else
			local buy = Kit.button("Buy " .. Fmt.money(engine.price), function()
				ctx.request("BuyEngine", { engineId = engine.id }, function(ok: boolean)
					if ok then
						ctx.sound("ui_purchase")
						ctx.open("checklist")
					end
				end)
			end, "primary", { Name = "Buy" })
			if not unlocked then
				Kit.setEnabled(buy, false, why)
			elseif state:money() < engine.price then
				Kit.setEnabled(buy, false, "Not enough money.")
			end
			table.insert(buttons, buy)
		end
		Kit.buttonRow(buttons).Parent = card
	end

	local function refresh()
		Kit.clear(body)
		if not state:isLoaded() then
			Panel.empty(body, "Loading…")
			return
		end
		local options = {}
		for _, name in Engines.CATEGORIES do
			table.insert(options, { value = name, text = name })
		end
		local tabs = Kit.choice(options, category, function(value: any)
			category = value
			panel.refresh()
		end)
		tabs.Name = "Tabs"
		tabs.LayoutOrder = 0
		tabs.Parent = body
		Kit.muted("Buying an engine includes its factory parts and starts a new build with it.", {
			LayoutOrder = 1,
			Parent = body,
		})
		for i, engine in EngineDefinitions.list do
			if engine.category == category then
				engineCard(engine, 1 + i)
			end
		end
	end

	panel = {
		id = "engines",
		title = "Engines",
		frame = root,
		refresh = refresh,
		watches = Panel.set("money", "ownedEngines", "stats", "builds", "buildOrder"),
	}
	return panel
end

return Engines
