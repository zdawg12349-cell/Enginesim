--!strict
-- Progression: daily reward streak, today's three challenges, achievements,
-- horsepower milestones, playtime and offline (dyno rental) earnings. All
-- rewards are granted by the server; this panel shows the same rules
-- (shared Progression module) and claims them.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Progression = require(Shared.Data.Progression)
local UI = script.Parent.Parent
local Kit = require(UI.Kit)
local Theme = require(UI.Theme)
local Fmt = require(UI.Fmt)
local Panel = require(UI.Panel)

local Progress = {}

-- Today's challenges with progress (pure; tested): { challenge, progress,
-- completed, claimed }.
function Progress.challenges(profile: any, now: number): { { [string]: any } }
	local today = Progression.dayNumber(now)
	local c = profile.challenges or {}
	local current = c.day == today
	local out = {}
	for _, challenge in Progression.dailyChallenges(today) do
		local done = current and c.completed and c.completed[challenge.id] == true
		table.insert(out, {
			challenge = challenge,
			progress = if current and c.progress then (c.progress[challenge.id] or 0) else 0,
			completed = done,
			claimed = current and c.claimed and c.claimed[challenge.id] == true,
		})
	end
	return out
end

function Progress.new(ctx: Panel.Ctx): Panel.Panel
	local root, body = Panel.scrolling("Progress")
	local state = ctx.state
	local resetLabel: TextLabel? = nil
	local panel: Panel.Panel

	local function header(parent: Instance, text: string)
		Kit.label(
			text,
			{ FontFace = Theme.fontBold, TextColor3 = Theme.colors.faint, TextSize = Theme.text.small, Parent = parent }
		)
	end

	local function refresh()
		Kit.clear(body)
		resetLabel = nil
		local profile = state.profile
		if not profile then
			Panel.empty(body, "Loading…")
			return
		end
		local now = state:serverNow()
		local stats = profile.stats or {}

		-- Daily reward.
		local daily = Kit.card({ Name = "Daily", LayoutOrder = 1, Parent = body }, 6)
		header(daily, "DAILY REWARD")
		local status = Progression.dailyStatus(profile, now)
		Kit.heading(Fmt.money(status.reward), { TextColor3 = Theme.colors.good, Parent = daily })
		Kit.muted(
			string.format("Day %d of your streak. Rewards grow for 7 days in a row.", status.nextStreak),
			{ Parent = daily }
		)
		local claim = Kit.button(if status.canClaim then "Claim" else "Claimed today", function()
			ctx.request("ClaimDaily", nil, function(ok: boolean)
				if ok then
					ctx.sound("ui_purchase")
				end
			end)
		end, "primary", { Name = "ClaimDaily", Parent = daily })
		if not status.canClaim then
			Kit.setEnabled(claim, false, "Already claimed today.")
		end
		resetLabel =
			Kit.muted("Resets in " .. Fmt.duration(status.secondsUntilReset), { Name = "Reset", Parent = daily })

		-- Challenges.
		local challenges = Kit.card({ Name = "Challenges", LayoutOrder = 2, Parent = body }, 6)
		header(challenges, "TODAY'S CHALLENGES")
		for _, item in Progress.challenges(profile, now) do
			local challenge = item.challenge
			local row = Kit.stack({ Name = "Challenge_" .. challenge.id, Parent = challenges }, "y", 3)
			Kit.stat(challenge.text, Fmt.money(challenge.reward), Theme.colors.good).Parent = row
			if challenge.kind == "counter" then
				local bar = Kit.bar(item.progress / math.max(challenge.target, 1), Theme.colors.accent, 6)
				bar.Parent = row
				Kit.muted(
					string.format("%d / %d", math.min(item.progress, challenge.target), challenge.target),
					{ Parent = row }
				)
			end
			if item.claimed then
				Kit.pill("Claimed", Theme.colors.faint).Parent = row
			elseif item.completed then
				Kit.button("Claim " .. Fmt.money(challenge.reward), function()
					ctx.request("ClaimChallenge", { id = challenge.id }, function(ok: boolean)
						if ok then
							ctx.sound("ui_purchase")
						end
					end)
				end, "good", { Name = "Claim", Parent = row })
			end
		end

		-- Milestones.
		local milestones = Kit.card({ Name = "Milestones", LayoutOrder = 3, Parent = body }, 4)
		header(milestones, "HORSEPOWER MILESTONES")
		local best = stats.bestHp or 0
		Kit.stat("Your best", Fmt.power(best, ctx.units()), Theme.colors.accent).Parent = milestones
		local nextShown = false
		for _, hp in Progression.HP_MILESTONES do
			local reached = best >= hp
			if reached or not nextShown then
				Kit.stat(
					string.format("%s %d hp", if reached then "✓" else "→", hp),
					Fmt.money(Progression.milestoneReward(hp)),
					if reached then Theme.colors.good else Theme.colors.text
				).Parent =
					milestones
				if not reached then
					nextShown = true
					local bar = Kit.bar(best / hp, Theme.colors.accent, 6)
					bar.Parent = milestones
				end
			end
		end

		-- Achievements.
		local achievements = Kit.card({ Name = "Achievements", LayoutOrder = 4, Parent = body }, 4)
		local unlocked = 0
		for _, a in Progression.ACHIEVEMENTS do
			if profile.achievements and profile.achievements[a.id] then
				unlocked += 1
			end
		end
		header(achievements, string.format("ACHIEVEMENTS (%d / %d)", unlocked, #Progression.ACHIEVEMENTS))
		for _, a in Progression.ACHIEVEMENTS do
			local done = profile.achievements and profile.achievements[a.id] == true
			local row = Kit.stack({ Name = "Achievement_" .. a.id, Parent = achievements }, "y", 2)
			Kit.stat(
				(if done then "★ " else "☆ ") .. a.name,
				Fmt.money(a.reward),
				if done then Theme.colors.accent else Theme.colors.muted
			).Parent =
				row
			Kit.muted(a.description, { Parent = row })
			if not done and a.target and a.target > 1 then
				local value = stats[a.stat] or 0
				local bar = Kit.bar(value / a.target, Theme.colors.info, 4)
				bar.Parent = row
			end
		end

		-- Passive income.
		local income = Kit.card({ Name = "Income", LayoutOrder = 5, Parent = body }, 4)
		header(income, "PLAYTIME & OFFLINE")
		Kit.stat(
			"Playtime bonus",
			string.format("%s every %d min", Fmt.money(Progression.PLAYTIME_REWARD), Progression.PLAYTIME_INTERVAL / 60)
		).Parent =
			income
		local rate = Progression.offlineRatePerHour(best)
		Kit.stat("Dyno rental while away", Fmt.money(rate) .. " / hour").Parent = income
		Kit.muted(
			string.format(
				"Paid when you return, up to %d hours. The rate grows with your best dyno result.",
				Progression.OFFLINE_CAP_SECONDS / 3600
			),
			{ Parent = income }
		)

		-- Stats.
		local card = Kit.card({ Name = "Stats", LayoutOrder = 6, Parent = body }, 2)
		header(card, "STATS")
		Kit.stat("Engine starts", Fmt.thousands(stats.starts or 0)).Parent = card
		Kit.stat("Dyno runs", Fmt.thousands(stats.dynoRuns or 0)).Parent = card
		Kit.stat("Builds completed", Fmt.thousands(stats.buildsCompleted or 0)).Parent = card
		Kit.stat("Parts installed", Fmt.thousands(stats.partsInstalled or 0)).Parent = card
		Kit.stat("Money earned", Fmt.money(stats.moneyEarned or 0)).Parent = card
		Kit.stat("Time in the workshop", Fmt.duration(stats.playtime or 0)).Parent = card
	end

	panel = {
		id = "progress",
		title = "Progress",
		frame = root,
		refresh = refresh,
		step = function(_dt: number)
			local label = resetLabel
			if label and state.profile then
				local status = Progression.dailyStatus(state.profile, state:serverNow())
				label.Text = "Resets in " .. Fmt.duration(status.secondsUntilReset)
			end
		end,
		watches = Panel.set("daily", "challenges", "achievements", "stats", "money", "settings"),
	}
	return panel
end

return Progress
