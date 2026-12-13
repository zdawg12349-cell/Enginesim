--!strict
-- Paint: colour and finish per engine zone (previewed live on the engine
-- before you pay), and your bay's floor, trim and lighting.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Progression = require(Shared.Data.Progression)
local UI = script.Parent.Parent
local Kit = require(UI.Kit)
local Theme = require(UI.Theme)
local Fmt = require(UI.Fmt)
local Panel = require(UI.Panel)

local Paint = {}

Paint.ZONE_NAMES = {
	Block = "Block",
	Head = "Cylinder head",
	ValveCover = "Valve / cam cover",
	Intake = "Intake",
	Turbo = "Turbo & intercooler",
}

function Paint.new(ctx: Panel.Ctx): Panel.Panel
	local root, body = Panel.scrolling("Paint")
	local state = ctx.state
	local tab = "Engine"
	local zone = Progression.PAINT_ZONES[1]
	local color: string? = nil
	local finish: string? = nil
	local panel: Panel.Panel

	local function ownView(): any?
		local station = ctx.app and ctx.app.stations and ctx.app.stations:ownStation()
		return station and station.view
	end

	-- Shows the selection on the engine without buying it.
	local function preview(build: any)
		local view = ownView()
		if not view then
			return
		end
		local paint = table.clone(build.paint or {})
		if color and finish then
			paint[zone] = { color = color, finish = finish }
		end
		view:setPaint(paint)
	end

	local function restore()
		local view = ownView()
		local build = state:activeBuild()
		if view and build then
			view:setPaint(build.paint or {})
		end
	end

	local function engineTab(build: any)
		local current = (build.paint or {})[zone]
		color = color or (current and current.color) or "Natural"
		finish = finish or (current and current.finish) or "Gloss"
		local zones = {}
		for _, z in Progression.PAINT_ZONES do
			table.insert(zones, { value = z, text = Paint.ZONE_NAMES[z] or z })
		end
		local zoneRow = Kit.choice(zones, zone, function(v: any)
			zone = v
			local c = (build.paint or {})[zone]
			color = (c and c.color) or "Natural"
			finish = (c and c.finish) or "Gloss"
			panel.refresh()
		end)
		zoneRow.Name = "Zones"
		zoneRow.LayoutOrder = 1
		zoneRow.Parent = body
		local swatches = Kit.new("Frame", {
			Name = "Swatches",
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			LayoutOrder = 2,
			Parent = body,
		})
		Kit.new("UIGridLayout", {
			CellSize = UDim2.new(0, 48, 0, 48),
			CellPadding = UDim2.new(0, 6, 0, 6),
			SortOrder = Enum.SortOrder.LayoutOrder,
			Parent = swatches,
		})
		for i, entry in Progression.PAINT_COLORS do
			local selected = entry.id == color
			local swatch = Kit.new("TextButton", {
				Name = "Color_" .. entry.id,
				Text = "",
				AutoButtonColor = true,
				BackgroundColor3 = Progression.paintColor(entry.id),
				BorderSizePixel = 0,
				LayoutOrder = i,
				Parent = swatches,
			}, {
				Kit.corner(8),
				Kit.stroke(if selected then Theme.colors.text else Theme.colors.stroke, if selected then 3 else 1),
			})
			Kit.on(swatch, "Activated", function()
				Kit.sound("ui_click")
				color = entry.id
				preview(build)
				panel.refresh()
			end)
		end
		local entry = Progression.paintById[color :: string]
		Kit.label(if entry then entry.name else "", {
			LayoutOrder = 3,
			FontFace = Theme.fontMedium,
			Parent = body,
		})
		local finishes = {}
		for _, f in Progression.PAINT_FINISHES do
			table.insert(finishes, { value = f, text = f })
		end
		local finishRow = Kit.choice(finishes, finish, function(v: any)
			finish = v
			preview(build)
		end)
		finishRow.Name = "Finishes"
		finishRow.LayoutOrder = 4
		finishRow.Parent = body
		local same = current and current.color == color and current.finish == finish
		local apply = Kit.button(
			if same then "Already applied" else "Paint " .. Fmt.money(Progression.PAINT_PRICE),
			function()
				ctx.request("Paint", { zone = zone, color = color, finish = finish }, function(ok: boolean)
					if ok then
						ctx.sound("ui_purchase")
					else
						restore()
					end
				end)
			end,
			"primary",
			{ Name = "Apply", LayoutOrder = 5, Parent = body }
		)
		if same then
			Kit.setEnabled(apply, false, "No change.")
		elseif state:money() < Progression.PAINT_PRICE then
			Kit.setEnabled(apply, false, "Not enough money.")
		end
		Kit.muted(
			"The engine shows your choice as a preview until you leave this tab. Parts painted: "
				.. (Paint.ZONE_NAMES[zone] or zone)
				.. ".",
			{
				LayoutOrder = 6,
				Parent = body,
			}
		)
		preview(build)
	end

	local function bayTab()
		local profile = state.profile
		local workshop = (profile and profile.workshop) or {}
		local order = 1
		for _, key in Progression.WORKSHOP_KEYS do
			local options = Progression.WORKSHOP[key]
			local card = Kit.card({ Name = "Bay_" .. key, LayoutOrder = order, Parent = body }, 4)
			order += 1
			Kit.label(Progression.WORKSHOP_LABELS[key] or key, { FontFace = Theme.fontBold, Parent = card })
			for _, option in options do
				local selected = workshop[key] == option.id
				local price = Progression.workshopPrice(workshop, key, option.id)
				local priceText = if price > 0 then Fmt.money(price) elseif option.price > 0 then "owned" else "free"
				local text = option.name .. "  ·  " .. priceText
				local button = Kit.button(
					(if selected then "● " else "○ ") .. text,
					function()
						ctx.request("SetWorkshop", { key = key, value = option.id }, function(ok: boolean)
							if ok and price > 0 then
								ctx.sound("ui_purchase")
							end
						end)
					end,
					if selected then "primary" else "ghost",
					{
						Name = "Option_" .. option.id,
						Size = UDim2.new(1, 0, 0, 30),
						AutomaticSize = Enum.AutomaticSize.None,
						TextXAlignment = Enum.TextXAlignment.Left,
						Parent = card,
					}
				)
				if selected then
					Kit.setEnabled(button, false, "Already selected.")
				elseif state:money() < price then
					Kit.setEnabled(button, false, "Not enough money.")
				end
			end
		end
		Kit.muted(
			"Each option is bought once; switching back to it later is free. Your bay's look is saved with your profile and everyone in the workshop sees it.",
			{
				LayoutOrder = order,
				Parent = body,
			}
		)
	end

	local function refresh()
		Kit.clear(body)
		local tabs = Kit.choice(
			{ { value = "Engine", text = "Engine paint" }, { value = "Bay", text = "Bay" } },
			tab,
			function(v: any)
				tab = v
				if tab ~= "Engine" then
					restore()
				end
				panel.refresh()
			end
		)
		tabs.Name = "Tabs"
		tabs.LayoutOrder = 0
		tabs.Parent = body
		if tab == "Bay" then
			bayTab()
			return
		end
		local build = state:activeBuild()
		if not build then
			Panel.empty(body, "Select or create a build first.", "Builds", function()
				ctx.open("builds")
			end)
			return
		end
		engineTab(build)
	end

	panel = {
		id = "paint",
		title = "Paint & bay",
		frame = root,
		refresh = refresh,
		watches = Panel.set("builds", "activeBuild", "money", "workshop"),
		opened = function()
			color = nil
			finish = nil
		end,
		closed = function()
			color = nil
			finish = nil
			restore()
		end,
	}
	return panel
end

return Paint
