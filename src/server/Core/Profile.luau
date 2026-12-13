--!strict
-- Player profile schema: defaults, migration and sanitising.
--
-- Stored data is never trusted blindly: every load passes through
-- `sanitize`, which repairs types and ranges, drops unknown ids and re-derives
-- anything that can be derived. A corrupted or tampered save therefore loads
-- as a valid (if partially reset) profile instead of breaking the server.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")
local EngineDefinitions = require(Shared.Data.EngineDefinitions)
local PartCatalog = require(Shared.Data.PartCatalog)
local PartSlots = require(Shared.Data.PartSlots)
local Progression = require(Shared.Data.Progression)
local Ecu = require(Shared.Engine.Ecu)
local Damage = require(Shared.Engine.Damage)
local Validate = require(Shared.Util.Validate)
local MathUtil = require(Shared.Util.MathUtil)

local Profile = {}

Profile.VERSION = 2

Profile.STAT_KEYS = {
	"starts",
	"dynoRuns",
	"bestHp",
	"bestHpNA",
	"bestHpStock",
	"bestTorqueDiesel",
	"buildsCompleted",
	"partsInstalled",
	"enginesOwned",
	"failures",
	"repairs",
	"tuneEdits",
	"maxBoost",
	"maxDynoRpm",
	"playtime",
	"moneyEarned",
}

Profile.VOLUME_KEYS = { "master", "engine", "exhaust", "turbo", "mechanical", "ui" }

local finite = Validate.finite

local function num(v: any, default: number, lo: number, hi: number): number
	if finite(v) then
		return MathUtil.clamp(v, lo, hi)
	end
	return default
end

local function int(v: any, default: number, lo: number, hi: number): number
	return math.floor(num(v, default, lo, hi))
end

local function str(v: any, default: string, maxLength: number): string
	if type(v) == "string" and #v > 0 and #v <= maxLength and not v:find("%c") then
		return v
	end
	return default
end

function Profile.defaultSettings(): { [string]: any }
	local volumes = {}
	for _, key in Profile.VOLUME_KEYS do
		volumes[key] = if key == "master" then 0.8 else 1
	end
	return {
		fastInstall = false,
		units = "Metric",
		volumes = volumes,
		showHints = true,
		reducedMotion = false,
	}
end

function Profile.new(now: number): { [string]: any }
	local stats = {}
	for _, key in Profile.STAT_KEYS do
		stats[key] = 0
	end
	return {
		version = Profile.VERSION,
		money = Progression.START_MONEY,
		ownedEngines = {},
		ownedParts = {},
		builds = {},
		buildOrder = {},
		activeBuild = nil,
		nextBuildId = 1,
		stats = stats,
		daily = { lastClaimDay = -1, streak = 0 },
		challenges = { day = -1, progress = {}, completed = {}, claimed = {} },
		achievements = {},
		-- Best dyno result per engine type (survives build deletion/duplication)
		-- and recent paid runs; both feed the dyno payout so duplicating a
		-- build cannot farm the improvement bonus.
		engineBest = {},
		dynoHistory = {},
		playtimeAccum = 0,
		lastOnline = now,
		created = now,
		settings = Profile.defaultSettings(),
		workshop = Progression.defaultWorkshop(),
	}
end

--------------------------------------------------------------------------------
-- Builds
--------------------------------------------------------------------------------

function Profile.newBuild(id: string, engineId: string, name: string, now: number): { [string]: any }
	local engine = EngineDefinitions.byId[engineId]
	local tunes = {}
	for i = 1, Progression.TUNE_SLOTS do
		tunes[i] = Ecu.defaultTune(engineId)
	end
	return {
		id = id,
		name = name,
		engineId = engineId,
		installed = { Block = engine.stock.Block },
		tunes = tunes,
		tuneNames = table.clone(Progression.DEFAULT_TUNE_NAMES),
		activeTune = 1,
		lastRunTune = nil,
		health = Damage.newHealth(),
		wear = 0,
		paint = {},
		private = false,
		bestResult = nil,
		results = {},
		completedOnce = false,
		created = now,
		updated = now,
	}
end

local RESULT_FIELDS = {
	"peakHp",
	"peakHpRpm",
	"peakTorque",
	"peakTorqueRpm",
	"maxBoost",
	"maxEgt",
	"minLambda",
	"knockSeconds",
	"time",
	"tuneSlot",
	"reward",
}

-- A stored dyno result summary (curve downsampled for the comparison graph).
function Profile.sanitizeResult(r: any): { [string]: any }?
	if type(r) ~= "table" then
		return nil
	end
	local out: { [string]: any } = {}
	for _, key in RESULT_FIELDS do
		out[key] = num(r[key], 0, -1e6, 1e10)
	end
	if out.peakHp <= 0 or out.peakHp > 20000 then
		return nil
	end
	out.naturallyAspirated = r.naturallyAspirated == true
	out.stockBlock = r.stockBlock == true
	out.diesel = r.diesel == true
	out.label = str(r.label, "Run", 40)
	local curve = {}
	if type(r.curve) == "table" then
		for i = 1, math.min(#r.curve, 64) do
			local p = r.curve[i]
			if type(p) == "table" and finite(p[1]) and finite(p[2]) and finite(p[3]) then
				table.insert(curve, {
					MathUtil.clamp(p[1], 0, 20000),
					MathUtil.clamp(p[2], -1000, 20000),
					MathUtil.clamp(p[3], -2000, 20000),
					if finite(p[4]) then MathUtil.clamp(p[4], -100, 1000) else 0,
				})
			end
		end
	end
	out.curve = curve
	return out
end

function Profile.sanitizeBuild(raw: any, id: string, now: number): { [string]: any }?
	if type(raw) ~= "table" then
		return nil
	end
	local engineId = raw.engineId
	local engine = if type(engineId) == "string" then EngineDefinitions.byId[engineId] else nil
	if not engine then
		return nil
	end
	local build = Profile.newBuild(id, engineId, str(raw.name, engine.name, 32), now)
	-- Installed parts: only known parts in their own slot.
	local installed = {}
	if type(raw.installed) == "table" then
		for _, slot in PartSlots.list do
			local partId = raw.installed[slot.key]
			local part = if type(partId) == "string" then PartCatalog.byId[partId] else nil
			if part and part.slot == slot.key then
				installed[slot.key] = partId
			end
		end
	end
	if not installed.Block then
		installed.Block = engine.stock.Block
	end
	build.installed = installed
	if type(raw.tunes) == "table" then
		for i = 1, Progression.TUNE_SLOTS do
			build.tunes[i] = Ecu.sanitize(engineId, raw.tunes[i])
		end
	end
	if type(raw.tuneNames) == "table" then
		for i = 1, Progression.TUNE_SLOTS do
			local ok, name = Validate.displayName(raw.tuneNames[i])
			if ok then
				build.tuneNames[i] = name
			end
		end
	end
	build.activeTune = int(raw.activeTune, 1, 1, Progression.TUNE_SLOTS)
	build.lastRunTune = if type(raw.lastRunTune) == "table" then Ecu.sanitize(engineId, raw.lastRunTune) else nil
	build.health = Damage.sanitizeHealth(raw.health)
	build.wear = num(raw.wear, 0, 0, 100)
	build.private = raw.private == true
	build.completedOnce = raw.completedOnce == true
	build.created = num(raw.created, now, 0, 1e11)
	build.updated = num(raw.updated, now, 0, 1e11)
	local paint = {}
	if type(raw.paint) == "table" then
		for _, zone in Progression.PAINT_ZONES do
			local entry = raw.paint[zone]
			if
				type(entry) == "table"
				and Progression.paintById[entry.color]
				and table.find(Progression.PAINT_FINISHES, entry.finish)
			then
				paint[zone] = { color = entry.color, finish = entry.finish }
			end
		end
	end
	build.paint = paint
	build.bestResult = Profile.sanitizeResult(raw.bestResult)
	local results = {}
	if type(raw.results) == "table" then
		for i = 1, math.min(#raw.results, Progression.MAX_RESULTS_PER_BUILD) do
			local r = Profile.sanitizeResult(raw.results[i])
			if r then
				table.insert(results, r)
			end
		end
	end
	build.results = results
	-- The best result is never worse than one still in the history.
	for _, r in results do
		if not build.bestResult or r.peakHp > build.bestResult.peakHp then
			build.bestResult = r
		end
	end
	return build
end

--------------------------------------------------------------------------------
-- Whole profile
--------------------------------------------------------------------------------

-- Upgrades older save layouts in place. Returns the profile.
function Profile.migrate(raw: { [string]: any }): { [string]: any }
	local version = if finite(raw.version) then raw.version else 1
	if version < 2 then
		-- v1 stored owned parts as an array of keys.
		if type(raw.ownedParts) == "table" and #raw.ownedParts > 0 then
			local map = {}
			for _, key in raw.ownedParts do
				if type(key) == "string" then
					map[key] = true
				end
			end
			raw.ownedParts = map
		end
		version = 2
	end
	raw.version = version
	return raw
end

function Profile.sanitize(raw: any, now: number): { [string]: any }
	local out = Profile.new(now)
	if type(raw) ~= "table" then
		-- New player (or unreadable data): defaults, plus the starter engine below.
		raw = { version = Profile.VERSION }
	end
	raw = Profile.migrate(raw)
	out.money = num(raw.money, Progression.START_MONEY, 0, Progression.MAX_MONEY)
	if type(raw.ownedEngines) == "table" then
		for id, owned in raw.ownedEngines do
			if owned == true and type(id) == "string" and EngineDefinitions.byId[id] then
				out.ownedEngines[id] = true
			end
		end
	end
	if type(raw.ownedParts) == "table" then
		for key, owned in raw.ownedParts do
			if owned == true and type(key) == "string" and #key <= 64 then
				local partId, scope = key:match("^([%w_]+)|([%w_%*]+)$")
				if
					partId
					and scope
					and PartCatalog.byId[partId]
					and (scope == "*" or EngineDefinitions.byId[scope])
				then
					out.ownedParts[key] = true
				end
			end
		end
	end
	-- Builds, keyed by id, ordered by buildOrder.
	local order = {}
	if type(raw.builds) == "table" and type(raw.buildOrder) == "table" then
		for _, id in raw.buildOrder do
			if type(id) == "string" and #id <= 16 and not out.builds[id] and #order < Progression.MAX_BUILDS then
				local build = Profile.sanitizeBuild(raw.builds[id], id, now)
				if build then
					out.builds[id] = build
					table.insert(order, id)
				end
			end
		end
	end
	out.buildOrder = order
	if type(raw.activeBuild) == "string" and out.builds[raw.activeBuild] then
		out.activeBuild = raw.activeBuild
	else
		out.activeBuild = order[1]
	end
	out.nextBuildId = int(raw.nextBuildId, #order + 1, 1, 1e9)
	-- Never reuse an id that is still present.
	for _, id in order do
		local n = tonumber(id:match("^b(%d+)$"))
		if n and n >= out.nextBuildId then
			out.nextBuildId = n + 1
		end
	end
	if type(raw.stats) == "table" then
		for _, key in Profile.STAT_KEYS do
			out.stats[key] = num(raw.stats[key], 0, 0, 1e12)
		end
	end
	local owned = 0
	for _ in out.ownedEngines do
		owned += 1
	end
	out.stats.enginesOwned = owned
	if type(raw.daily) == "table" then
		out.daily.lastClaimDay = int(raw.daily.lastClaimDay, -1, -1, 1e7)
		out.daily.streak = int(raw.daily.streak, 0, 0, 1e6)
	end
	if type(raw.challenges) == "table" then
		local c = raw.challenges
		out.challenges.day = int(c.day, -1, -1, 1e7)
		for _, key in { "progress", "completed", "claimed" } do
			if type(c[key]) == "table" then
				for id, value in c[key] do
					if type(id) == "string" and Progression.challengeById[id] then
						if key == "progress" then
							out.challenges.progress[id] = num(value, 0, 0, 1e12)
						elseif value == true then
							out.challenges[key][id] = true
						end
					end
				end
			end
		end
	end
	if type(raw.achievements) == "table" then
		for id, value in raw.achievements do
			if value == true and type(id) == "string" and Progression.achievementById[id] then
				out.achievements[id] = true
			end
		end
	end
	if type(raw.engineBest) == "table" then
		for id, hp in raw.engineBest do
			if type(id) == "string" and EngineDefinitions.byId[id] and finite(hp) and hp > 0 then
				out.engineBest[id] = math.min(hp, 20000)
			end
		end
	end
	-- Results stored on builds also count (older saves had no engineBest).
	for _, id in order do
		local build = out.builds[id]
		if build.bestResult then
			out.engineBest[build.engineId] = math.max(out.engineBest[build.engineId] or 0, build.bestResult.peakHp)
		end
	end
	if type(raw.dynoHistory) == "table" then
		for i = 1, math.min(#raw.dynoHistory, Progression.DYNO_HISTORY) do
			local entry = raw.dynoHistory[i]
			if
				type(entry) == "table"
				and type(entry.engineId) == "string"
				and EngineDefinitions.byId[entry.engineId]
				and finite(entry.hp)
				and finite(entry.time)
			then
				table.insert(out.dynoHistory, {
					engineId = entry.engineId,
					hp = MathUtil.clamp(entry.hp, 0, 20000),
					time = MathUtil.clamp(entry.time, 0, 1e11),
				})
			end
		end
	end
	out.playtimeAccum = num(raw.playtimeAccum, 0, 0, Progression.PLAYTIME_INTERVAL)
	out.lastOnline = num(raw.lastOnline, now, 0, 1e11)
	out.created = num(raw.created, now, 0, 1e11)
	if type(raw.settings) == "table" then
		local s = raw.settings
		out.settings.fastInstall = s.fastInstall == true
		out.settings.units = if s.units == "Imperial" then "Imperial" else "Metric"
		out.settings.showHints = s.showHints ~= false
		out.settings.reducedMotion = s.reducedMotion == true
		if type(s.volumes) == "table" then
			for _, key in Profile.VOLUME_KEYS do
				out.settings.volumes[key] = num(s.volumes[key], out.settings.volumes[key], 0, 1)
			end
		end
	end
	if type(raw.workshop) == "table" then
		-- Only known options survive; ownership keys are "key:id".
		for _, key in Progression.WORKSHOP_KEYS do
			if Progression.workshopOption(key, raw.workshop[key]) then
				out.workshop[key] = raw.workshop[key]
			end
		end
		if type(raw.workshop.owned) == "table" then
			for ownedKey, value in raw.workshop.owned do
				if value == true and type(ownedKey) == "string" then
					local key, id = string.match(ownedKey, "^(%a+):(%w+)$")
					if Progression.workshopOption(key, id) then
						out.workshop.owned[ownedKey] = true
					end
				end
			end
		end
		-- An equipped paid option is owned.
		for _, key in Progression.WORKSHOP_KEYS do
			local option = Progression.workshopOption(key, out.workshop[key])
			if option and option.price > 0 then
				out.workshop.owned[key .. ":" .. option.id] = true
			end
		end
	end
	-- Everyone owns the free starter engine.
	if not out.ownedEngines[Progression.STARTER_ENGINE] then
		out.ownedEngines[Progression.STARTER_ENGINE] = true
		out.stats.enginesOwned += 1
	end
	return out
end

-- True when a part can be used on a given engine by this profile: free parts
-- are always available, the rest must have been bought.
function Profile.ownsPart(profile: { [string]: any }, partId: string, engineId: string): boolean
	local part = PartCatalog.byId[partId]
	if not part then
		return false
	end
	local engine = EngineDefinitions.byId[engineId]
	if PartCatalog.priceFor(part, engine) <= 0 then
		return true
	end
	return profile.ownedParts[PartCatalog.ownershipKey(part, engineId)] == true
end

return Profile
