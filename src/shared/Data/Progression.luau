--!strict
-- Economy and progression rules. Shared so the UI can display exactly what
-- the server enforces; only the server ever applies them.

local Shared = script.Parent.Parent
local Rng = require(Shared.Util.Rng)
local MathUtil = require(Shared.Util.MathUtil)
local PartCatalog = require(script.Parent.PartCatalog)

local Progression = {}

Progression.START_MONEY = 20000
Progression.MAX_MONEY = 1e12
Progression.MAX_BUILDS = 8
Progression.MAX_RESULTS_PER_BUILD = 6
Progression.STARTER_ENGINE = "i4_na_20"
Progression.TUNE_SLOTS = 3
Progression.DEFAULT_TUNE_NAMES = { "Street", "Track", "Custom" }

-- Installation time (seconds) per slot before fast-install scaling.
Progression.INSTALL_TIME = {
	Block = 3.2,
	Crankshaft = 3.0,
	MainBearings = 2.6,
	ConnectingRods = 3.0,
	Pistons = 3.0,
	CylinderHead = 3.4,
	HeadGasket = 1.8,
	Camshaft = 2.6,
	Valvetrain = 2.6,
	Timing = 2.8,
	Lubrication = 2.2,
	IntakeManifold = 2.6,
	AirIntake = 1.6,
	FuelSystem = 2.4,
	Ignition = 2.0,
	ECU = 1.6,
	Cooling = 2.4,
	ExhaustManifold = 2.6,
	Turbo = 3.0,
	Intercooler = 2.4,
	Wastegate = 1.8,
	BlowOff = 1.4,
	ExhaustPiping = 2.4,
	Muffler = 1.8,
}
Progression.FAST_INSTALL_FACTOR = 0.35
Progression.REMOVE_FACTOR = 0.55

function Progression.installTime(slotKey: string, fast: boolean, removing: boolean?): number
	local base = Progression.INSTALL_TIME[slotKey] or 2
	if removing then
		base *= Progression.REMOVE_FACTOR
	end
	if fast then
		base *= Progression.FAST_INSTALL_FACTOR
	end
	return base
end

-- Daily login streak rewards (day 7 repeats).
Progression.DAILY_REWARDS = { 500, 750, 1000, 1500, 2000, 3000, 5000 }

function Progression.dailyReward(streak: number): number
	local index = math.clamp(streak, 1, #Progression.DAILY_REWARDS)
	return Progression.DAILY_REWARDS[index]
end

-- UTC day number used for daily resets.
function Progression.dayNumber(unixTime: number): number
	return math.floor(unixTime / 86400)
end

-- Daily reward state for a profile at `now` (server time): whether today's
-- reward can be claimed, the streak it would continue and its amount.
function Progression.dailyStatus(profile: any, now: number): { [string]: any }
	local today = Progression.dayNumber(now)
	local last = profile.daily.lastClaimDay
	local canClaim = last ~= today
	local streak = if last == today - 1
		then profile.daily.streak + 1
		elseif last == today then profile.daily.streak
		else 1
	return {
		canClaim = canClaim,
		nextStreak = streak,
		reward = Progression.dailyReward(streak),
		secondsUntilReset = (today + 1) * 86400 - now,
	}
end

-- Whether a profile may buy an engine: (unlocked, reason).
function Progression.engineUnlocked(profile: any, engine: any): (boolean, string?)
	local unlock = engine.unlock
	if not unlock then
		return true, nil
	end
	local stats = profile.stats or {}
	if unlock.minBestHp and (stats.bestHp or 0) < unlock.minBestHp then
		return false, unlock.text
	end
	if unlock.minBuildsCompleted and (stats.buildsCompleted or 0) < unlock.minBuildsCompleted then
		return false, unlock.text
	end
	return true, nil
end

Progression.PLAYTIME_INTERVAL = 15 * 60
Progression.PLAYTIME_REWARD = 600

-- Offline earnings: the workshop keeps renting dyno time while you are away.
Progression.OFFLINE_CAP_SECONDS = 8 * 3600
Progression.OFFLINE_MIN_SECONDS = 5 * 60

function Progression.offlineRatePerHour(bestHp: number): number
	return math.floor(MathUtil.clamp(60 + bestHp * 0.8, 60, 900))
end

function Progression.offlineEarnings(bestHp: number, secondsAway: number): number
	if secondsAway < Progression.OFFLINE_MIN_SECONDS then
		return 0
	end
	local seconds = math.min(secondsAway, Progression.OFFLINE_CAP_SECONDS)
	return math.floor(Progression.offlineRatePerHour(bestHp) * seconds / 3600)
end

-- Dyno run payout. Repeating an identical result pays less; beating your
-- own best pays a bonus on the improvement.
Progression.DYNO_COOLDOWN = 20
-- Paid runs remembered per profile; a run within 1 % of one of these on the
-- same engine type inside REPEAT_WINDOW counts as a repeat.
Progression.DYNO_HISTORY = 24
Progression.DYNO_REPEAT_WINDOW = 6 * 3600

function Progression.dynoReward(hp: number, improvement: number, repeats: number): number
	local base = 120 + 2.2 * math.max(hp, 0) ^ 0.9
	local repeatFactor = if repeats <= 0 then 1 else math.max(0.25, 1 - 0.25 * repeats)
	local bonus = math.max(0, improvement) * 15
	return math.floor(base * repeatFactor + bonus)
end

Progression.HP_MILESTONES = { 100, 150, 200, 250, 300, 400, 500, 600, 750, 1000, 1250, 1500, 2000 }

function Progression.milestoneReward(hp: number): number
	return hp * 6
end

-- Repair pricing: parts proportional to damage plus labour. A destroyed
-- component (0 health) is replaced outright at full part price.
Progression.REPAIR_LABOUR = 90
Progression.REPAIR_PART_FRACTION = 0.45
Progression.REPAIR_BASE_PART = 400 -- value used for free factory parts

local function roundMoney(x: number): number
	return math.floor(x / 10 + 0.5) * 10
end

-- Returns the total repair cost and a per-component breakdown.
function Progression.repairCost(
	engine: any,
	installed: { [string]: string },
	health: { [string]: number }
): (number, { [string]: number })
	local total = 0
	local breakdown = {}
	for key, value in health do
		if value < 100 then
			local partId = installed[key]
			local part = if partId then PartCatalog.byId[partId] else nil
			local partValue = math.max(
				Progression.REPAIR_BASE_PART * (engine.partPriceMultiplier or 1),
				if part then PartCatalog.priceFor(part, engine) else 0
			)
			local damage = (100 - value) / 100
			local cost = if value <= 0
				then partValue + Progression.REPAIR_LABOUR
				else Progression.REPAIR_LABOUR + partValue * Progression.REPAIR_PART_FRACTION * damage
			breakdown[key] = roundMoney(cost)
			total += breakdown[key]
		end
	end
	return total, breakdown
end

-- Rebuild (resets wear): labour plus a share of the build's value.
function Progression.rebuildCost(engine: any, installed: { [string]: string }, wear: number): number
	if wear < 1 then
		return 0
	end
	local value = 0
	for _, partId in installed do
		local part = PartCatalog.byId[partId]
		if part then
			value += PartCatalog.priceFor(part, engine)
		end
	end
	return roundMoney((300 + 0.02 * (engine.price or 0) + 0.05 * value) * wear / 100 + 200)
end

--------------------------------------------------------------------------------
-- Achievements
--------------------------------------------------------------------------------
-- kind: stat threshold checks evaluated by the server after relevant events.
local ACHIEVEMENTS: { Achievement } = {
	{
		id = "first_start",
		name = "It Lives!",
		description = "Start an engine for the first time.",
		reward = 500,
		stat = "starts",
		target = 1,
	},
	{
		id = "first_dyno",
		name = "Strapped Down",
		description = "Complete your first dyno run.",
		reward = 750,
		stat = "dynoRuns",
		target = 1,
	},
	{
		id = "dyno_25",
		name = "Dyno Regular",
		description = "Complete 25 dyno runs.",
		reward = 4000,
		stat = "dynoRuns",
		target = 25,
	},
	{
		id = "hp_150",
		name = "Getting Somewhere",
		description = "Record 150 hp.",
		reward = 1000,
		stat = "bestHp",
		target = 150,
	},
	{
		id = "hp_300",
		name = "Serious Power",
		description = "Record 300 hp.",
		reward = 3000,
		stat = "bestHp",
		target = 300,
	},
	{
		id = "hp_500",
		name = "Five Hundred",
		description = "Record 500 hp.",
		reward = 7500,
		stat = "bestHp",
		target = 500,
	},
	{
		id = "hp_1000",
		name = "Four Digits",
		description = "Record 1,000 hp.",
		reward = 25000,
		stat = "bestHp",
		target = 1000,
	},
	{
		id = "na_300",
		name = "No Replacement",
		description = "Record 300 hp naturally aspirated.",
		reward = 6000,
		stat = "bestHpNA",
		target = 300,
	},
	{
		id = "stock_400",
		name = "Stock Block Hero",
		description = "Record 400 hp on a factory block.",
		reward = 8000,
		stat = "bestHpStock",
		target = 400,
	},
	{
		id = "diesel_1000nm",
		name = "Torque Monster",
		description = "Record 1,000 Nm from a diesel.",
		reward = 6000,
		stat = "bestTorqueDiesel",
		target = 1000,
	},
	{
		id = "builds_5",
		name = "Engine Builder",
		description = "Complete 5 engine builds.",
		reward = 5000,
		stat = "buildsCompleted",
		target = 5,
	},
	{
		id = "parts_100",
		name = "Wrench Turner",
		description = "Install 100 parts.",
		reward = 3000,
		stat = "partsInstalled",
		target = 100,
	},
	{
		id = "engines_5",
		name = "Collector",
		description = "Own 5 different engines.",
		reward = 5000,
		stat = "enginesOwned",
		target = 5,
	},
	{
		id = "engines_17",
		name = "The Full Collection",
		description = "Own all 17 engines.",
		reward = 50000,
		stat = "enginesOwned",
		target = 17,
	},
	{
		id = "first_failure",
		name = "Expensive Lesson",
		description = "Break an engine.",
		reward = 250,
		stat = "failures",
		target = 1,
	},
	{
		id = "repairs_10",
		name = "Mechanic",
		description = "Repair engines 10 times.",
		reward = 2500,
		stat = "repairs",
		target = 10,
	},
	{
		id = "tuner",
		name = "Tuner",
		description = "Save 20 ECU changes.",
		reward = 2000,
		stat = "tuneEdits",
		target = 20,
	},
	{
		id = "boost_150",
		name = "Pressure Cooker",
		description = "See 150 kPa of boost on the dyno.",
		reward = 3500,
		stat = "maxBoost",
		target = 150,
	},
	{
		id = "rpm_9000",
		name = "Screamer",
		description = "Pull to 9,000 RPM on the dyno.",
		reward = 3500,
		stat = "maxDynoRpm",
		target = 9000,
	},
	{
		id = "playtime_2h",
		name = "Shop Rat",
		description = "Spend two hours in the workshop.",
		reward = 4000,
		stat = "playtime",
		target = 7200,
	},
}

Progression.ACHIEVEMENTS = ACHIEVEMENTS

Progression.achievementById = {} :: { [string]: any }
for _, a in Progression.ACHIEVEMENTS do
	Progression.achievementById[a.id] = a
end

--------------------------------------------------------------------------------
-- Daily challenges (three per UTC day, chosen deterministically)
--------------------------------------------------------------------------------
-- kind: "counter" progress increments, or "dyno" checks on a valid result.
export type Challenge = {
	id: string,
	text: string,
	kind: string, -- "counter" | "dyno"
	event: string?,
	stat: string?,
	filter: string?,
	target: number,
	reward: number,
}

export type Achievement = {
	id: string,
	name: string,
	description: string,
	reward: number,
	stat: string,
	target: number,
}

local CHALLENGE_POOL: { Challenge } = {
	{ id = "runs_3", text = "Complete 3 dyno runs", kind = "counter", event = "dynoRun", target = 3, reward = 1500 },
	{ id = "runs_6", text = "Complete 6 dyno runs", kind = "counter", event = "dynoRun", target = 6, reward = 3000 },
	{ id = "install_10", text = "Install 10 parts", kind = "counter", event = "install", target = 10, reward = 1500 },
	{ id = "install_25", text = "Install 25 parts", kind = "counter", event = "install", target = 25, reward = 3000 },
	{ id = "tune_5", text = "Save 5 ECU changes", kind = "counter", event = "tune", target = 5, reward = 1200 },
	{ id = "start_5", text = "Start an engine 5 times", kind = "counter", event = "start", target = 5, reward = 800 },
	{ id = "earn_5k", text = "Earn $5,000", kind = "counter", event = "earn", target = 5000, reward = 2000 },
	{
		id = "na_200",
		text = "Make 200 hp naturally aspirated",
		kind = "dyno",
		filter = "NA",
		stat = "hp",
		target = 200,
		reward = 2500,
	},
	{ id = "hp_300", text = "Make 300 hp with any build", kind = "dyno", stat = "hp", target = 300, reward = 3000 },
	{
		id = "diesel_500nm",
		text = "Make 500 Nm with a diesel",
		kind = "dyno",
		filter = "Diesel",
		stat = "torque",
		target = 500,
		reward = 2500,
	},
	{
		id = "stock_250",
		text = "Make 250 hp on a factory block",
		kind = "dyno",
		filter = "Stock",
		stat = "hp",
		target = 250,
		reward = 3000,
	},
	{
		id = "boost_100",
		text = "See 100 kPa of boost on the dyno",
		kind = "dyno",
		stat = "boost",
		target = 100,
		reward = 2500,
	},
	{
		id = "rpm_8000",
		text = "Pull past 8,000 RPM on the dyno",
		kind = "dyno",
		stat = "rpm",
		target = 8000,
		reward = 2500,
	},
}

Progression.CHALLENGE_POOL = CHALLENGE_POOL

Progression.challengeById = {} :: { [string]: any }
for _, c in Progression.CHALLENGE_POOL do
	Progression.challengeById[c.id] = c
end

function Progression.dailyChallenges(day: number): { Challenge }
	local rng = Rng.new(day * 7919 + 17)
	local pool = table.clone(CHALLENGE_POOL)
	rng:shuffle(pool)
	local picked: { Challenge } = {}
	local usedEvents = {}
	for _, challenge in pool do
		local key = challenge.event or ((challenge.stat or "") .. (challenge.filter or ""))
		if not usedEvents[key] then
			usedEvents[key] = true
			table.insert(picked, challenge)
			if #picked == 3 then
				break
			end
		end
	end
	return picked
end

--------------------------------------------------------------------------------
-- Paint & finishes (customisation)
--------------------------------------------------------------------------------
Progression.PAINT_ZONES = { "Block", "Head", "ValveCover", "Intake", "Turbo" }
Progression.PAINT_COLORS = {
	{ id = "Natural", name = "Natural Metal", rgb = { 165, 168, 172 } },
	{ id = "Cast", name = "Cast Iron", rgb = { 82, 84, 88 } },
	{ id = "Black", name = "Gloss Black", rgb = { 22, 22, 24 } },
	{ id = "Graphite", name = "Graphite", rgb = { 58, 60, 64 } },
	{ id = "Silver", name = "Silver", rgb = { 196, 198, 202 } },
	{ id = "White", name = "White", rgb = { 232, 232, 230 } },
	{ id = "Red", name = "Racing Red", rgb = { 196, 30, 36 } },
	{ id = "Orange", name = "Orange", rgb = { 232, 112, 24 } },
	{ id = "Yellow", name = "Yellow", rgb = { 236, 196, 28 } },
	{ id = "Green", name = "Racing Green", rgb = { 24, 92, 54 } },
	{ id = "Teal", name = "Teal", rgb = { 20, 140, 150 } },
	{ id = "Blue", name = "Blue", rgb = { 30, 84, 196 } },
	{ id = "Purple", name = "Purple", rgb = { 104, 48, 168 } },
	{ id = "Gold", name = "Gold", rgb = { 200, 160, 64 } },
	{ id = "Bronze", name = "Bronze", rgb = { 148, 98, 52 } },
	{ id = "Carbon", name = "Carbon", rgb = { 34, 36, 40 } },
}
Progression.PAINT_FINISHES = { "Gloss", "Satin", "Matte", "Metallic", "Crinkle" }
Progression.PAINT_PRICE = 250

Progression.paintById = {} :: { [string]: any }
for _, c in Progression.PAINT_COLORS do
	Progression.paintById[c.id] = c
end

function Progression.paintColor(id: string): Color3
	local entry = Progression.paintById[id] or Progression.paintById.Natural
	return Color3.fromRGB(entry.rgb[1], entry.rgb[2], entry.rgb[3])
end

--------------------------------------------------------------------------------
-- Bay look (workshop customisation). Each option is bought once and can then
-- be switched back to for free; the first option of each list is free. The
-- server applies the look to the player's bay (floor, back wall, light).
--------------------------------------------------------------------------------
export type WorkshopOption = {
	id: string,
	name: string,
	price: number,
	material: string, -- Enum.Material item name (floor / wall)
	rgb: { number },
	reflectance: number?,
	brightness: number?, -- lighting only
}

Progression.WORKSHOP_KEYS = { "floor", "walls", "lighting" }
Progression.WORKSHOP_LABELS = { floor = "Bay floor", walls = "Back wall", lighting = "Lighting" }
Progression.WORKSHOP = {
	floor = {
		{
			id = "Concrete",
			name = "Sealed concrete",
			price = 0,
			material = "Concrete",
			rgb = { 70, 74, 80 },
			reflectance = 0.04,
		},
		{
			id = "Epoxy",
			name = "Grey epoxy",
			price = 1500,
			material = "SmoothPlastic",
			rgb = { 92, 98, 106 },
			reflectance = 0.12,
		},
		{
			id = "RedEpoxy",
			name = "Red epoxy",
			price = 2500,
			material = "SmoothPlastic",
			rgb = { 128, 30, 34 },
			reflectance = 0.12,
		},
		{
			id = "DiamondPlate",
			name = "Diamond plate",
			price = 4000,
			material = "DiamondPlate",
			rgb = { 150, 154, 160 },
			reflectance = 0.08,
		},
		{
			id = "RubberMat",
			name = "Rubber matting",
			price = 2000,
			material = "Rubber",
			rgb = { 32, 34, 36 },
			reflectance = 0,
		},
		{
			id = "Planks",
			name = "Wood planks",
			price = 3000,
			material = "WoodPlanks",
			rgb = { 120, 86, 56 },
			reflectance = 0,
		},
	} :: { WorkshopOption },
	walls = {
		{ id = "Brick", name = "Red brick", price = 0, material = "Brick", rgb = { 150, 92, 72 } },
		{ id = "Block", name = "Painted block", price = 1500, material = "Concrete", rgb = { 214, 214, 206 } },
		{
			id = "Steel",
			name = "Weathered steel",
			price = 2500,
			material = "CorrodedMetal",
			rgb = { 128, 118, 108 },
		},
		{ id = "Tiles", name = "White tiles", price = 2000, material = "CeramicTiles", rgb = { 226, 228, 226 } },
		{ id = "RaceBlue", name = "Race blue panels", price = 3000, material = "SmoothPlastic", rgb = { 26, 64, 150 } },
		{ id = "Graphite", name = "Graphite panels", price = 3000, material = "Metal", rgb = { 46, 48, 54 } },
	} :: { WorkshopOption },
	lighting = {
		{ id = "Warm", name = "Warm white", price = 0, material = "Neon", rgb = { 255, 244, 222 }, brightness = 2.4 },
		{
			id = "Daylight",
			name = "Daylight",
			price = 1000,
			material = "Neon",
			rgb = { 236, 244, 255 },
			brightness = 2.6,
		},
		{ id = "Cool", name = "Cool blue", price = 1500, material = "Neon", rgb = { 196, 218, 255 }, brightness = 2.4 },
		{ id = "Amber", name = "Amber", price = 1500, material = "Neon", rgb = { 255, 186, 112 }, brightness = 2.2 },
		{
			id = "Showroom",
			name = "Showroom",
			price = 5000,
			material = "Neon",
			rgb = { 255, 255, 255 },
			brightness = 3.4,
		},
	} :: { WorkshopOption },
}

Progression.workshopById = {} :: { [string]: { [string]: WorkshopOption } }
for key, options in Progression.WORKSHOP :: { [string]: { WorkshopOption } } do
	local byId: { [string]: WorkshopOption } = {}
	for _, option in options do
		byId[option.id] = option
	end
	Progression.workshopById[key] = byId
end

-- The option for key/id, or nil when either is unknown.
function Progression.workshopOption(key: any, id: any): WorkshopOption?
	if type(key) ~= "string" or type(id) ~= "string" then
		return nil
	end
	local byId = Progression.workshopById[key]
	return byId and byId[id]
end

-- The default (free) look.
function Progression.defaultWorkshop(): { [string]: any }
	return {
		floor = Progression.WORKSHOP.floor[1].id,
		walls = Progression.WORKSHOP.walls[1].id,
		lighting = Progression.WORKSHOP.lighting[1].id,
		owned = {},
	}
end

-- Whether switching to the option costs money (free options and options
-- bought before cost nothing). Returns the price to pay.
function Progression.workshopPrice(workshop: any, key: string, id: string): number
	local option = Progression.workshopOption(key, id)
	if not option or option.price <= 0 then
		return 0
	end
	local owned = type(workshop) == "table" and workshop.owned
	if type(owned) == "table" and owned[key .. ":" .. id] then
		return 0
	end
	return option.price
end

return Progression
