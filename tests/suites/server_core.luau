--!nocheck
-- Server core logic: profile sanitising, purchases, rewards, builds,
-- installation planning, tuning, repairs, persistence locking and rate
-- limiting. These run the real server ModuleScripts from the built place.

local roblox = require("@lune/roblox")
local Enum = roblox.Enum
local T = require("../TestLib")
local F = require("../Fixtures")
local expect = T.expect
local Harness = F.Harness

local req = Harness.newRequire(F.game)
local function server(path: string): any
	return req(Harness.find(F.game, "ServerScriptService/Server/Core/" .. path))
end
local function shared(path: string): any
	return req(Harness.find(F.game, "ReplicatedStorage/Shared/" .. path))
end

local Profile = server("Profile")
local Economy = server("Economy")
local BuildOps = server("BuildOps")
local Context = server("Context")
local Store = server("Store")
local RateLimiter = server("RateLimiter")
local LocalDataStore = server("LocalDataStore")
local Progression = shared("Data/Progression")
local EngineDefinitions = shared("Data/EngineDefinitions")
local PartCatalog = shared("Data/PartCatalog")
local PartSlots = shared("Data/PartSlots")
local Compatibility = shared("Engine/Compatibility")
local Damage = shared("Engine/Damage")
local Ecu = shared("Engine/Ecu")

local NOW = 1_800_000_000 -- fixed unix time for deterministic tests
local DAY = 86400

local function fresh(money: number?): any
	local profile = Profile.sanitize(nil, NOW)
	if money then
		profile.money = money
	end
	return profile
end

local function ctxFor(profile: any, now: number?): any
	return Context.new(profile, now or NOW)
end

local function deepEqual(a: any, b: any, path: string?): (boolean, string?)
	path = path or "root"
	if type(a) ~= type(b) then
		return false, path .. ": type " .. type(a) .. " vs " .. type(b)
	end
	if type(a) ~= "table" then
		if a == b or (a ~= a and b ~= b) then
			return true, nil
		end
		return false, path .. ": " .. tostring(a) .. " vs " .. tostring(b)
	end
	for k, v in a do
		local ok, why = deepEqual(v, b[k], path .. "." .. tostring(k))
		if not ok then
			return false, why
		end
	end
	for k in b do
		if a[k] == nil then
			return false, path .. "." .. tostring(k) .. " missing on left"
		end
	end
	return true, nil
end

local function hasNote(ctx: any, kind: string): boolean
	for _, n in ctx.notes do
		if n.kind == kind then
			return true
		end
	end
	return false
end

-- Assembles the factory engine through planning + applying (as the server's
-- job queue does, without the waiting).
local function assembleStock(ctx: any, build: any)
	local view = table.clone(build.installed)
	for _, item in BuildOps.stockOrder(ctx, build, view) do
		local ok, plan = BuildOps.planInstall(ctx, build, view, item.slot, item.partId, false)
		assert(ok, "plan failed for " .. item.slot .. ": " .. tostring(plan))
		BuildOps.project(view, plan)
		local applied, why = BuildOps.applyPlan(ctx, plan)
		assert(applied, "apply failed for " .. item.slot .. ": " .. tostring(why))
	end
end

--------------------------------------------------------------------------------
T.suite("Server: profile")
--------------------------------------------------------------------------------

T.it("a new profile starts with the starter engine and starting money", function()
	local p = fresh()
	expect.equal(p.money, Progression.START_MONEY, "money")
	expect.truthy(p.ownedEngines[Progression.STARTER_ENGINE], "starter engine owned")
	expect.equal(p.stats.enginesOwned, 1, "engines owned stat")
	expect.equal(#p.buildOrder, 0, "no builds until the server creates one")
	expect.equal(p.version, Profile.VERSION, "version")
end)

T.it("sanitises hostile or corrupted saves into a valid profile", function()
	local stockI4 = EngineDefinitions.byId.i4_na_20.stock
	local raw = {
		version = 2,
		money = 0 / 0,
		ownedEngines = { i4_hr_20 = true, fake_engine = true, d4_20 = "yes", [5] = true },
		ownedParts = {
			["crank_forged|i4_na_20"] = true,
			["crank_forged|nope"] = true,
			["not_a_part|*"] = true,
			["crank_forged|i4_na_20|x"] = true,
			[string.rep("a", 80)] = true,
		},
		builds = {
			b1 = {
				engineId = "i4_na_20",
				name = "My\0Build",
				installed = { Block = stockI4.Block, Crankshaft = "pistons_stock", Pistons = 42, Turbo = "turbo_small" },
				tunes = { { revLimit = 1e9 }, "junk" },
				tuneNames = { "Street", string.rep("x", 100) },
				activeTune = 99,
				health = { Pistons = -50, Block = math.huge, Turbo = 0 / 0 },
				wear = 1e9,
				paint = { Block = { color = "nope", finish = "Gloss" }, Head = { color = 5 } },
				results = { { peakHp = 1e9 }, { peakHp = 150, curve = { { 1000, 50, 200 }, { "a" } } } },
			},
			b2 = { engineId = "unknown" },
			b3 = "string build",
		},
		buildOrder = { "b1", "b2", "b3", "b1", 7 },
		activeBuild = "b2",
		nextBuildId = -4,
		stats = { bestHp = -100, dynoRuns = math.huge, starts = 12 },
		daily = { lastClaimDay = "x", streak = -3 },
		challenges = { day = 5, progress = { unknown = 5 }, completed = { [1] = true } },
		achievements = { first_start = true, not_real = true },
		settings = { volumes = { master = 5, engine = -1, exhaust = 0 / 0 }, units = "Furlongs" },
		workshop = { floor = 12 },
		playtimeAccum = 1e12,
		engineBest = { i4_na_20 = math.huge, fake = 10 },
		dynoHistory = { { engineId = "i4_na_20", hp = 120, time = NOW }, { engineId = "x" }, 5 },
	}
	local p = Profile.sanitize(raw, NOW)
	expect.equal(p.money, Progression.START_MONEY, "NaN money resets to the start value")
	expect.truthy(p.ownedEngines.i4_hr_20, "known engine kept")
	expect.falsy(p.ownedEngines.fake_engine, "unknown engine dropped")
	expect.falsy(p.ownedEngines.d4_20, "non-boolean ownership dropped")
	expect.equal(p.stats.enginesOwned, 2, "owned engine stat is re-derived (hr + starter)")
	expect.truthy(p.ownedParts["crank_forged|i4_na_20"], "valid part key kept")
	local keys = 0
	for _ in p.ownedParts do
		keys += 1
	end
	expect.equal(keys, 1, "invalid part keys dropped")
	expect.equal(#p.buildOrder, 1, "only valid, unique builds kept")
	local b = p.builds.b1
	expect.equal(b.name, EngineDefinitions.byId.i4_na_20.name, "control characters rejected in names")
	expect.equal(b.installed.Crankshaft, nil, "part in the wrong slot dropped")
	expect.equal(b.installed.Pistons, nil, "non-string part dropped")
	expect.equal(b.installed.Turbo, "turbo_small", "valid part kept")
	expect.equal(b.activeTune, Progression.TUNE_SLOTS, "tune slot clamped")
	expect.equal(b.tuneNames[2], Progression.DEFAULT_TUNE_NAMES[2], "overlong tune name rejected")
	expect.equal(b.health.Pistons, 0, "health clamped to 0")
	expect.equal(b.health.Block, 100, "infinite health rejected")
	expect.equal(b.health.Turbo, 100, "NaN health rejected")
	expect.equal(b.wear, 100, "wear clamped")
	expect.equal(next(b.paint), nil, "invalid paint dropped")
	expect.equal(#b.results, 1, "absurd result dropped, valid one kept")
	expect.equal(#b.results[1].curve, 1, "malformed curve points dropped")
	expect.equal(p.activeBuild, "b1", "invalid active build falls back to the first build")
	expect.truthy(p.nextBuildId >= 2, "build ids are never reused")
	expect.equal(p.stats.bestHp, 0, "negative stat clamped")
	expect.equal(p.stats.dynoRuns, 0, "infinite stat rejected")
	expect.equal(p.stats.starts, 12, "valid stat kept")
	expect.equal(p.daily.lastClaimDay, -1, "bad daily day reset")
	expect.equal(p.daily.streak, 0, "negative streak clamped")
	expect.equal(next(p.challenges.progress), nil, "unknown challenge progress dropped")
	expect.truthy(p.achievements.first_start or not Progression.achievementById.first_start, "known achievement kept")
	expect.falsy(p.achievements.not_real, "unknown achievement dropped")
	expect.equal(p.settings.volumes.master, 1, "volume clamped high")
	expect.equal(p.settings.volumes.engine, 0, "volume clamped low")
	expect.equal(p.settings.volumes.exhaust, 1, "NaN volume reset")
	expect.equal(p.settings.units, "Metric", "unknown units reset")
	expect.equal(p.workshop.floor, "Concrete", "non-string workshop option reset")
	expect.equal(p.playtimeAccum, Progression.PLAYTIME_INTERVAL, "playtime accumulator clamped")
	expect.equal(p.engineBest.fake, nil, "unknown engine best dropped")
	expect.equal(p.engineBest.i4_na_20, 150, "infinite engine best rejected; derived from build results")
	expect.equal(#p.dynoHistory, 1, "malformed dyno history entries dropped")
end)

T.it("rejects non-table saves and survives every field being the wrong type", function()
	for _, raw in { nil, 5, "profile", true, {}, { builds = 5, buildOrder = "b1", stats = "x", settings = 1 } } do
		local p = Profile.sanitize(raw, NOW)
		expect.equal(p.money, Progression.START_MONEY, "money")
		expect.truthy(p.ownedEngines[Progression.STARTER_ENGINE], "starter engine")
	end
end)

T.it("sanitising is idempotent and survives a datastore round trip", function()
	local p = fresh(123456)
	local ctx = ctxFor(p)
	local ok, build = BuildOps.create(ctx, "i4_na_20", "Daily")
	expect.truthy(ok, "created")
	assembleStock(ctx, build)
	build.installed.ECU = "ecu_piggyback"
	assert(BuildOps.patchTune(ctx, build, { kind = "set", key = "idleRpm", value = 900 }))
	BuildOps.recordResult(
		ctx,
		build,
		BuildOps.summarize({
			samples = {
				{ rpm = 2000, hp = 50, torque = 180, boost = 0 },
				{ rpm = 6000, hp = 140, torque = 170, boost = 0 },
			},
			peakHp = 140,
			peakHpRpm = 6000,
			peakTorque = 180,
			peakTorqueRpm = 2000,
			maxBoost = 0,
			maxEgt = 800,
			minLambda = 0.9,
			knockSeconds = 0,
			naturallyAspirated = true,
			stockBlock = true,
			diesel = false,
		}, 1, NOW, "Street")
	)
	local once = Profile.sanitize(LocalDataStore.deepCopy(p), NOW)
	local twice = Profile.sanitize(LocalDataStore.deepCopy(once), NOW)
	local same, why = deepEqual(once, twice)
	expect.truthy(same, "sanitize(sanitize(x)) == sanitize(x): " .. tostring(why))
	local kept, why2 = deepEqual(once.builds[build.id].installed, build.installed)
	expect.truthy(kept, "installed parts survive: " .. tostring(why2))
	expect.equal(once.builds[build.id].tunes[1].idleRpm, 900, "tune survives")
	expect.equal(once.money, 123456, "money survives")
	expect.equal(once.engineBest.i4_na_20, 140, "engine best re-derived from results")
end)

T.it("migrates v1 saves (owned parts stored as an array)", function()
	local p = Profile.sanitize({ version = 1, ownedParts = { "crank_forged|i4_na_20", "turbo_small|*", 5 } }, NOW)
	expect.truthy(p.ownedParts["crank_forged|i4_na_20"], "array entry migrated")
	expect.equal(p.version, Profile.VERSION, "version bumped")
end)

T.it("the slot list is a valid assembly order for every engine", function()
	for _, engine in EngineDefinitions.list do
		local seen = {}
		for _, slot in PartSlots.list do
			for _, prereq in PartSlots.prerequisitesFor(slot, engine) do
				expect.truthy(
					seen[prereq],
					engine.id .. ": " .. slot.key .. " listed before its prerequisite " .. prereq
				)
			end
			seen[slot.key] = true
		end
	end
end)

T.it("free factory parts are always owned; others only when bought", function()
	local p = fresh()
	expect.truthy(Profile.ownsPart(p, "crank_stock", "i4_na_20"), "free part")
	expect.falsy(Profile.ownsPart(p, "crank_forged", "i4_na_20"), "unbought part")
	expect.falsy(Profile.ownsPart(p, "no_such_part", "i4_na_20"), "unknown part")
end)

--------------------------------------------------------------------------------
T.suite("Server: economy")
--------------------------------------------------------------------------------

T.it("buying an engine charges the catalog price and grants its factory parts", function()
	local p = fresh(100000)
	local ctx = ctxFor(p)
	local engine = EngineDefinitions.byId.d6_30
	local ok, why = Economy.buyEngine(ctx, "d6_30")
	expect.truthy(ok, tostring(why))
	expect.equal(p.money, 100000 - engine.price, "charged the server-side price")
	expect.truthy(p.ownedEngines.d6_30, "owned")
	for slot, partId in engine.stock do
		expect.truthy(Profile.ownsPart(p, partId, "d6_30"), "factory part owned: " .. slot)
	end
	expect.truthy(ctx.dirty.money and ctx.dirty.ownedEngines and ctx.dirty.ownedParts, "changes marked for sync")
	local again, reason = Economy.buyEngine(ctx, "d6_30")
	expect.falsy(again, "cannot buy twice")
	expect.truthy(reason:find("already"), reason)
end)

T.it("rejects unknown, unaffordable and locked engines without charging", function()
	local p = fresh(1000)
	local ctx = ctxFor(p)
	for _, bad in { "nope", 5, nil, { id = "d4_20" } } do
		local ok = Economy.buyEngine(ctx, bad)
		expect.falsy(ok, "bad id rejected")
	end
	local ok, reason = Economy.buyEngine(ctx, "d4_20")
	expect.falsy(ok, "unaffordable")
	expect.truthy(reason:find("Not enough money"), reason)
	expect.equal(p.money, 1000, "not charged")
	p.money = 1e7
	local okLocked, lockedWhy = Economy.buyEngine(ctx, "v12_shogun")
	expect.falsy(okLocked, "locked behind progression")
	expect.equal(lockedWhy, EngineDefinitions.byId.v12_shogun.unlock.text, "explains the unlock")
	p.stats.bestHp = 520
	p.stats.buildsCompleted = 5
	expect.truthy(Economy.buyEngine(ctx, "v12_shogun"), "unlocked once requirements are met")
end)

T.it("buying parts uses catalog prices and explains every rejection", function()
	local p = fresh(10000)
	local ctx = ctxFor(p)
	local engine = EngineDefinitions.byId.i4_na_20
	local price = PartCatalog.priceFor(PartCatalog.byId.crank_forged, engine)
	expect.truthy(price > 0, "forged crank has a price")
	local ok, why = Economy.buyPart(ctx, "crank_forged", "i4_na_20")
	expect.truthy(ok, tostring(why))
	expect.equal(p.money, 10000 - price, "charged catalog price")
	local again, r1 = Economy.buyPart(ctx, "crank_forged", "i4_na_20")
	expect.falsy(again, "already owned")
	expect.truthy(r1:find("already own"), r1)
	local free, r2 = Economy.buyPart(ctx, "crank_stock", "i4_na_20")
	expect.falsy(free, "free part needs no purchase")
	expect.truthy(r2:find("already own"), r2)
	local notOwned, r3 = Economy.buyPart(ctx, "crank_forged", "d4_20")
	expect.falsy(notOwned, "engine not owned")
	expect.truthy(r3:find("do not own"), r3)
	p.money = 0
	local broke, r4 = Economy.buyPart(ctx, "turbo_small", "i4_na_20")
	expect.falsy(broke, "cannot afford")
	expect.truthy(r4:find("Not enough money"), r4)
	-- A part that does not fit the engine is refused with a reason.
	local rotary = EngineDefinitions.byId.r2_13
	p.money = 1e6
	p.ownedEngines.r2_13 = true
	local refused, r5 = Economy.buyPart(ctx, "crank_forged", "r2_13")
	if not Compatibility.fitsEngine(PartCatalog.byId.crank_forged, rotary) then
		expect.falsy(refused, "incompatible part refused")
		expect.truthy(type(r5) == "string" and #r5 > 10, "reason given")
	end
end)

T.it("daily rewards follow the streak, reset after a missed day and cap at day 7", function()
	local p = fresh(0)
	local day0 = NOW - NOW % DAY + 3600
	local ctx = ctxFor(p, day0)
	expect.truthy(Economy.claimDaily(ctx), "first claim")
	expect.equal(p.money, Progression.DAILY_REWARDS[1], "day 1 reward")
	local again, why = Economy.claimDaily(ctxFor(p, day0 + 600))
	expect.falsy(again, "only once per day")
	expect.truthy(why:find("Already claimed"), why)
	for i = 2, 9 do
		local before = p.money
		expect.truthy(Economy.claimDaily(ctxFor(p, day0 + (i - 1) * DAY)), "claim day " .. i)
		expect.equal(p.daily.streak, i, "streak")
		expect.equal(p.money - before, Progression.dailyReward(i), "reward day " .. i)
	end
	expect.equal(Progression.dailyReward(9), Progression.DAILY_REWARDS[7], "capped at the day-7 reward")
	local before = p.money
	expect.truthy(Economy.claimDaily(ctxFor(p, day0 + 11 * DAY)), "claim after missing a day")
	expect.equal(p.daily.streak, 1, "streak reset")
	expect.equal(p.money - before, Progression.DAILY_REWARDS[1], "back to day 1 reward")
end)

T.it("offline earnings need 5 minutes away and are capped at 8 hours", function()
	local p = fresh(0)
	p.stats.bestHp = 300
	p.lastOnline = NOW - 120
	Economy.payOffline(ctxFor(p))
	expect.equal(p.money, 0, "nothing for 2 minutes")
	expect.equal(p.lastOnline, NOW, "last online updated")
	p.lastOnline = NOW - 3 * DAY
	local ctx = ctxFor(p)
	Economy.payOffline(ctx)
	local expected = math.floor(Progression.offlineRatePerHour(300) * 8)
	expect.equal(p.money, expected, "capped at 8 h of earnings")
	expect.truthy(hasNote(ctx, "Money"), "player is told")
	p.lastOnline = NOW + 5000 -- clock skew must not pay or crash
	local before = p.money
	Economy.payOffline(ctxFor(p))
	expect.equal(p.money, before, "future timestamp pays nothing")
end)

T.it("playtime pays every 15 minutes", function()
	local p = fresh(0)
	local ctx = ctxFor(p)
	for _ = 1, 179 do
		Economy.tickPlaytime(ctx, 5)
	end
	expect.equal(p.money, 0, "not yet")
	Economy.tickPlaytime(ctx, 5)
	expect.equal(p.money, Progression.PLAYTIME_REWARD, "paid at 15 min")
	expect.near(p.stats.playtime, 900, 1e-6, "playtime stat")
end)

T.it("daily challenges progress, complete, pay once and reset the next day", function()
	local p = fresh(0)
	local ctx = ctxFor(p)
	Economy.refreshChallenges(ctx)
	local today = Progression.dailyChallenges(p.challenges.day)
	expect.equal(#today, 3, "three challenges a day")
	-- Find a counter challenge and complete it.
	local counter
	for _, c in today do
		if c.kind == "counter" and c.event ~= "earn" then
			counter = c
			break
		end
	end
	if counter then
		local early, why = Economy.claimChallenge(ctx, counter.id)
		expect.falsy(early, "cannot claim before completing")
		expect.truthy(why:find("Complete"), why)
		Economy.progress(ctx, counter.event, counter.target)
		expect.truthy(p.challenges.completed[counter.id], "completed")
		local before = p.money
		expect.truthy(Economy.claimChallenge(ctx, counter.id), "claimed")
		expect.truthy(p.money - before >= counter.reward, "reward paid")
		local twice, why2 = Economy.claimChallenge(ctx, counter.id)
		expect.falsy(twice, "claimed once only")
		expect.truthy(why2:find("already"), why2)
	end
	local unknown = Economy.claimChallenge(ctx, "does_not_exist")
	expect.falsy(unknown, "unknown id rejected")
	-- A challenge that is not active today cannot be claimed.
	for _, c in Progression.CHALLENGE_POOL do
		local active = false
		for _, a in today do
			active = active or a.id == c.id
		end
		if not active then
			p.challenges.completed[c.id] = true
			local ok, why3 = Economy.claimChallenge(ctx, c.id)
			expect.falsy(ok, "inactive challenge rejected")
			expect.truthy(why3:find("not active"), why3)
			break
		end
	end
	Economy.refreshChallenges(ctxFor(p, NOW + DAY))
	expect.equal(next(p.challenges.completed), nil, "next day starts fresh")
end)

T.it("achievements unlock once and pay their reward", function()
	local p = fresh(0)
	local ctx = ctxFor(p)
	local a = Progression.ACHIEVEMENTS[1]
	Economy.stat(ctx, a.stat, a.target, "max")
	expect.truthy(p.achievements[a.id], "unlocked")
	expect.truthy(p.money >= a.reward, "reward paid")
	local money = p.money
	Economy.stat(ctx, a.stat, a.target + 1, "max")
	expect.equal(p.money, money, "not paid twice")
end)

T.it("dyno payouts reward improvement once and shrink for repeated results", function()
	local p = fresh(0)
	local ctx = ctxFor(p)
	local ok, build = BuildOps.create(ctx, "i4_na_20", nil)
	expect.truthy(ok, "build")
	local result =
		{ peakHp = 140, peakTorque = 180, maxBoost = 0, maxRpm = 7000, naturallyAspirated = true, stockBlock = true }
	local first = Economy.dynoPayout(ctx, build, result)
	expect.equal(first, Progression.dynoReward(140, 140, 0), "first run includes the improvement bonus")
	BuildOps.recordResult(ctx, build, { peakHp = 140, curve = {} })
	local second = Economy.dynoPayout(ctx, build, result)
	expect.equal(second, Progression.dynoReward(140, 0, 1), "identical repeat pays less")
	BuildOps.recordResult(ctx, build, { peakHp = 140, curve = {} })
	-- A duplicated (or brand-new) build of the same engine type cannot re-earn
	-- the improvement bonus or reset the repeat penalty.
	local okDup, copy = BuildOps.duplicate(ctx, build.id)
	expect.truthy(okDup, "duplicated")
	expect.equal(copy.bestResult, nil, "results are not copied")
	local third = Economy.dynoPayout(ctx, copy, result)
	expect.equal(third, Progression.dynoReward(140, 0, 2), "no fresh bonus on a duplicate")
	local okNew, newBuild = BuildOps.create(ctx, "i4_na_20", "Another")
	expect.truthy(okNew, "new build")
	local fourth = Economy.dynoPayout(ctx, newBuild, result)
	expect.equal(fourth, Progression.dynoReward(140, 0, 3), "no fresh bonus on a new build either")
	-- Repeats expire after the window.
	local later = ctxFor(p, NOW + Progression.DYNO_REPEAT_WINDOW + 60)
	local fifth = Economy.dynoPayout(later, newBuild, result)
	expect.equal(fifth, Progression.dynoReward(140, 0, 0), "full base pay after the repeat window")
	expect.truthy(#p.dynoHistory <= Progression.DYNO_HISTORY, "history is bounded")
	-- Real improvement still pays the bonus on the difference.
	local better = table.clone(result)
	better.peakHp = 150
	local sixth = Economy.dynoPayout(later, newBuild, better)
	expect.equal(sixth, Progression.dynoReward(150, 10, 0), "bonus on the 10 hp gained")
	expect.equal(p.engineBest.i4_na_20, 150, "engine best tracked")
	expect.equal(p.stats.bestHp, 150, "best hp stat")
	expect.equal(p.stats.bestHpNA, 150, "NA board stat")
	expect.equal(p.stats.dynoRuns, 6, "dyno run count")
end)

T.it("hp milestones pay once when first crossed", function()
	local p = fresh(0)
	local ctx = ctxFor(p)
	local _, build = BuildOps.create(ctx, "i4_na_20", nil)
	local before = p.money
	local reward = Economy.dynoPayout(ctx, build, { peakHp = 160, peakTorque = 200, maxBoost = 0 })
	local milestones = Progression.milestoneReward(100) + Progression.milestoneReward(150)
	expect.truthy(p.money - before >= reward + milestones, "milestones 100 and 150 paid")
	local before2 = p.money
	local reward2 = Economy.dynoPayout(ctx, build, { peakHp = 170, peakTorque = 200, maxBoost = 0 })
	local achievementsPaid = 0
	expect.truthy(p.money - before2 >= reward2, "run paid")
	expect.truthy(
		p.money - before2 - reward2 - achievementsPaid < Progression.milestoneReward(100),
		"no repeat milestone"
	)
end)

--------------------------------------------------------------------------------
T.suite("Server: builds")
--------------------------------------------------------------------------------

T.it("creates, renames, duplicates, selects and deletes builds with limits", function()
	local p = fresh()
	local ctx = ctxFor(p)
	local okBad, reason = BuildOps.create(ctx, "d4_20", nil)
	expect.falsy(okBad, "engine must be owned")
	expect.truthy(reason:find("Buy"), reason)
	local ok, a = BuildOps.create(ctx, "i4_na_20", nil)
	expect.truthy(ok, "first build")
	local _, b = BuildOps.create(ctx, "i4_na_20", nil)
	expect.truthy(a.name ~= b.name, "default names are unique")
	expect.equal(p.activeBuild, b.id, "new build becomes active")
	expect.falsy(BuildOps.create(ctx, "i4_na_20", ""), "empty name rejected")
	expect.falsy(BuildOps.create(ctx, "i4_na_20", string.rep("n", 40)), "long name rejected")
	expect.falsy(BuildOps.rename(ctx, a.id, "<b>bold</b>"), "markup rejected")
	expect.truthy(BuildOps.rename(ctx, a.id, "  Track Car  "), "rename")
	expect.equal(a.name, "Track Car", "trimmed")
	expect.falsy(BuildOps.rename(ctx, "b999", "x"), "unknown build")
	a.installed.Crankshaft = "crank_stock"
	a.wear = 12
	a.results = { { peakHp = 100 } }
	local okDup, copy = BuildOps.duplicate(ctx, a.id)
	expect.truthy(okDup, "duplicate")
	expect.equal(copy.installed.Crankshaft, "crank_stock", "parts copied")
	expect.equal(copy.wear, 12, "condition copied")
	expect.equal(#copy.results, 0, "results not copied")
	copy.installed.Crankshaft = nil
	expect.equal(a.installed.Crankshaft, "crank_stock", "copy is independent")
	expect.truthy(BuildOps.select(ctx, a.id), "select")
	expect.equal(p.activeBuild, a.id, "selected")
	expect.truthy(BuildOps.delete(ctx, a.id), "delete active")
	expect.truthy(p.activeBuild ~= a.id and p.builds[p.activeBuild] ~= nil, "active moved to a remaining build")
	expect.falsy(table.find(p.buildOrder, a.id), "removed from order")
	while #p.buildOrder < Progression.MAX_BUILDS do
		assert(BuildOps.create(ctx, "i4_na_20", nil))
	end
	local full, why = BuildOps.create(ctx, "i4_na_20", nil)
	expect.falsy(full, "build limit")
	expect.truthy(why:find(tostring(Progression.MAX_BUILDS)), why)
	expect.falsy(BuildOps.duplicate(ctx, b.id), "duplicate respects the limit")
	local ids = {}
	for _, id in p.buildOrder do
		expect.falsy(ids[id], "ids are unique")
		ids[id] = true
	end
end)

T.it("assembles a stock engine in a valid order and counts the completed build", function()
	local p = fresh()
	local ctx = ctxFor(p)
	local _, build = BuildOps.create(ctx, "i4_na_20", nil)
	local engine = EngineDefinitions.byId.i4_na_20
	expect.falsy(Compatibility.canStart(engine, build.installed), "bare block cannot start")
	assembleStock(ctx, build)
	expect.truthy(Compatibility.canStart(engine, build.installed), "assembled engine can start")
	expect.truthy(build.completedOnce, "completion recorded")
	expect.equal(p.stats.buildsCompleted, 1, "stat")
	expect.truthy(p.stats.partsInstalled >= 15, "parts counted")
	expect.truthy(hasNote(ctx, "Build"), "player told the build is ready")
	expect.equal(#BuildOps.stockOrder(ctx, build, build.installed), 0, "nothing left to assemble")
end)

T.it("plans installs with ownership, auto-buy, order and swap checks", function()
	local p = fresh(50000)
	local ctx = ctxFor(p)
	local _, build = BuildOps.create(ctx, "i4_na_20", nil)
	local view = table.clone(build.installed)
	local function plan(slot, partId, autoBuy)
		return BuildOps.planInstall(ctx, build, view, slot, partId, autoBuy == true)
	end
	local okWrongSlot, r1 = plan("Crankshaft", "pistons_stock")
	expect.falsy(okWrongSlot, "wrong slot")
	expect.truthy(r1:find("does not belong"), r1)
	expect.falsy(plan("NotASlot", "crank_stock"), "unknown slot")
	local okOrder, r2 = plan("Pistons", "pistons_stock")
	expect.falsy(okOrder, "out of order")
	expect.truthy(r2:find("first"), r2)
	local okUnowned, r3 = plan("Crankshaft", "crank_forged")
	expect.falsy(okUnowned, "not owned")
	expect.truthy(r3:find("do not own"), r3)
	local money = p.money
	local okBuy, buyPlan = plan("Crankshaft", "crank_forged", true)
	expect.truthy(okBuy, tostring(buyPlan))
	expect.truthy(p.money < money, "auto-buy charged")
	expect.equal(buyPlan.duration, Progression.installTime("Crankshaft", false), "normal install time")
	BuildOps.project(view, buyPlan)
	expect.truthy(BuildOps.applyPlan(ctx, buyPlan), "applied")
	view = table.clone(build.installed)
	local okSame, r4 = plan("Crankshaft", "crank_forged")
	expect.falsy(okSame, "already installed")
	expect.truthy(r4:find("already installed"), r4)
	-- Swapping a part others depend on must be refused with the blockers named.
	local okB, bearings = plan("MainBearings", "bearings_stock")
	expect.truthy(okB, tostring(bearings))
	BuildOps.applyPlan(ctx, bearings)
	view = table.clone(build.installed)
	local okSwap, r5 = plan("Crankshaft", "crank_stock")
	expect.falsy(okSwap, "swap blocked by dependents")
	expect.truthy(r5:find("first remove"), r5)
	-- Remove the dependent, then the swap works and includes removal time.
	local okR, removePlan = BuildOps.planRemove(ctx, build, view, "MainBearings")
	expect.truthy(okR, tostring(removePlan))
	expect.truthy(BuildOps.applyPlan(ctx, removePlan), "removed")
	view = table.clone(build.installed)
	local okSwap2, swap = plan("Crankshaft", "crank_stock")
	expect.truthy(okSwap2, tostring(swap))
	expect.equal(swap.replacing, "crank_forged", "records the replaced part")
	expect.near(
		swap.duration,
		Progression.installTime("Crankshaft", false) + Progression.installTime("Crankshaft", false, true),
		1e-9,
		"swap takes removal plus install time"
	)
	p.settings.fastInstall = true
	local _, fastPlan = plan("Crankshaft", "crank_stock")
	expect.truthy(fastPlan.duration < swap.duration, "fast install is quicker")
	expect.truthy(fastPlan.duration > 0, "but never instantaneous")
end)

T.it("re-validates jobs when they complete", function()
	local p = fresh(50000)
	local ctx = ctxFor(p)
	local _, build = BuildOps.create(ctx, "i4_na_20", nil)
	local ok, plan = BuildOps.planInstall(ctx, build, build.installed, "Crankshaft", "crank_forged", true)
	expect.truthy(ok, tostring(plan))
	-- Ownership lost before the job finished (e.g. a tampered state).
	p.ownedParts["crank_forged|i4_na_20"] = nil
	local applied, why = BuildOps.applyPlan(ctx, plan)
	expect.falsy(applied, "ownership re-checked")
	expect.truthy(why:find("no longer own"), why)
	expect.equal(build.installed.Crankshaft, nil, "nothing installed")
	p.ownedParts["crank_forged|i4_na_20"] = true
	BuildOps.delete(ctx, build.id)
	local gone, why2 = BuildOps.applyPlan(ctx, plan)
	expect.falsy(gone, "deleted build")
	expect.truthy(why2:find("no longer exists"), why2)
	-- A plan made before a prerequisite was removed is refused.
	local _, b2 = BuildOps.create(ctx, "i4_na_20", nil)
	assembleStock(ctx, b2)
	local okP, pistonPlan = BuildOps.planInstall(ctx, b2, b2.installed, "Lubrication", "oil_stock", false)
	expect.falsy(okP, "already installed: " .. tostring(pistonPlan))
	local stalePlan = {
		action = "Install",
		buildId = b2.id,
		slot = "Crankshaft",
		partId = "crank_forged",
		duration = 1,
		replacing = "crank_stock",
	}
	local okStale, why3 = BuildOps.applyPlan(ctx, stalePlan)
	expect.falsy(okStale, "swap with dependents installed is refused at completion")
	expect.truthy(type(why3) == "string", "reason")
end)

T.it("tears down to the bare block in a valid order and never removes the block", function()
	local p = fresh()
	local ctx = ctxFor(p)
	local _, build = BuildOps.create(ctx, "v6_tt_35", nil) -- not owned
	expect.equal(build, "Buy this engine first.", "ownership checked")
	p.money = 1e6
	assert(Economy.buyEngine(ctx, "v6_tt_35"))
	local _, b = BuildOps.create(ctx, "v6_tt_35", nil)
	assembleStock(ctx, b)
	expect.truthy(Compatibility.canStart(EngineDefinitions.byId.v6_tt_35, b.installed), "turbo V6 assembled")
	local view = table.clone(b.installed)
	for _, slot in BuildOps.teardownOrder(b, view) do
		local ok, plan = BuildOps.planRemove(ctx, b, view, slot)
		expect.truthy(ok, slot .. ": " .. tostring(plan))
		BuildOps.project(view, plan)
		expect.truthy(BuildOps.applyPlan(ctx, plan), "removed " .. slot)
	end
	local count = 0
	for _ in b.installed do
		count += 1
	end
	expect.equal(count, 1, "only the block remains")
	expect.truthy(b.installed.Block, "block kept")
	local okBlock, why = BuildOps.planRemove(ctx, b, b.installed, "Block")
	expect.falsy(okBlock, "block cannot be removed")
	expect.truthy(why:find("foundation"), why)
end)

T.it("installing a new part restores that component's health", function()
	local p = fresh(1e6)
	local ctx = ctxFor(p)
	local _, b = BuildOps.create(ctx, "i4_na_20", nil)
	assembleStock(ctx, b)
	b.health.Pistons = 20
	-- Strip down to the pistons (dependents first), then fit forged ones.
	local view = table.clone(b.installed)
	local order = BuildOps.teardownOrder(b, view)
	local stopAt = table.find(order, "Pistons")
	for i = 1, stopAt do
		local ok, plan = BuildOps.planRemove(ctx, b, view, order[i])
		expect.truthy(ok, order[i] .. ": " .. tostring(plan))
		BuildOps.project(view, plan)
		BuildOps.applyPlan(ctx, plan)
	end
	local ok, plan = BuildOps.planInstall(ctx, b, b.installed, "Pistons", "pistons_forged", true)
	expect.truthy(ok, tostring(plan))
	BuildOps.applyPlan(ctx, plan)
	expect.equal(b.health.Pistons, 100, "new pistons are healthy")
end)

T.it("tune slots: patch with tier gating, select, rename and copy", function()
	local p = fresh(1e6)
	local ctx = ctxFor(p)
	local _, b = BuildOps.create(ctx, "i4_na_20", nil)
	assembleStock(ctx, b)
	expect.equal(BuildOps.ecuTier(b), 0, "stock ECU")
	local okLocked = BuildOps.patchTune(ctx, b, { kind = "set", key = "timingOffset", value = 2 })
	expect.falsy(okLocked, "stock ECU cannot change timing")
	b.installed.ECU = "ecu_standalone"
	expect.equal(BuildOps.ecuTier(b), 2, "standalone ECU")
	local ok, why = BuildOps.patchTune(ctx, b, { kind = "set", key = "timingOffset", value = 2 })
	expect.truthy(ok, tostring(why))
	expect.equal(b.tunes[1].timingOffset, 2, "applied to the active slot")
	expect.equal(p.stats.tuneEdits, 1, "tune edit counted")
	expect.falsy(BuildOps.patchTune(ctx, b, { kind = "set", key = "timingOffset", value = 0 / 0 }), "NaN rejected")
	expect.falsy(BuildOps.selectTune(ctx, b, 0), "slot 0")
	expect.falsy(BuildOps.selectTune(ctx, b, 1.5), "fractional slot")
	expect.falsy(BuildOps.selectTune(ctx, b, "2"), "string slot")
	expect.truthy(BuildOps.selectTune(ctx, b, 2), "select 2")
	expect.equal(b.tunes[2].timingOffset, Ecu.defaultTune("i4_na_20").timingOffset, "other slots untouched")
	expect.truthy(BuildOps.copyTune(ctx, b, 1, 2), "copy 1 -> 2")
	expect.equal(b.tunes[2].timingOffset, 2, "copied")
	b.tunes[2].timingOffset = 1
	expect.equal(b.tunes[1].timingOffset, 2, "copy is independent")
	expect.falsy(BuildOps.copyTune(ctx, b, 2, 2), "same slot")
	expect.truthy(BuildOps.renameTune(ctx, b, 3, "Dyno Day"), "rename tune")
	expect.equal(b.tuneNames[3], "Dyno Day", "renamed")
	expect.falsy(BuildOps.renameTune(ctx, b, 4, "x"), "bad slot")
end)

T.it("repairs and rebuilds are priced from the damage and charged", function()
	local p = fresh(1e6)
	local ctx = ctxFor(p)
	local _, b = BuildOps.create(ctx, "i4_na_20", nil)
	assembleStock(ctx, b)
	local okNothing, why = BuildOps.repair(ctx, b)
	expect.falsy(okNothing, "nothing to repair")
	expect.truthy(why:find("Nothing"), why)
	b.health.Pistons = 50
	local partial = BuildOps.repairQuote(b)
	b.health.Pistons = 0
	local destroyed, breakdown = BuildOps.repairQuote(b)
	expect.truthy(partial > 0 and destroyed > partial, "destroyed part costs more than a damaged one")
	expect.truthy(breakdown.Pistons == destroyed, "breakdown names the component")
	b.health.Block = 90
	local total = BuildOps.repairQuote(b)
	p.money = total - 1
	local okBroke = BuildOps.repair(ctx, b)
	expect.falsy(okBroke, "cannot afford")
	expect.equal(b.health.Pistons, 0, "unchanged")
	p.money = total + 10
	expect.truthy(BuildOps.repair(ctx, b), "repaired")
	expect.equal(p.money, 10, "charged the quote")
	local healthy, why2 = deepEqual(b.health, Damage.newHealth())
	expect.truthy(healthy, "all components restored: " .. tostring(why2))
	expect.equal(p.stats.repairs, 1, "repair stat")
	p.money = 1e6
	local okWear = BuildOps.rebuild(ctx, b)
	expect.falsy(okWear, "no wear, no rebuild")
	b.wear = 40
	local cost = Progression.rebuildCost(EngineDefinitions.byId.i4_na_20, b.installed, 40)
	expect.truthy(BuildOps.rebuild(ctx, b), "rebuilt")
	expect.equal(b.wear, 0, "wear removed")
	expect.equal(p.money, 1e6 - cost, "charged")
end)

T.it("paint is validated and charged only for real changes", function()
	local p = fresh(1000)
	local ctx = ctxFor(p)
	local _, b = BuildOps.create(ctx, "i4_na_20", nil)
	local color = Progression.PAINT_COLORS[2].id
	expect.falsy(BuildOps.paint(ctx, b.id, "Roof", color, "Gloss"), "unknown zone")
	expect.falsy(BuildOps.paint(ctx, b.id, "Block", "hotpink", "Gloss"), "unknown colour")
	expect.falsy(BuildOps.paint(ctx, b.id, "Block", color, "Glitter"), "unknown finish")
	expect.equal(p.money, 1000, "nothing charged for invalid requests")
	expect.truthy(BuildOps.paint(ctx, b.id, "Block", color, "Satin"), "painted")
	expect.equal(p.money, 1000 - Progression.PAINT_PRICE, "charged")
	expect.truthy(BuildOps.paint(ctx, b.id, "Block", color, "Satin"), "same paint")
	expect.equal(p.money, 1000 - Progression.PAINT_PRICE, "same paint is free")
	p.money = 0
	expect.falsy(BuildOps.paint(ctx, b.id, "Head", color, "Gloss"), "cannot afford")
end)

T.it("bay looks are validated, bought once and switched back for free", function()
	for _, key in Progression.WORKSHOP_KEYS do
		local options = Progression.WORKSHOP[key]
		expect.truthy(#options >= 4, key .. " has choices")
		expect.equal(options[1].price, 0, key .. " default is free")
		local seen = {}
		for _, option in options do
			expect.falsy(seen[option.id], key .. " ids unique")
			seen[option.id] = true
			expect.truthy(#option.rgb == 3, option.id .. " colour")
			expect.truthy(Enum.Material[option.material] ~= nil, option.id .. " material exists")
		end
	end
	local p = fresh(10000)
	local ctx = ctxFor(p)
	expect.equal(p.workshop.floor, Progression.WORKSHOP.floor[1].id, "default floor")
	expect.falsy(Economy.setWorkshop(ctx, "roof", "Concrete"), "unknown key")
	expect.falsy(Economy.setWorkshop(ctx, "floor", "Lava"), "unknown option")
	expect.falsy(Economy.setWorkshop(ctx, "floor", 5), "non-string option")
	expect.equal(p.money, 10000, "nothing charged for invalid requests")

	local epoxy = Progression.workshopOption("floor", "Epoxy")
	expect.truthy(Economy.setWorkshop(ctx, "floor", "Epoxy"), "bought")
	expect.equal(p.money, 10000 - epoxy.price, "charged once")
	expect.equal(p.workshop.floor, "Epoxy", "applied")
	expect.truthy(p.workshop.owned["floor:Epoxy"], "owned")
	expect.truthy(ctx.dirty.workshop and ctx.dirty.money, "synced to the client")
	expect.truthy(Economy.setWorkshop(ctx, "floor", "Concrete"), "back to the free default")
	expect.truthy(Economy.setWorkshop(ctx, "floor", "Epoxy"), "back to the bought option")
	expect.equal(p.money, 10000 - epoxy.price, "switching back is free")
	expect.equal(Progression.workshopPrice(p.workshop, "floor", "Epoxy"), 0, "owned option is free")

	p.money = 100
	expect.falsy(Economy.setWorkshop(ctx, "lighting", "Showroom"), "cannot afford")
	expect.equal(p.workshop.lighting, "Warm", "unchanged when refused")
	expect.falsy(p.workshop.owned["lighting:Showroom"], "not owned when refused")
end)

T.it("bay looks in saves are sanitised against the option lists", function()
	local p = Profile.sanitize({
		workshop = {
			floor = "Lava",
			walls = "RaceBlue",
			lighting = 12,
			owned = { ["floor:Lava"] = true, ["walls:Graphite"] = true, ["x"] = true, ["lighting:Amber"] = "yes" },
		},
	}, NOW)
	expect.equal(p.workshop.floor, "Concrete", "unknown floor reset")
	expect.equal(p.workshop.walls, "RaceBlue", "known wall kept")
	expect.equal(p.workshop.lighting, "Warm", "non-string lighting reset")
	expect.truthy(p.workshop.owned["walls:Graphite"], "valid ownership kept")
	expect.truthy(p.workshop.owned["walls:RaceBlue"], "an equipped paid option is owned")
	expect.falsy(p.workshop.owned["floor:Lava"], "unknown ownership dropped")
	expect.falsy(p.workshop.owned["x"], "malformed key dropped")
	expect.falsy(p.workshop.owned["lighting:Amber"], "non-true value dropped")
end)

T.it("applies a bay look to the bay's floor, back wall and light", function()
	local WorkshopBuilder = req(Harness.find(F.game, "ServerScriptService/Server/World/WorkshopBuilder"))
	local root, bays = WorkshopBuilder.build()
	expect.equal(#bays, 8, "eight bays")
	local bay = bays[2]
	local floor = bay:FindFirstChild("BayFloor")
	local wall = bay:FindFirstChild("BayBackdrop")
	local fixture = bay:FindFirstChild("LightFixture")
	expect.truthy(floor and wall and fixture, "bay parts exist")
	expect.equal(floor.Material, Enum.Material.Concrete, "default floor applied at build")
	local applied = WorkshopBuilder.applyBayLook(bay, { floor = "DiamondPlate", walls = "RaceBlue", lighting = "Cool" })
	expect.equal(applied.floor.id, "DiamondPlate", "floor option")
	expect.equal(floor.Material, Enum.Material.DiamondPlate, "floor material")
	local blue = Progression.workshopOption("walls", "RaceBlue").rgb
	expect.near(wall.Color.R * 255, blue[1], 1, "wall colour")
	expect.near(wall.Color.B * 255, blue[3], 1, "wall colour (blue)")
	local light = fixture:FindFirstChildOfClass("SpotLight")
	expect.truthy(light, "spot light")
	local cool = Progression.workshopOption("lighting", "Cool")
	expect.near(light.Brightness, cool.brightness, 1e-6, "light brightness")
	expect.near(light.Color.B * 255, cool.rgb[3], 1, "light colour")
	-- Unknown ids fall back to the defaults (an open bay or a stale save).
	WorkshopBuilder.applyBayLook(bay, { floor = "Lava" })
	expect.equal(floor.Material, Enum.Material.Concrete, "fallback floor")
	expect.equal(wall.Material, Enum.Material.Brick, "fallback wall")
	root:Destroy()
end)

T.it("records real dyno results compactly, keeps the best and caps history", function()
	local p = fresh()
	local ctx = ctxFor(p)
	local _, b = BuildOps.create(ctx, "i4_na_20", nil)
	assembleStock(ctx, b)
	local sim = F.sim("i4_na_20")
	F.warmStart(sim)
	local result = F.dyno(sim)
	expect.truthy(result.valid, "valid pull")
	expect.truthy(result.maxRpm > 6000, "max rpm recorded")
	local summary = BuildOps.summarize(result, 1, NOW, "Street")
	expect.truthy(#summary.curve >= 20 and #summary.curve <= 64, "compact curve: " .. #summary.curve)
	expect.equal(
		summary.curve[#summary.curve][1],
		math.floor(result.samples[#result.samples].rpm + 0.5),
		"ends at the last sample"
	)
	local clean = Profile.sanitizeResult(LocalDataStore.deepCopy(summary))
	expect.truthy(clean, "summary passes sanitising")
	expect.equal(#clean.curve, #summary.curve, "curve kept")
	expect.near(clean.peakHp, result.peakHp, 1e-9, "peak kept")
	for i = 1, Progression.MAX_RESULTS_PER_BUILD + 3 do
		local s = table.clone(summary)
		s.peakHp = 100 + i
		BuildOps.recordResult(ctx, b, s)
	end
	expect.equal(#b.results, Progression.MAX_RESULTS_PER_BUILD, "history capped")
	expect.equal(b.bestResult.peakHp, 100 + Progression.MAX_RESULTS_PER_BUILD + 3, "best kept")
	expect.equal(b.results[1].peakHp, b.bestResult.peakHp, "newest first")
	expect.truthy(b.lastRunTune ~= nil and b.lastRunTune ~= b.tunes[1], "previous tune snapshot stored for comparison")
end)

--------------------------------------------------------------------------------
T.suite("Server: persistence")
--------------------------------------------------------------------------------

local function newStore(ds: any, jobId: string, clock: { t: number }): any
	return Store.new(ds, {
		jobId = jobId,
		now = function()
			return clock.t
		end,
		wait = function(seconds: number)
			clock.t += seconds
		end,
	})
end

T.it("loads new players, locks the profile and saves", function()
	local ds = LocalDataStore.new()
	local clock = { t = NOW }
	local a = newStore(ds, "server-a", clock)
	local ok, data = a:load("u_1")
	expect.truthy(ok, "loaded")
	expect.equal(data, nil, "new player has no data")
	expect.equal(ds._data.u_1.lock.jobId, "server-a", "locked by this server")
	local profile = fresh(777)
	expect.truthy(a:save("u_1", profile, false), "saved")
	local ok2, data2 = a:load("u_1")
	expect.truthy(ok2, "same server can reload")
	expect.equal(data2.money, 777, "data kept")
end)

T.it("a second server cannot load a locked profile until it is released", function()
	local ds = LocalDataStore.new()
	local clock = { t = NOW }
	local a = newStore(ds, "server-a", clock)
	local b = newStore(ds, "server-b", clock)
	assert(a:load("u_2"))
	a:save("u_2", fresh(1), false)
	local ok, reason = b:load("u_2")
	expect.falsy(ok, "locked")
	expect.equal(reason, "locked", "reason")
	expect.truthy(clock.t > NOW, "it waited between attempts")
	expect.equal(ds._data.u_2.lock.jobId, "server-a", "lock untouched")
	-- The old server releases on leave; the new one then loads it.
	expect.truthy(a:save("u_2", fresh(42), true), "release save")
	expect.equal(ds._data.u_2.lock, nil, "lock cleared")
	local ok2, data = b:load("u_2")
	expect.truthy(ok2, "loads after release")
	expect.equal(data.money, 42, "latest data")
end)

T.it("steals abandoned locks and refuses saves from a server that lost its lock", function()
	local ds = LocalDataStore.new()
	local clock = { t = NOW }
	local a = newStore(ds, "server-a", clock)
	local b = newStore(ds, "server-b", clock)
	assert(a:load("u_3"))
	a:save("u_3", fresh(5), false)
	clock.t += Store.LOCK_TIMEOUT + 1 -- server A crashed without releasing
	local ok, data = b:load("u_3")
	expect.truthy(ok, "stale lock taken over")
	expect.equal(data.money, 5, "data")
	b:save("u_3", fresh(99), false)
	local saved, why = a:save("u_3", fresh(1), false)
	expect.falsy(saved, "stale server cannot overwrite")
	expect.truthy(why:find("Another server"), why)
	expect.equal(ds._data.u_3.data.money, 99, "newer data preserved")
end)

T.it("retries through datastore outages and reports persistent failure", function()
	local ds = LocalDataStore.new()
	local clock = { t = NOW }
	local a = newStore(ds, "server-a", clock)
	ds.failNext = Store.MAX_RETRIES - 1
	local ok = a:load("u_4")
	expect.truthy(ok, "recovered after transient errors")
	ds.failNext = Store.MAX_RETRIES
	local saved, why = a:save("u_4", fresh(), false)
	expect.falsy(saved, "gives up after the retry budget")
	expect.truthy(why:find("502"), why)
	ds.failNext = 0
	expect.truthy(a:save("u_4", fresh(), true), "works again once the service recovers")
end)

T.it("a saved and reloaded profile sanitises to the same state", function()
	local ds = LocalDataStore.new()
	local clock = { t = NOW }
	local a = newStore(ds, "server-a", clock)
	local p = fresh(4321)
	local ctx = ctxFor(p)
	local _, b = BuildOps.create(ctx, "i4_na_20", "Persisted")
	assembleStock(ctx, b)
	b.health.Pistons = 64.5
	b.wear = 3.25
	assert(a:load("u_5"))
	assert(a:save("u_5", p, true))
	local ok, data = a:load("u_5")
	expect.truthy(ok, "reloaded")
	local reloaded = Profile.sanitize(data, NOW)
	local same, why = deepEqual(Profile.sanitize(LocalDataStore.deepCopy(p), NOW), reloaded)
	expect.truthy(same, "identical after the round trip: " .. tostring(why))
	expect.equal(reloaded.builds[b.id].health.Pistons, 64.5, "condition persisted")
end)

--------------------------------------------------------------------------------
T.suite("Server: rate limiting")
--------------------------------------------------------------------------------

T.it("allows a burst, then refills at the configured rate per key", function()
	local t = 0
	local limiter = RateLimiter.new(10, 5, function()
		return t
	end)
	for i = 1, 5 do
		expect.truthy(limiter:allow("a"), "burst " .. i)
	end
	expect.falsy(limiter:allow("a"), "burst exhausted")
	expect.truthy(limiter:allow("b"), "keys are independent")
	t += 0.1
	expect.truthy(limiter:allow("a"), "one token refilled after 0.1 s")
	expect.falsy(limiter:allow("a"), "and only one")
	t += 100
	for _ = 1, 5 do
		expect.truthy(limiter:allow("a"), "refilled to the burst size")
	end
	expect.falsy(limiter:allow("a"), "never above the burst size")
	t += 1
	expect.falsy(limiter:allow("a", 6), "cost above the burst is never allowed")
	expect.truthy(limiter:allow("a", 5), "weighted cost")
	limiter:forget("a")
	expect.truthy(limiter:allow("a"), "forgotten keys start fresh")
end)

T.it("every engine's factory parts can be assembled from a fresh purchase", function()
	for _, engine in EngineDefinitions.list do
		local p = fresh(1e7)
		p.stats.bestHp = 1000
		p.stats.buildsCompleted = 10
		local ctx = ctxFor(p)
		if engine.id ~= Progression.STARTER_ENGINE then
			local ok, why = Economy.buyEngine(ctx, engine.id)
			expect.truthy(ok, engine.id .. ": " .. tostring(why))
		end
		local ok, b = BuildOps.create(ctx, engine.id, nil)
		expect.truthy(ok, engine.id .. ": " .. tostring(b))
		assembleStock(ctx, b)
		local canStart, blockers = Compatibility.canStart(engine, b.installed)
		expect.truthy(canStart, engine.id .. " assembles: " .. table.concat(blockers or {}, "; "))
		for _, slot in PartSlots.list do
			if engine.stock[slot.key] then
				expect.equal(b.installed[slot.key], engine.stock[slot.key], engine.id .. " " .. slot.key)
			end
		end
	end
end)
