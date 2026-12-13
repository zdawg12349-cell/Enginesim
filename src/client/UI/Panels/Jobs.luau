--!strict
-- Assembly queue: the job on the stand with live progress and the jobs
-- waiting behind it (each one an animated install or removal).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local PartSlots = require(Shared.Data.PartSlots)
local EngineDefinitions = require(Shared.Data.EngineDefinitions)
local UI = script.Parent.Parent
local Kit = require(UI.Kit)
local Theme = require(UI.Theme)
local Fmt = require(UI.Fmt)
local Panel = require(UI.Panel)

local Jobs = {}

-- Human description of a job.
function Jobs.describe(job: any, engine: any?): string
	local slot = PartSlots.byKey[job.slot]
	local slotName = if slot then PartSlots.displayName(slot, engine) else tostring(job.slot)
	if job.action == "Remove" then
		return "Remove " .. Panel.partName(job.replacing or job.partId) .. " (" .. slotName .. ")"
	elseif job.replacing then
		return "Swap " .. Panel.partName(job.replacing) .. " → " .. Panel.partName(job.partId)
	end
	return "Install " .. Panel.partName(job.partId) .. " (" .. slotName .. ")"
end

-- Progress 0..1 and seconds left of a running job at server time `now`.
function Jobs.progress(job: any, now: number): (number, number)
	local duration = math.max((job.endsAt or now) - (job.startedAt or now), 1e-3)
	local f = math.clamp((now - (job.startedAt or now)) / duration, 0, 1)
	return f, math.max(0, (job.endsAt or now) - now)
end

function Jobs.new(ctx: Panel.Ctx): Panel.Panel
	local root, body = Panel.scrolling("Jobs")
	local state = ctx.state
	local setBar: ((number, Color3?) -> ())? = nil
	local remaining: TextLabel? = nil
	local panel: Panel.Panel

	local function refresh()
		Kit.clear(body)
		setBar = nil
		remaining = nil
		local build = state:activeBuild()
		local engine = build and EngineDefinitions.byId[build.engineId]
		local jobs = state.jobs
		local now = state:serverNow()
		if not jobs.current and #jobs.queued == 0 then
			Panel.empty(
				body,
				"Nothing on the stand. Install parts from the Parts or Checklist tab.",
				"Checklist",
				function()
					ctx.open("checklist")
				end
			)
		end
		if jobs.current then
			local card = Kit.card({ Name = "Current", LayoutOrder = 0, Parent = body })
			Kit.label("ON THE STAND", {
				FontFace = Theme.fontBold,
				TextColor3 = Theme.colors.accent,
				TextSize = Theme.text.small,
				Parent = card,
			})
			Kit.heading(Jobs.describe(jobs.current, engine), { TextSize = Theme.text.label, Parent = card })
			local f, left = Jobs.progress(jobs.current, now)
			local bar, set = Kit.bar(f, Theme.colors.accent, 10)
			bar.Name = "Progress"
			bar.Parent = card
			setBar = set
			remaining = Kit.muted(Fmt.duration(left) .. " left", { Name = "Remaining", Parent = card })
		end
		for i, job in jobs.queued do
			local card = Kit.card({ Name = "Queued" .. i, LayoutOrder = i, Parent = body })
			Kit.label(string.format("%d. %s", i, Jobs.describe(job, engine)), { Parent = card })
			Kit.muted(Fmt.duration(job.duration or 0), { Parent = card })
		end
		if jobs.current or #jobs.queued > 0 then
			Kit.button("Cancel all work", function()
				ctx.request("CancelJobs")
			end, "danger", { Name = "Cancel", LayoutOrder = 100, Parent = body })
			Kit.muted("Parts you bought stay in your inventory.", { LayoutOrder = 101, Parent = body })
		end
		local settings = state:settings()
		Kit.muted(
			if settings.fastInstall
				then "Fast install is on (Settings): animations are shortened."
				else "Tip: turn on Fast install in Settings for quicker jobs.",
			{ LayoutOrder = 102, Parent = body }
		)
	end

	panel = {
		id = "jobs",
		title = "Assembly queue",
		frame = root,
		refresh = refresh,
		step = function(_dt: number)
			local current = state.jobs.current
			if current and setBar and remaining then
				local f, left = Jobs.progress(current, state:serverNow())
				setBar(f)
				remaining.Text = Fmt.duration(left) .. " left"
			end
		end,
		watches = Panel.set("jobs", "builds", "activeBuild", "settings"),
	}
	return panel
end

return Jobs
