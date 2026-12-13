--!strict
-- Builds: every saved build (select, rename, duplicate, delete, private),
-- and starting a new build on an owned engine.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local EngineDefinitions = require(Shared.Data.EngineDefinitions)
local Progression = require(Shared.Data.Progression)
local Compatibility = require(Shared.Engine.Compatibility)
local UI = script.Parent.Parent
local Kit = require(UI.Kit)
local Theme = require(UI.Theme)
local Fmt = require(UI.Fmt)
local Panel = require(UI.Panel)

local Builds = {}

function Builds.new(ctx: Panel.Ctx): Panel.Panel
	local root, body = Panel.scrolling("Builds")
	local state = ctx.state
	local renaming: string? = nil
	local confirmDelete: string? = nil
	local newEngine: string? = nil
	local newName = ""
	local panel: Panel.Panel

	local function buildCard(build: any, active: boolean, order: number)
		local engine = EngineDefinitions.byId[build.engineId]
		local card = Kit.card({ Name = "Build_" .. build.id, LayoutOrder = order, Parent = body })
		if active then
			Kit.stroke(Theme.colors.accent, 2).Parent = card
		end
		if renaming == build.id then
			local box = Kit.textbox(build.name, "Build name", function(text: string)
				renaming = nil
				if text ~= build.name and #text > 0 then
					ctx.request("RenameBuild", { buildId = build.id, name = text })
				end
				panel.refresh()
			end, { Name = "NameBox", Parent = card })
			pcall(function()
				box:CaptureFocus()
			end)
		else
			Kit.heading(build.name, { Name = "Title", TextSize = Theme.text.label, Parent = card })
		end
		local done, total = 0, 0
		if engine then
			done, total = Compatibility.progress(engine, build.installed or {})
		end
		Kit.muted(
			string.format(
				"%s  ·  %d / %d parts  ·  %s",
				if engine then engine.name else "Unknown engine",
				done,
				total,
				if build.bestResult
					then "best " .. Fmt.power(build.bestResult.peakHp, ctx.units())
					else "no dyno run yet"
			),
			{ Parent = card }
		)
		local pills = Kit.stack({ Parent = card }, "x", 6)
		pills.Size = UDim2.new(1, 0, 0, 22)
		if active then
			Kit.pill("Active", Theme.colors.accent).Parent = pills
		end
		if build.private then
			Kit.pill("Private", Theme.colors.info).Parent = pills
		end
		if build.completedOnce then
			Kit.pill("Completed", Theme.colors.good).Parent = pills
		end

		local buttons = {}
		if not active then
			table.insert(
				buttons,
				Kit.button("Select", function()
					ctx.request("SelectBuild", { buildId = build.id })
				end, "primary", { Name = "Select" })
			)
		end
		table.insert(
			buttons,
			Kit.button("Rename", function()
				renaming = build.id
				panel.refresh()
			end, "secondary", { Name = "Rename" })
		)
		local duplicate = Kit.button("Duplicate", function()
			ctx.request("DuplicateBuild", { buildId = build.id })
		end, "secondary", { Name = "Duplicate" })
		if #state:buildList() >= Progression.MAX_BUILDS then
			Kit.setEnabled(duplicate, false, "Build limit reached.")
		end
		table.insert(buttons, duplicate)
		table.insert(
			buttons,
			Kit.button(if build.private then "Make public" else "Make private", function()
				ctx.request("SetPrivate", { buildId = build.id, private = not build.private })
			end, "secondary", { Name = "Privacy" })
		)
		table.insert(
			buttons,
			Kit.button(if confirmDelete == build.id then "Confirm delete" else "Delete", function()
				if confirmDelete == build.id then
					confirmDelete = nil
					ctx.request("DeleteBuild", { buildId = build.id })
				else
					confirmDelete = build.id
					panel.refresh()
				end
			end, "danger", { Name = "Delete" })
		)
		Kit.buttonRow(buttons).Parent = card
		if build.private then
			Kit.muted("Visitors see a covered engine and none of your parts, tune or dyno results.", { Parent = card })
		end
	end

	local function newBuildCard(order: number)
		local card = Kit.card({ Name = "NewBuild", LayoutOrder = order, Parent = body })
		Kit.heading("New build", { TextSize = Theme.text.label, Parent = card })
		local options = {}
		for _, engine in EngineDefinitions.list do
			if state:ownsEngine(engine.id) then
				table.insert(options, { value = engine.id, text = engine.name })
			end
		end
		if #options == 0 then
			Kit.muted("Buy an engine in the Engines tab to start a build.", { Parent = card })
			return
		end
		if not newEngine or not state:ownsEngine(newEngine) then
			newEngine = options[1].value
		end
		local list = Kit.stack({ Parent = card }, "y", 4)
		for _, option in options do
			local selected = option.value == newEngine
			Kit.button(
				(if selected then "● " else "○ ") .. option.text,
				function()
					newEngine = option.value
					panel.refresh()
				end,
				if selected then "primary" else "ghost",
				{
					Name = "Engine_" .. option.value,
					Size = UDim2.new(1, 0, 0, 30),
					AutomaticSize = Enum.AutomaticSize.None,
					TextXAlignment = Enum.TextXAlignment.Left,
					Parent = list,
				}
			)
		end
		Kit.textbox(newName, "Name (optional)", function(text: string)
			newName = text
		end, { Name = "NewName", Parent = card })
		local create = Kit.button("Create build", function()
			local payload: { [string]: any } = { engineId = newEngine }
			if #newName > 0 then
				payload.name = newName
			end
			ctx.request("NewBuild", payload, function(ok: boolean)
				if ok then
					newName = ""
				end
			end)
		end, "primary", { Name = "Create", Parent = card })
		if #state:buildList() >= Progression.MAX_BUILDS then
			Kit.setEnabled(create, false, "Build limit reached.")
			Kit.muted(
				string.format("You can keep up to %d builds. Delete one to start another.", Progression.MAX_BUILDS),
				{
					Parent = card,
				}
			)
		end
	end

	local function refresh()
		Kit.clear(body)
		if not state:isLoaded() then
			Panel.empty(body, "Loading your workshop…")
			return
		end
		local list = state:buildList()
		local active = state:activeBuild()
		Kit.muted(
			string.format("%d / %d builds saved", #list, Progression.MAX_BUILDS),
			{ LayoutOrder = 0, Parent = body }
		)
		for i, build in list do
			buildCard(build, active ~= nil and active.id == build.id, i)
		end
		newBuildCard(#list + 1)
	end

	panel = {
		id = "builds",
		title = "Builds",
		frame = root,
		refresh = refresh,
		watches = Panel.set("builds", "buildOrder", "activeBuild", "ownedEngines"),
		closed = function()
			renaming = nil
			confirmDelete = nil
		end,
	}
	return panel
end

return Builds
