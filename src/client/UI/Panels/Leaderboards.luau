--!strict
-- Leaderboards (Overall, Naturally Aspirated, Stock Block, Diesel; results
-- validated and submitted by the server) and the other bays in this
-- workshop, which you can visit to look at their engines.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local EngineDefinitions = require(Shared.Data.EngineDefinitions)
local UI = script.Parent.Parent
local Kit = require(UI.Kit)
local Theme = require(UI.Theme)
local Fmt = require(UI.Fmt)
local Panel = require(UI.Panel)

local Leaderboards = {}

Leaderboards.DEFAULT_ORDER = { "Overall", "NA", "StockBlock", "Diesel" }
Leaderboards.DEFAULT_NAMES = {
	Overall = "Overall Power",
	NA = "Naturally Aspirated",
	StockBlock = "Stock Block",
	Diesel = "Diesel",
}

function Leaderboards.new(ctx: Panel.Ctx): Panel.Panel
	local root, body = Panel.scrolling("Leaderboards")
	local state = ctx.state
	local tab = "Overall"
	local panel: Panel.Panel

	local function stationsSection(order: number)
		local card = Kit.card({ Name = "Workshop", LayoutOrder = order, Parent = body }, 6)
		Kit.label(
			"IN THIS WORKSHOP",
			{ FontFace = Theme.fontBold, TextColor3 = Theme.colors.faint, TextSize = Theme.text.small, Parent = card }
		)
		local list = {}
		for userId, station in state.stations do
			table.insert(list, { userId = userId, station = station })
		end
		table.sort(list, function(a, b)
			return (a.station.bay or 0) < (b.station.bay or 0)
		end)
		if #list == 0 then
			Kit.muted("Nobody else is here yet.", { Parent = card })
		end
		for _, item in list do
			local station = item.station
			local build = station.build
			local own = item.userId == state.userId
			local engine = build and EngineDefinitions.byId[build.engineId]
			local line = Kit.stack({ Name = "Bay" .. tostring(station.bay), Parent = card }, "y", 2)
			Kit.stat(
				string.format(
					"Bay %d  ·  %s%s",
					station.bay or 0,
					station.displayName or "Player",
					if own then " (you)" else ""
				),
				if build and build.private
					then "Private build"
					elseif build then (build.name or "?") .. " · " .. (if engine then engine.name else "?")
					else "Empty stand",
				if own then Theme.colors.accent else Theme.colors.text
			).Parent =
				line
			if build and not build.private and (build.bestHp or 0) > 0 then
				Kit.muted("Best: " .. Fmt.power(build.bestHp, ctx.units()), { Parent = line })
			end
			Kit.button(if own then "My engine" else "Visit", function()
				if ctx.app then
					if own then
						ctx.app:inspectOwn(nil)
					else
						ctx.app:visit(item.userId)
					end
					ctx.close()
				end
			end, "secondary", { Name = "Visit", Parent = line })
		end
		Kit.muted(
			"Visiting shows another player's engine, its install work and its dyno runs live. Private builds stay covered.",
			{
				Parent = card,
			}
		)
	end

	local function refresh()
		Kit.clear(body)
		local data = state.leaderboards
		local order = (data and data.order) or Leaderboards.DEFAULT_ORDER
		local names = (data and data.names) or Leaderboards.DEFAULT_NAMES
		local options = {}
		for _, key in order do
			table.insert(options, { value = key, text = names[key] or key })
		end
		local tabs = Kit.choice(options, tab, function(v: any)
			tab = v
			panel.refresh()
		end)
		tabs.Name = "Tabs"
		tabs.LayoutOrder = 0
		tabs.Parent = body

		local card = Kit.card({ Name = "Board", LayoutOrder = 1, Parent = body }, 2)
		local entries = data and data.boards and data.boards[tab]
		if not entries then
			Kit.muted("Loading leaderboards…", { Parent = card })
		elseif #entries == 0 then
			Kit.muted("No results yet. Be the first: run the dyno!", { Parent = card })
		else
			for _, entry in entries do
				local own = entry.userId == state.userId
				Kit.stat(
					string.format("#%d  %s", entry.rank or 0, entry.name or "?"),
					string.format("%s  ·  %s", Fmt.power(entry.hp or 0, "Imperial"), entry.engine or "?"),
					if own
						then Theme.colors.accent
						elseif (entry.rank or 99) <= 3 then Theme.colors.warn
						else Theme.colors.text
				).Parent =
					card
			end
		end
		Kit.muted("Only valid dyno runs count. The server checks every result; boards refresh every minute.", {
			LayoutOrder = 2,
			Parent = body,
		})
		Kit.button("Refresh", function()
			ctx.request("GetLeaderboards", nil, function(ok: boolean, boards: any)
				if ok then
					state:applyLeaderboards(boards)
				end
			end)
		end, "ghost", { Name = "Refresh", LayoutOrder = 3, Parent = body })
		stationsSection(4)
	end

	panel = {
		id = "boards",
		title = "Leaderboards",
		frame = root,
		refresh = refresh,
		watches = Panel.set("leaderboards", "stations", "settings"),
	}
	return panel
end

return Leaderboards
