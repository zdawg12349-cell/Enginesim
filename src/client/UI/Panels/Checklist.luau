--!strict
-- Checklist: the 24 installation steps of the active build with their
-- status and the reason for anything blocked, what still stops the engine
-- from starting, soft warnings, and one-click stock assembly / teardown.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local PartSlots = require(Shared.Data.PartSlots)
local Compatibility = require(Shared.Engine.Compatibility)
local UI = script.Parent.Parent
local Kit = require(UI.Kit)
local Theme = require(UI.Theme)
local Panel = require(UI.Panel)

local Checklist = {}

-- Rows of the checklist (pure; tested): { index, key, name, group, status,
-- reason, part }.
function Checklist.rows(engine: any, installed: { [string]: string }): { { [string]: any } }
	local rows = {}
	for _, slot in PartSlots.list do
		local status, reason = Compatibility.slotStatus(engine, installed, slot.key)
		table.insert(rows, {
			index = slot.index,
			key = slot.key,
			name = PartSlots.displayName(slot, engine),
			group = slot.group,
			status = status,
			reason = reason,
			part = installed[slot.key],
		})
	end
	return rows
end

function Checklist.new(ctx: Panel.Ctx): Panel.Panel
	local root, body = Panel.scrolling("Checklist")
	local state = ctx.state
	local confirmTeardown = false
	local panel: Panel.Panel

	local function refresh()
		Kit.clear(body)
		local build, engine = Panel.activeBuild(state)
		if not build or not engine then
			Panel.empty(body, "Select or create a build first.", "Builds", function()
				ctx.open("builds")
			end)
			return
		end
		local installed = build.installed
		local done, total = Compatibility.progress(engine, installed)
		local summary = Kit.card({ Name = "Summary", LayoutOrder = 0, Parent = body })
		Kit.heading(build.name, { TextSize = Theme.text.label, Parent = summary })
		Kit.muted(string.format("%s  ·  %d of %d steps complete", engine.name, done, total), { Parent = summary })
		local bar = Kit.bar(done / math.max(total, 1), Theme.colors.good)
		bar.Name = "Progress"
		bar.Parent = summary
		local canStart, missing = Compatibility.canStart(engine, installed)
		if canStart then
			Kit.label("✓ Ready to start", { Name = "CanStart", TextColor3 = Theme.colors.good, Parent = summary })
		else
			Kit.label("Cannot start yet:", { TextColor3 = Theme.colors.warn, Parent = summary })
			for i, why in missing do
				if i > 4 then
					Kit.muted(string.format("…and %d more", #missing - 4), { Parent = summary })
					break
				end
				Kit.muted("• " .. why, { Parent = summary })
			end
		end
		local busy = state:busy()
		local assemble = Kit.button("Assemble factory parts", function()
			ctx.request("AssembleStock")
		end, "primary", { Name = "Assemble" })
		local teardown = Kit.button(if confirmTeardown then "Confirm teardown" else "Tear down", function()
			if confirmTeardown then
				confirmTeardown = false
				ctx.request("Teardown")
			else
				confirmTeardown = true
				panel.refresh()
			end
		end, "danger", { Name = "Teardown" })
		local jobs = Kit.button("Job queue", function()
			ctx.open("jobs")
		end, "ghost", { Name = "Jobs" })
		Kit.buttonRow({ assemble, teardown, jobs }).Parent = summary
		if busy then
			Kit.muted("Work in progress: new jobs join the queue.", { Parent = summary })
		end

		local warnings = Compatibility.warnings(engine, installed)
		if #warnings > 0 then
			local card = Kit.card({ Name = "Warnings", LayoutOrder = 1, Parent = body })
			Kit.label("Build warnings", { FontFace = Theme.fontBold, TextColor3 = Theme.colors.warn, Parent = card })
			for _, text in warnings do
				Kit.muted("• " .. text, { Parent = card })
			end
		end

		local group = ""
		for _, row in Checklist.rows(engine, installed) do
			if row.group ~= group then
				group = row.group
				Kit.label(group:upper(), {
					LayoutOrder = 10 + row.index * 2 - 1,
					TextColor3 = Theme.colors.faint,
					TextSize = Theme.text.small,
					FontFace = Theme.fontBold,
					Parent = body,
				})
			end
			local item = Kit.button(
				"",
				function()
					ctx.open("parts", { slot = row.key })
				end,
				"ghost",
				{
					Name = "Row_" .. row.key,
					Size = UDim2.new(1, 0, 0, 44),
					AutomaticSize = Enum.AutomaticSize.None,
					LayoutOrder = 10 + row.index * 2,
					Parent = body,
				}
			)
			local color = Theme.statusColor(row.status)
			Kit.new("Frame", {
				BackgroundColor3 = color,
				BorderSizePixel = 0,
				Size = UDim2.new(0, 4, 1, -8),
				Position = UDim2.new(0, -8, 0, 4),
				Parent = item,
			}, { Kit.corner(2) })
			Kit.label(string.format("%d. %s", row.index, row.name), {
				Size = UDim2.new(0.66, 0, 0, 18),
				Position = UDim2.new(0, 0, 0, 4),
				AutomaticSize = Enum.AutomaticSize.None,
				FontFace = Theme.fontMedium,
				Parent = item,
			})
			Kit.muted(if row.part then Panel.partName(row.part) else (row.reason or "Empty"), {
				Name = "Detail",
				Size = UDim2.new(0.66, 0, 0, 16),
				Position = UDim2.new(0, 0, 0, 24),
				AutomaticSize = Enum.AutomaticSize.None,
				TextTruncate = Enum.TextTruncate.AtEnd,
				TextColor3 = if row.status == "Incompatible" then Theme.colors.danger else Theme.colors.muted,
				Parent = item,
			})
			local pill = Kit.pill(if row.status == "NotRequired" then "Not needed" else row.status, color)
			pill.Name = "Status"
			pill.AnchorPoint = Vector2.new(1, 0.5)
			pill.Position = UDim2.new(1, 0, 0.5, 0)
			pill.Parent = item
		end
	end

	panel = {
		id = "checklist",
		title = "Checklist",
		frame = root,
		refresh = refresh,
		watches = Panel.set("builds", "activeBuild", "jobs"),
		closed = function()
			confirmTeardown = false
		end,
	}
	return panel
end

return Checklist
