--!strict
-- Money, purchases and rewards. Every function works on a request context
-- (see Context.new) so it can be unit-tested without Roblox services:
--   ctx.profile   the player's profile (mutated in place)
--   ctx.now       unix time of the request
--   ctx.notes     toasts to show the player { kind, text }
--   ctx.dirty     profile sections that changed (pushed to the client)
-- Prices always come from the shared catalog on the server; the client never
-- supplies a price.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")
local EngineDefinitions = require(Shared.Data.EngineDefinitions)
local PartCatalog = require(Shared.Data.PartCatalog)
local Progression = require(Shared.Data.Progression)
local Compatibility = require(Shared.Engine.Compatibility)
local Format = require(Shared.Util.Format)
local Profile = require(script.Parent.Profile)

local Economy = {}

local function note(ctx: any, kind: string, text: string)
	table.insert(ctx.notes, { kind = kind, text = text })
end

local function money(amount: number): string
	return Format.money(amount)
end

-- Adds money (rewards). Counts toward "earn" challenges and stats.
function Economy.grant(ctx: any, amount: number, reason: string?)
	if amount <= 0 then
		return
	end
	local profile = ctx.profile
	amount = math.floor(amount)
	profile.money = math.min(profile.money + amount, Progression.MAX_MONEY)
	profile.stats.moneyEarned += amount
	ctx.dirty.money = true
	ctx.dirty.stats = true
	if reason then
		note(ctx, "Money", string.format("+%s  %s", money(amount), reason))
	end
	Economy.progress(ctx, "earn", amount)
end

-- Removes money for a purchase. Returns ok, reason.
function Economy.charge(ctx: any, amount: number): (boolean, string?)
	local profile = ctx.profile
	amount = math.floor(amount)
	if amount <= 0 then
		return true, nil
	end
	if profile.money < amount then
		return false,
			string.format("Not enough money: this costs %s and you have %s.", money(amount), money(profile.money))
	end
	profile.money -= amount
	ctx.dirty.money = true
	return true, nil
end

--------------------------------------------------------------------------------
-- Purchases
--------------------------------------------------------------------------------

-- Returns unlocked, reason (shared with the client's engine shop).
Economy.engineUnlocked = Progression.engineUnlocked

-- Buys an engine (with its factory parts). Returns ok, reason.
function Economy.buyEngine(ctx: any, engineId: any): (boolean, string?)
	local engine = if type(engineId) == "string" then EngineDefinitions.byId[engineId] else nil
	if not engine then
		return false, "Unknown engine."
	end
	local profile = ctx.profile
	if profile.ownedEngines[engine.id] then
		return false, "You already own this engine."
	end
	local unlocked, why = Economy.engineUnlocked(profile, engine)
	if not unlocked then
		return false, why
	end
	local ok, reason = Economy.charge(ctx, engine.price)
	if not ok then
		return false, reason
	end
	profile.ownedEngines[engine.id] = true
	-- The engine arrives with its factory components.
	for _, partId in engine.stock do
		local part = PartCatalog.byId[partId]
		if part then
			profile.ownedParts[PartCatalog.ownershipKey(part, engine.id)] = true
		end
	end
	profile.stats.enginesOwned += 1
	ctx.dirty.ownedEngines = true
	ctx.dirty.ownedParts = true
	ctx.dirty.stats = true
	note(ctx, "Purchase", "Bought the " .. engine.name .. ".")
	Economy.checkAchievements(ctx)
	return true, nil
end

-- Buys a part for an engine. Returns ok, reason.
function Economy.buyPart(ctx: any, partId: any, engineId: any): (boolean, string?)
	local part = if type(partId) == "string" then PartCatalog.byId[partId] else nil
	local engine = if type(engineId) == "string" then EngineDefinitions.byId[engineId] else nil
	if not part or not engine then
		return false, "Unknown part or engine."
	end
	local profile = ctx.profile
	if not profile.ownedEngines[engine.id] then
		return false, "You do not own this engine."
	end
	local fits, why = Compatibility.fitsEngine(part, engine)
	if not fits then
		return false, why
	end
	if Profile.ownsPart(profile, part.id, engine.id) then
		return false, "You already own this part."
	end
	local price = PartCatalog.priceFor(part, engine)
	local ok, reason = Economy.charge(ctx, price)
	if not ok then
		return false, reason
	end
	profile.ownedParts[PartCatalog.ownershipKey(part, engine.id)] = true
	ctx.dirty.ownedParts = true
	note(ctx, "Purchase", string.format("Bought %s for %s.", part.name, money(price)))
	return true, nil
end

-- Changes one part of the bay's look. Paid options are bought once; free
-- and previously bought options switch for nothing. Returns ok, reason.
function Economy.setWorkshop(ctx: any, key: any, id: any): (boolean, string?)
	local option = Progression.workshopOption(key, id)
	if not option then
		return false, "Unknown bay option."
	end
	local workshop = ctx.profile.workshop
	if workshop[key] == id then
		return true, nil
	end
	local price = Progression.workshopPrice(workshop, key, id)
	if price > 0 then
		local ok, reason = Economy.charge(ctx, price)
		if not ok then
			return false, reason
		end
		workshop.owned[key .. ":" .. id] = true
		note(ctx, "Purchase", string.format("Bought %s for your bay (%s).", option.name, money(price)))
	end
	workshop[key] = id
	ctx.dirty.workshop = true
	return true, nil
end

--------------------------------------------------------------------------------
-- Daily reward, playtime, offline earnings
--------------------------------------------------------------------------------

Economy.dailyStatus = Progression.dailyStatus

function Economy.claimDaily(ctx: any): (boolean, string?)
	local profile = ctx.profile
	local status = Economy.dailyStatus(profile, ctx.now)
	if not status.canClaim then
		local hours = math.ceil(status.secondsUntilReset / 3600)
		return false, string.format("Already claimed today. Come back in about %d h.", hours)
	end
	profile.daily.lastClaimDay = Progression.dayNumber(ctx.now)
	profile.daily.streak = status.nextStreak
	ctx.dirty.daily = true
	Economy.grant(ctx, status.reward, string.format("Daily reward (day %d streak)", status.nextStreak))
	return true, nil
end

-- Advances playtime by dt seconds and pays the playtime reward.
function Economy.tickPlaytime(ctx: any, dt: number)
	local profile = ctx.profile
	profile.stats.playtime += dt
	profile.playtimeAccum += dt
	if profile.playtimeAccum >= Progression.PLAYTIME_INTERVAL then
		profile.playtimeAccum -= Progression.PLAYTIME_INTERVAL
		Economy.grant(ctx, Progression.PLAYTIME_REWARD, "Playtime bonus")
	end
	Economy.checkAchievements(ctx)
end

-- Pays capped offline earnings once per session (on join).
function Economy.payOffline(ctx: any)
	local profile = ctx.profile
	local away = ctx.now - profile.lastOnline
	local amount = Progression.offlineEarnings(profile.stats.bestHp, away)
	if amount > 0 then
		local hours = math.min(away, Progression.OFFLINE_CAP_SECONDS) / 3600
		Economy.grant(ctx, amount, string.format("Workshop dyno rental while away (%.1f h)", hours))
	end
	profile.lastOnline = ctx.now
end

--------------------------------------------------------------------------------
-- Challenges & achievements
--------------------------------------------------------------------------------

function Economy.refreshChallenges(ctx: any)
	local profile = ctx.profile
	local today = Progression.dayNumber(ctx.now)
	if profile.challenges.day ~= today then
		profile.challenges = { day = today, progress = {}, completed = {}, claimed = {} }
		ctx.dirty.challenges = true
	end
end

local function completeChallenge(ctx: any, challenge: any)
	local c = ctx.profile.challenges
	if not c.completed[challenge.id] then
		c.completed[challenge.id] = true
		ctx.dirty.challenges = true
		note(ctx, "Challenge", "Challenge complete: " .. challenge.text .. ". Claim your reward!")
	end
end

-- Counter challenge progress ("dynoRun", "install", "tune", "start", "earn").
function Economy.progress(ctx: any, event: string, amount: number)
	Economy.refreshChallenges(ctx)
	local c = ctx.profile.challenges
	for _, challenge in Progression.dailyChallenges(c.day) do
		if challenge.kind == "counter" and challenge.event == event and not c.completed[challenge.id] then
			c.progress[challenge.id] = (c.progress[challenge.id] or 0) + amount
			ctx.dirty.challenges = true
			if c.progress[challenge.id] >= challenge.target then
				completeChallenge(ctx, challenge)
			end
		end
	end
end

-- Dyno challenges evaluated against a valid server-side result.
function Economy.dynoChallenges(ctx: any, result: any)
	Economy.refreshChallenges(ctx)
	local c = ctx.profile.challenges
	for _, challenge in Progression.dailyChallenges(c.day) do
		if challenge.kind == "dyno" and not c.completed[challenge.id] then
			local filter = challenge.filter
			local eligible = filter == nil
				or (filter == "NA" and result.naturallyAspirated)
				or (filter == "Diesel" and result.diesel)
				or (filter == "Stock" and result.stockBlock)
			if eligible then
				local value = 0
				if challenge.stat == "hp" then
					value = result.peakHp
				elseif challenge.stat == "torque" then
					value = result.peakTorque
				elseif challenge.stat == "boost" then
					value = result.maxBoost
				elseif challenge.stat == "rpm" then
					value = result.maxRpm or 0
				end
				c.progress[challenge.id] = math.max(c.progress[challenge.id] or 0, value)
				ctx.dirty.challenges = true
				if value >= challenge.target then
					completeChallenge(ctx, challenge)
				end
			end
		end
	end
end

function Economy.claimChallenge(ctx: any, id: any): (boolean, string?)
	Economy.refreshChallenges(ctx)
	local c = ctx.profile.challenges
	local challenge = if type(id) == "string" then Progression.challengeById[id] else nil
	if not challenge then
		return false, "Unknown challenge."
	end
	local active = false
	for _, today in Progression.dailyChallenges(c.day) do
		if today.id == id then
			active = true
		end
	end
	if not active then
		return false, "That challenge is not active today."
	end
	if not c.completed[id] then
		return false, "Complete the challenge first."
	end
	if c.claimed[id] then
		return false, "Reward already claimed."
	end
	c.claimed[id] = true
	ctx.dirty.challenges = true
	Economy.grant(ctx, challenge.reward, "Challenge: " .. challenge.text)
	return true, nil
end

-- Updates a statistic ("add" or "max") and checks achievements.
function Economy.stat(ctx: any, key: string, value: number, mode: string?)
	local stats = ctx.profile.stats
	if mode == "max" then
		stats[key] = math.max(stats[key] or 0, value)
	else
		stats[key] = (stats[key] or 0) + value
	end
	ctx.dirty.stats = true
	Economy.checkAchievements(ctx)
end

function Economy.checkAchievements(ctx: any)
	local profile = ctx.profile
	for _, achievement in Progression.ACHIEVEMENTS do
		if
			not profile.achievements[achievement.id]
			and (profile.stats[achievement.stat] or 0) >= achievement.target
		then
			profile.achievements[achievement.id] = true
			ctx.dirty.achievements = true
			note(ctx, "Achievement", "Achievement unlocked: " .. achievement.name)
			Economy.grant(ctx, achievement.reward, achievement.name)
		end
	end
end

--------------------------------------------------------------------------------
-- Dyno payout
--------------------------------------------------------------------------------

-- Pays a valid dyno result and updates records. `build` is the build that
-- produced it (its bestResult must not yet include this run). The
-- improvement bonus is measured against the best result ever recorded for
-- this engine type, and repeats are counted across all of the profile's
-- recent runs, so new or duplicated builds cannot re-earn old bonuses.
function Economy.dynoPayout(ctx: any, build: any, result: any): number
	local profile = ctx.profile
	local stats = profile.stats
	local engineId = build.engineId
	local previousEngineBest =
		math.max(if build.bestResult then build.bestResult.peakHp else 0, profile.engineBest[engineId] or 0)
	local improvement = math.max(0, result.peakHp - previousEngineBest)
	local tolerance = math.max(1, result.peakHp * 0.01)
	local repeats = 0
	for _, old in profile.dynoHistory do
		if
			old.engineId == engineId
			and ctx.now - old.time <= Progression.DYNO_REPEAT_WINDOW
			and math.abs(old.hp - result.peakHp) <= tolerance
		then
			repeats += 1
		end
	end
	table.insert(profile.dynoHistory, 1, { engineId = engineId, hp = result.peakHp, time = ctx.now })
	while #profile.dynoHistory > Progression.DYNO_HISTORY do
		table.remove(profile.dynoHistory)
	end
	profile.engineBest[engineId] = math.max(previousEngineBest, result.peakHp)
	ctx.dirty.engineBest = true
	local reward = Progression.dynoReward(result.peakHp, improvement, repeats)
	local previousBest = stats.bestHp
	Economy.grant(ctx, reward, string.format("Dyno run: %.1f hp", result.peakHp))
	-- Milestones crossed for the first time.
	for _, milestone in Progression.HP_MILESTONES do
		if previousBest < milestone and result.peakHp >= milestone then
			Economy.grant(ctx, Progression.milestoneReward(milestone), string.format("%d hp milestone!", milestone))
		end
	end
	Economy.stat(ctx, "dynoRuns", 1)
	Economy.stat(ctx, "bestHp", result.peakHp, "max")
	if result.naturallyAspirated then
		Economy.stat(ctx, "bestHpNA", result.peakHp, "max")
	end
	if result.stockBlock then
		Economy.stat(ctx, "bestHpStock", result.peakHp, "max")
	end
	if result.diesel then
		Economy.stat(ctx, "bestTorqueDiesel", result.peakTorque, "max")
	end
	Economy.stat(ctx, "maxBoost", result.maxBoost, "max")
	Economy.stat(ctx, "maxDynoRpm", result.maxRpm or 0, "max")
	Economy.progress(ctx, "dynoRun", 1)
	Economy.dynoChallenges(ctx, result)
	return reward
end

return Economy
