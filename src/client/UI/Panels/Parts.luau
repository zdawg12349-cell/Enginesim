--!strict
-- Parts: browse a slot's options with their real trade-offs, see why a part
-- does not fit, preview it as a ghost on the engine, buy, install and
-- remove. Installs are queued jobs played out by the install animation.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local PartSlots = require(Shared.Data.PartSlots)
local Compatibility = require(Shared.Engine.Compatibility)
local UI = script.Parent.Parent
local Kit = require(UI.Kit)
local Theme = require(UI.Theme)
local Fmt = require(UI.Fmt)
local Panel = require(UI.Panel)

local Parts = {}

local TIER_NAMES = { [1] = "Stock", [2] = "Street", [3] = "Sport", [4] = "Race", [5] = "Extreme" }

-- What a part card shows and allows, as a pure function (tested).
-- Returns { fits, reason, installed, owned, price, action, actionText,
-- removable, removeReason, pending }. "installed" is the projected state
-- (after queued jobs); pending says a queued job changes this part.
function Parts.describe(
	state: any,
	engine: any,
	build: any,
	projected: { [string]: string },
	slot: string,
	part: any
): { [string]: any }
	local installed = projected[slot] == part.id
	local fits, reason = Compatibility.checkInstall(engine, projected, slot, part.id)
	local price = state:partPrice(part.id, engine.id)
	local owned = not state:needsPurchase(part.id, engine.id)
	local out = {
		fits = fits,
		reason = reason,
		installed = installed,
		owned = owned,
		price = price,
		action = "none",
		actionText = "",
		removable = false,
		removeReason = nil :: string?,
		pending = nil :: string?,
	}
	local fitted = (build.installed or {})[slot] == part.id
	if installed and not fitted then
		out.pending = "Install queued"
	elseif fitted and not installed then
		out.pending = "Removal queued"
	end
	if installed then
		local ok, why = Compatibility.checkRemove(engine, projected, slot)
		out.removable = ok
		out.removeReason = why
	elseif fits then
		if owned then
			out.action = "install"
			out.actionText = if projected[slot] then "Swap in" else "Install"
		else
			out.action = "buyInstall"
			out.actionText = "Buy & install " .. Fmt.money(price)
			if state:money() < price then
				out.fits = false
				out.reason = "Not enough money (" .. Fmt.money(price) .. ")."
			end
		end
	end
	return out
end

function Parts.new(ctx: Panel.Ctx): Panel.Panel
	local root, body = Panel.scrolling("Parts")
	local state = ctx.state
	local slotKey: string? = nil
	local previewing: string? = nil
	local expanded: { [string]: boolean } = {}
	local panel: Panel.Panel

	local function ownView(): any?
		local station = ctx.app and ctx.app.stations and ctx.app.stations:ownStation()
		return station and station.view
	end

	local function clearPreview()
		local view = ownView()
		if view then
			view:clearGhost()
			view:setHighlight(nil)
		end
		previewing = nil
	end

	local function preview(slot: string, partId: string, ok: boolean)
		local view = ownView()
		previewing = partId
		if view then
			view:showGhost(slot, partId, ok)
			view:setHighlight(slot, if ok then Theme.colors.info else Theme.colors.danger)
		end
		if ctx.app and ctx.app.inspectOwn then
			ctx.app:inspectOwn(slot)
		end
	end

	local function slotList(engine: any, build: any, projected: { [string]: string })
		local done, total = Compatibility.progress(engine, build.installed)
		Kit.muted(
			string.format("%d / %d installed  ·  choose a slot", done, total),
			{ LayoutOrder = 0, Parent = body }
		)
		local group = ""
		for _, slot in PartSlots.list do
			if slot.group ~= group then
				group = slot.group
				Kit.label(group:upper(), {
					LayoutOrder = slot.index * 2 - 1,
					TextColor3 = Theme.colors.faint,
					TextSize = Theme.text.small,
					FontFace = Theme.fontBold,
					Parent = body,
				})
			end
			local status, reason = Compatibility.slotStatus(engine, projected, slot.key)
			local row = Kit.button(
				"",
				function()
					slotKey = slot.key
					panel.refresh()
					if ctx.app and ctx.app.inspectOwn then
						ctx.app:inspectOwn(slot.key)
					end
				end,
				"ghost",
				{
					Name = "Slot_" .. slot.key,
					Size = UDim2.new(1, 0, 0, 40),
					AutomaticSize = Enum.AutomaticSize.None,
					LayoutOrder = slot.index * 2,
					Parent = body,
				}
			)
			Kit.label(string.format("%d. %s", slot.index, PartSlots.displayName(slot, engine)), {
				Size = UDim2.new(0.62, 0, 0, 18),
				Position = UDim2.new(0, 0, 0, 3),
				AutomaticSize = Enum.AutomaticSize.None,
				FontFace = Theme.fontMedium,
				Parent = row,
			})
			Kit.muted(if projected[slot.key] then Panel.partName(projected[slot.key]) else (reason or "Empty"), {
				Size = UDim2.new(0.62, 0, 0, 14),
				Position = UDim2.new(0, 0, 0, 22),
				AutomaticSize = Enum.AutomaticSize.None,
				TextTruncate = Enum.TextTruncate.AtEnd,
				Parent = row,
			})
			local pill = Kit.pill(status, Theme.statusColor(status))
			pill.AnchorPoint = Vector2.new(1, 0.5)
			pill.Position = UDim2.new(1, 0, 0.5, 0)
			pill.Parent = row
		end
	end

	local function partCard(
		engine: any,
		build: any,
		projected: { [string]: string },
		slot: string,
		part: any,
		order: number
	)
		local info = Parts.describe(state, engine, build, projected, slot, part)
		local card = Kit.card({ Name = "Part_" .. part.id, LayoutOrder = order, Parent = body })
		if info.installed then
			Kit.stroke(Theme.colors.good, 2).Parent = card
		elseif previewing == part.id then
			Kit.stroke(Theme.colors.info, 2).Parent = card
		end
		Kit.heading(part.name, { TextSize = Theme.text.label, Parent = card })
		local pills = Kit.stack({ Parent = card }, "x", 6)
		pills.Size = UDim2.new(1, 0, 0, 22)
		Kit.pill(TIER_NAMES[part.tier] or ("Tier " .. part.tier), Theme.colors.info).Parent = pills
		if info.pending then
			Kit.pill(info.pending, Theme.colors.warn).Parent = pills
		elseif info.installed then
			Kit.pill("Installed", Theme.colors.good).Parent = pills
		elseif info.owned then
			Kit.pill("Owned", Theme.colors.good).Parent = pills
		else
			Kit.pill(if info.price > 0 then Fmt.money(info.price) else "Free", Theme.colors.accent).Parent = pills
		end
		if part.fitment == "Universal" then
			Kit.pill("Universal", Theme.colors.faint).Parent = pills
		end
		Kit.label(part.description, { TextColor3 = Theme.colors.muted, TextSize = Theme.text.small, Parent = card })
		if expanded[part.id] or info.installed then
			for _, pro in part.pros do
				Kit.label("+ " .. pro, { TextColor3 = Theme.colors.good, TextSize = Theme.text.small, Parent = card })
			end
			for _, con in part.cons do
				Kit.label(
					"– " .. con,
					{ TextColor3 = Theme.colors.danger, TextSize = Theme.text.small, Parent = card }
				)
			end
		end
		if not info.installed and not info.fits and info.reason then
			Kit.label("✕ " .. info.reason, {
				Name = "Reason",
				TextColor3 = Theme.colors.danger,
				TextSize = Theme.text.small,
				FontFace = Theme.fontMedium,
				Parent = card,
			})
		end

		local buttons = {}
		if not info.installed and #part.pros + #part.cons > 0 then
			table.insert(
				buttons,
				Kit.button(if expanded[part.id] then "Hide" else "Trade-offs", function()
					expanded[part.id] = not expanded[part.id]
					panel.refresh()
				end, "ghost", { Name = "TradeOffs" })
			)
		end
		if not info.installed then
			table.insert(
				buttons,
				Kit.button("Preview", function()
					preview(slot, part.id, info.fits)
					panel.refresh()
				end, "secondary", { Name = "Preview" })
			)
		end
		if info.action ~= "none" then
			local install = Kit.button(info.actionText, function()
				ctx.request(
					"Install",
					{ slot = slot, partId = part.id, autoBuy = info.action == "buyInstall" },
					function(ok: boolean)
						if ok then
							clearPreview()
							if info.action == "buyInstall" then
								ctx.sound("ui_purchase")
							end
						end
					end
				)
			end, "primary", { Name = "Install" })
			if not info.fits then
				Kit.setEnabled(install, false, info.reason)
			end
			table.insert(buttons, install)
			if not info.owned and info.fits then
				table.insert(
					buttons,
					Kit.button("Buy only", function()
						ctx.request("BuyPart", { partId = part.id, engineId = engine.id }, function(ok: boolean)
							if ok then
								ctx.sound("ui_purchase")
							end
						end)
					end, "secondary", { Name = "Buy" })
				)
			end
		end
		if info.installed and part.price >= 0 then
			local remove = Kit.button("Remove", function()
				ctx.request("Remove", { slot = slot })
			end, "danger", { Name = "Remove" })
			if not info.removable then
				Kit.setEnabled(remove, false, info.removeReason)
			end
			table.insert(buttons, remove)
			if not info.removable and info.removeReason then
				Kit.muted(info.removeReason, { Parent = card })
			end
		end
		if #buttons > 0 then
			Kit.buttonRow(buttons).Parent = card
		end
	end

	local function slotView(engine: any, build: any, projected: { [string]: string }, key: string)
		local slot = PartSlots.byKey[key]
		Kit.button("‹ All slots", function()
			slotKey = nil
			clearPreview()
			panel.refresh()
		end, "ghost", { Name = "Back", LayoutOrder = 0, Parent = body })
		Kit.heading(PartSlots.displayName(slot, engine), { LayoutOrder = 1, Parent = body })
		Kit.label(slot.description, { LayoutOrder = 2, TextColor3 = Theme.colors.muted, Parent = body })
		local status, reason = Compatibility.slotStatus(engine, projected, key)
		local info = Kit.stack({ LayoutOrder = 3, Parent = body }, "y", 2)
		Kit.stat("Status", status .. (if reason then " — " .. reason else ""), Theme.statusColor(status)).Parent =
			info
		Kit.stat("Fitted", Panel.partName(projected[key])).Parent = info
		Kit.stat("Install time", Fmt.duration(state:installTime(key))).Parent = info
		local options = Compatibility.optionsFor(engine, key)
		if #options == 0 then
			Panel.empty(body, "No parts for this slot fit this engine.")
		end
		for i, part in options do
			partCard(engine, build, projected, key, part, 10 + i)
		end
	end

	local function refresh()
		Kit.clear(body)
		local build, engine = Panel.activeBuild(state)
		if not build or not engine then
			Panel.empty(body, "Select or create a build first.", "Builds", function()
				ctx.open("builds")
			end)
			return
		end
		local projected = Panel.projected(build, state.jobs)
		if slotKey and PartSlots.byKey[slotKey] then
			slotView(engine, build, projected, slotKey)
		else
			slotList(engine, build, projected)
		end
	end

	panel = {
		id = "parts",
		title = "Parts",
		frame = root,
		refresh = refresh,
		watches = Panel.set("builds", "activeBuild", "money", "ownedParts", "jobs"),
		opened = function(args: any?)
			if type(args) == "table" and type(args.slot) == "string" and PartSlots.byKey[args.slot] then
				slotKey = args.slot
			end
		end,
		closed = function()
			clearPreview()
		end,
	}
	return panel
end

return Parts
