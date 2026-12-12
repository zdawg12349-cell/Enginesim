--!strict
-- Build operations on a profile: create / rename / duplicate / delete, part
-- installation planning and application, tuning, paint, repairs and dyno
-- result bookkeeping. Pure logic over a request context (see Economy).
-- Installation timing (the animated jobs) is handled by BuildService; this
-- module decides what is legal and what it costs.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")
local EngineDefinitions = require(Shared.Data.EngineDefinitions)
local PartCatalog = require(Shared.Data.PartCatalog)
local PartSlots = require(Shared.Data.PartSlots)
local Progression = require(Shared.Data.Progression)
local Compatibility = require(Shared.Engine.Compatibility)
local Ecu = require(Shared.Engine.Ecu)
local Damage = require(Shared.Engine.Damage)
local Validate = require(Shared.Util.Validate)
local Format = require(Shared.Util.Format)
local Profile = require(script.Parent.Profile)
local Economy = require(script.Parent.Economy)

local BuildOps = {}

local function note(ctx: any, kind: string, text: string)
	table.insert(ctx.notes, { kind = kind, text = text })
end

local function markBuild(ctx: any, build: any)
	build.updated = ctx.now
	ctx.dirty.builds = ctx.dirty.builds or {}
	ctx.dirty.builds[build.id] = true
end
BuildOps.markBuild = markBuild

function BuildOps.get(ctx: any, buildId: any): any?
	if type(buildId) ~= "string" then
		return nil
	end
	return ctx.profile.builds[buildId]
end

function BuildOps.active(ctx: any): any?
	local id = ctx.profile.activeBuild
	return if id then ctx.profile.builds[id] else nil
end

function BuildOps.ecuTier(build: any): number
	local ecu = build.installed.ECU and PartCatalog.byId[build.installed.ECU]
	return if ecu then ecu.mods.tier or 0 else 0
end

function BuildOps.activeTune(build: any): any
	return build.tunes[build.activeTune]
end

--------------------------------------------------------------------------------
-- Build management
--------------------------------------------------------------------------------

local function uniqueName(profile: any, base: string): string
	local taken = {}
	for _, build in profile.builds do
		taken[build.name] = true
	end
	if not taken[base] then
		return base
	end
	for i = 2, 99 do
		local candidate = string.format("%s #%d", base, i)
		if #candidate <= 32 and not taken[candidate] then
			return candidate
		end
	end
	return base
end

-- Creates a new build (bare block on the stand). Returns ok, buildOrReason.
function BuildOps.create(ctx: any, engineId: any, name: any): (boolean, any)
	local profile = ctx.profile
	local engine = if type(engineId) == "string" then EngineDefinitions.byId[engineId] else nil
	if not engine then
		return false, "Unknown engine."
	end
	if not profile.ownedEngines[engine.id] then
		return false, "Buy this engine first."
	end
	if #profile.buildOrder >= Progression.MAX_BUILDS then
		return false, string.format("You can keep up to %d builds. Delete one first.", Progression.MAX_BUILDS)
	end
	local finalName
	if name ~= nil then
		local ok, cleaned = Validate.displayName(name)
		if not ok then
			return false, "Build names must be 1-32 characters."
		end
		finalName = cleaned
	else
		finalName = uniqueName(profile, engine.name)
	end
	local id = "b" .. profile.nextBuildId
	profile.nextBuildId += 1
	local build = Profile.newBuild(id, engine.id, finalName, ctx.now)
	profile.builds[id] = build
	table.insert(profile.buildOrder, id)
	profile.activeBuild = id
	ctx.dirty.buildOrder = true
	ctx.dirty.activeBuild = true
	markBuild(ctx, build)
	return true, build
end

function BuildOps.rename(ctx: any, buildId: any, name: any): (boolean, string?)
	local build = BuildOps.get(ctx, buildId)
	if not build then
		return false, "Unknown build."
	end
	local ok, cleaned = Validate.displayName(name)
	if not ok then
		return false, "Build names must be 1-32 characters without special characters."
	end
	build.name = cleaned
	markBuild(ctx, build)
	return true, nil
end

-- Copies a build (parts, tunes, paint, condition). Results are not copied.
function BuildOps.duplicate(ctx: any, buildId: any): (boolean, any)
	local source = BuildOps.get(ctx, buildId)
	if not source then
		return false, "Unknown build."
	end
	local ok, result = BuildOps.create(ctx, source.engineId, nil)
	if not ok then
		return false, result
	end
	local copy = result
	copy.name = uniqueName(ctx.profile, source.name)
	copy.installed = table.clone(source.installed)
	for i = 1, Progression.TUNE_SLOTS do
		copy.tunes[i] = Ecu.copy(source.tunes[i])
	end
	copy.tuneNames = table.clone(source.tuneNames)
	copy.activeTune = source.activeTune
	copy.health = table.clone(source.health)
	copy.wear = source.wear
	copy.paint = table.clone(source.paint)
	copy.completedOnce = source.completedOnce
	markBuild(ctx, copy)
	return true, copy
end

function BuildOps.delete(ctx: any, buildId: any): (boolean, string?)
	local profile = ctx.profile
	local build = BuildOps.get(ctx, buildId)
	if not build then
		return false, "Unknown build."
	end
	profile.builds[build.id] = nil
	local index = table.find(profile.buildOrder, build.id)
	if index then
		table.remove(profile.buildOrder, index)
	end
	if profile.activeBuild == build.id then
		profile.activeBuild = profile.buildOrder[1]
		ctx.dirty.activeBuild = true
	end
	ctx.dirty.buildOrder = true
	ctx.dirty.builds = ctx.dirty.builds or {}
	ctx.dirty.builds[build.id] = true
	return true, nil
end

function BuildOps.select(ctx: any, buildId: any): (boolean, string?)
	local build = BuildOps.get(ctx, buildId)
	if not build then
		return false, "Unknown build."
	end
	ctx.profile.activeBuild = build.id
	ctx.dirty.activeBuild = true
	return true, nil
end

function BuildOps.setPrivate(ctx: any, buildId: any, private: any): (boolean, string?)
	local build = BuildOps.get(ctx, buildId)
	if not build or type(private) ~= "boolean" then
		return false, "Invalid request."
	end
	build.private = private
	markBuild(ctx, build)
	return true, nil
end

function BuildOps.paint(ctx: any, buildId: any, zone: any, color: any, finish: any): (boolean, string?)
	local build = BuildOps.get(ctx, buildId)
	if not build then
		return false, "Unknown build."
	end
	if type(zone) ~= "string" or not table.find(Progression.PAINT_ZONES, zone) then
		return false, "Unknown paint zone."
	end
	if type(color) ~= "string" or not Progression.paintById[color] then
		return false, "Unknown colour."
	end
	if type(finish) ~= "string" or not table.find(Progression.PAINT_FINISHES, finish) then
		return false, "Unknown finish."
	end
	local current = build.paint[zone]
	if current and current.color == color and current.finish == finish then
		return true, nil
	end
	local ok, reason = Economy.charge(ctx, Progression.PAINT_PRICE)
	if not ok then
		return false, reason
	end
	build.paint[zone] = { color = color, finish = finish }
	markBuild(ctx, build)
	return true, nil
end

--------------------------------------------------------------------------------
-- Installation planning
--------------------------------------------------------------------------------

export type Plan = {
	action: string, -- "Install" | "Remove"
	buildId: string,
	slot: string,
	partId: string?,
	replacing: string?,
	duration: number,
}

-- Validates an install against `installed` (the projected state including
-- queued jobs) and, with autoBuy, purchases the part. Returns ok, plan|reason.
function BuildOps.planInstall(
	ctx: any,
	build: any,
	installed: { [string]: string },
	slotKey: any,
	partId: any,
	autoBuy: boolean
): (boolean, any)
	local engine = EngineDefinitions.byId[build.engineId]
	if type(slotKey) ~= "string" or not PartSlots.byKey[slotKey] then
		return false, "Unknown slot."
	end
	local part = if type(partId) == "string" then PartCatalog.byId[partId] else nil
	if not part or part.slot ~= slotKey then
		return false, "That part does not belong in this slot."
	end
	if installed[slotKey] == part.id then
		return false, "That part is already installed."
	end
	local fits, why = Compatibility.fitsEngine(part, engine)
	if not fits then
		return false, why
	end
	local replacing = installed[slotKey]
	if replacing then
		local deps = Compatibility.dependents(engine, installed, slotKey)
		if #deps > 0 then
			local names = {}
			for _, key in deps do
				table.insert(names, PartSlots.displayName(PartSlots.byKey[key], engine))
			end
			return false, "To swap this part, first remove: " .. table.concat(names, ", ")
		end
	end
	local ok, reason = Compatibility.checkInstall(engine, installed, slotKey, part.id)
	if not ok then
		return false, reason
	end
	if not Profile.ownsPart(ctx.profile, part.id, engine.id) then
		if not autoBuy then
			return false, "You do not own this part yet."
		end
		local bought, buyReason = Economy.buyPart(ctx, part.id, engine.id)
		if not bought then
			return false, buyReason
		end
	end
	local fast = ctx.profile.settings.fastInstall
	local duration = Progression.installTime(slotKey, fast)
	if replacing then
		duration += Progression.installTime(slotKey, fast, true)
	end
	local plan: Plan = {
		action = "Install",
		buildId = build.id,
		slot = slotKey,
		partId = part.id,
		replacing = replacing,
		duration = duration,
	}
	return true, plan
end

function BuildOps.planRemove(ctx: any, build: any, installed: { [string]: string }, slotKey: any): (boolean, any)
	local engine = EngineDefinitions.byId[build.engineId]
	if type(slotKey) ~= "string" or not PartSlots.byKey[slotKey] then
		return false, "Unknown slot."
	end
	local ok, reason = Compatibility.checkRemove(engine, installed, slotKey)
	if not ok then
		return false, reason
	end
	local plan: Plan = {
		action = "Remove",
		buildId = build.id,
		slot = slotKey,
		partId = installed[slotKey],
		replacing = nil,
		duration = Progression.installTime(slotKey, ctx.profile.settings.fastInstall, true),
	}
	return true, plan
end

-- Applies the projected effect of a plan to an installed map.
function BuildOps.project(installed: { [string]: string }, plan: Plan)
	if plan.action == "Install" then
		installed[plan.slot] = plan.partId :: string
	else
		installed[plan.slot] = nil
	end
end

-- Completes a job: re-validates against the real build, then applies it.
function BuildOps.applyPlan(ctx: any, plan: Plan): (boolean, string?)
	local build = BuildOps.get(ctx, plan.buildId)
	if not build then
		return false, "The build no longer exists."
	end
	local engine = EngineDefinitions.byId[build.engineId]
	if plan.action == "Install" then
		local partId = plan.partId :: string
		local without = table.clone(build.installed)
		without[plan.slot] = nil
		if plan.replacing and #Compatibility.dependents(engine, build.installed, plan.slot) > 0 then
			return false, "Other parts now depend on this slot."
		end
		local ok, reason = Compatibility.checkInstall(engine, without, plan.slot, partId)
		if not ok then
			return false, reason
		end
		if not Profile.ownsPart(ctx.profile, partId, engine.id) then
			return false, "You no longer own this part."
		end
		build.installed[plan.slot] = partId
		-- A fresh part replaces a worn or damaged one.
		if table.find(Damage.COMPONENTS, plan.slot) then
			build.health[plan.slot] = 100
		end
		Economy.stat(ctx, "partsInstalled", 1)
		Economy.progress(ctx, "install", 1)
	else
		local ok, reason = Compatibility.checkRemove(engine, build.installed, plan.slot)
		if not ok then
			return false, reason
		end
		build.installed[plan.slot] = nil
	end
	markBuild(ctx, build)
	BuildOps.checkCompletion(ctx, build)
	return true, nil
end

-- First time a build becomes runnable counts as a completed build.
function BuildOps.checkCompletion(ctx: any, build: any)
	if build.completedOnce then
		return
	end
	local engine = EngineDefinitions.byId[build.engineId]
	if Compatibility.canStart(engine, build.installed) then
		build.completedOnce = true
		markBuild(ctx, build)
		note(ctx, "Build", build.name .. " is fully assembled and ready to start!")
		Economy.stat(ctx, "buildsCompleted", 1)
	end
end

-- Install plan for every empty slot using the engine's factory parts, in a
-- valid assembly order (each part after its prerequisites). Parts the player
-- no longer owns are skipped, and so is anything that depends on them.
function BuildOps.stockOrder(
	ctx: any,
	build: any,
	installed: { [string]: string }
): { { slot: string, partId: string } }
	local engine = EngineDefinitions.byId[build.engineId]
	local out = {}
	local projected = table.clone(installed)
	-- Repeated passes in slot order: a pass that adds nothing means the rest
	-- is blocked (or done). The slot list is already in assembly order, so
	-- this normally finishes in one pass.
	local progressed = true
	while progressed do
		progressed = false
		for _, slot in PartSlots.list do
			local partId = engine.stock[slot.key]
			if
				partId
				and not projected[slot.key]
				and Profile.ownsPart(ctx.profile, partId, engine.id)
				and Compatibility.checkInstall(engine, projected, slot.key, partId)
			then
				table.insert(out, { slot = slot.key, partId = partId })
				projected[slot.key] = partId
				progressed = true
			end
		end
	end
	return out
end

-- Removal order for stripping the engine back to the bare block: each part
-- is removed only once nothing installed depends on it.
function BuildOps.teardownOrder(build: any, installed: { [string]: string }): { string }
	local engine = EngineDefinitions.byId[build.engineId]
	local out = {}
	local projected = table.clone(installed)
	local progressed = true
	while progressed do
		progressed = false
		for i = #PartSlots.list, 1, -1 do
			local key = PartSlots.list[i].key
			if key ~= "Block" and projected[key] and #Compatibility.dependents(engine, projected, key) == 0 then
				table.insert(out, key)
				projected[key] = nil
				progressed = true
			end
		end
	end
	return out
end

--------------------------------------------------------------------------------
-- Tuning
--------------------------------------------------------------------------------

function BuildOps.patchTune(ctx: any, build: any, patch: any): (boolean, string?)
	local tier = BuildOps.ecuTier(build)
	local tune = build.tunes[build.activeTune]
	local ok, result = Ecu.applyPatch(build.engineId, tier, tune, patch)
	if not ok then
		return false, result
	end
	build.tunes[build.activeTune] = result
	markBuild(ctx, build)
	Economy.stat(ctx, "tuneEdits", 1)
	Economy.progress(ctx, "tune", 1)
	return true, nil
end

function BuildOps.selectTune(ctx: any, build: any, slot: any): (boolean, string?)
	local ok = Validate.integer(slot, 1, Progression.TUNE_SLOTS)
	if not ok then
		return false, "Unknown tune slot."
	end
	build.activeTune = slot
	markBuild(ctx, build)
	return true, nil
end

function BuildOps.renameTune(ctx: any, build: any, slot: any, name: any): (boolean, string?)
	local okSlot = Validate.integer(slot, 1, Progression.TUNE_SLOTS)
	local okName, cleaned = Validate.displayName(name)
	if not (okSlot and okName) then
		return false, "Tune names must be 1-32 characters."
	end
	build.tuneNames[slot] = cleaned
	markBuild(ctx, build)
	return true, nil
end

function BuildOps.copyTune(ctx: any, build: any, from: any, to: any): (boolean, string?)
	local okA = Validate.integer(from, 1, Progression.TUNE_SLOTS)
	local okB = Validate.integer(to, 1, Progression.TUNE_SLOTS)
	if not (okA and okB) or from == to then
		return false, "Choose two different tune slots."
	end
	build.tunes[to] = Ecu.copy(build.tunes[from])
	markBuild(ctx, build)
	return true, nil
end

--------------------------------------------------------------------------------
-- Condition
--------------------------------------------------------------------------------

function BuildOps.repairQuote(build: any): (number, { [string]: number })
	local engine = EngineDefinitions.byId[build.engineId]
	return Progression.repairCost(engine, build.installed, build.health)
end

function BuildOps.repair(ctx: any, build: any): (boolean, string?)
	local cost = BuildOps.repairQuote(build)
	if cost <= 0 then
		return false, "Nothing needs repairing."
	end
	local ok, reason = Economy.charge(ctx, cost)
	if not ok then
		return false, reason
	end
	build.health = Damage.newHealth()
	markBuild(ctx, build)
	note(ctx, "Repair", string.format("Repaired %s for %s.", build.name, Format.money(cost)))
	Economy.stat(ctx, "repairs", 1)
	return true, nil
end

function BuildOps.rebuild(ctx: any, build: any): (boolean, string?)
	local engine = EngineDefinitions.byId[build.engineId]
	local cost = Progression.rebuildCost(engine, build.installed, build.wear)
	if cost <= 0 then
		return false, "The engine is not worn enough to need a rebuild."
	end
	local ok, reason = Economy.charge(ctx, cost)
	if not ok then
		return false, reason
	end
	build.wear = 0
	markBuild(ctx, build)
	note(ctx, "Repair", string.format("Rebuilt %s for %s.", build.name, Format.money(cost)))
	return true, nil
end

--------------------------------------------------------------------------------
-- Dyno results
--------------------------------------------------------------------------------

local CURVE_POINTS = 40

-- Compact summary of a Dyno result for storage and comparison graphs.
function BuildOps.summarize(result: any, tuneSlot: number, now: number, label: string): { [string]: any }
	local samples = result.samples
	local curve = {}
	local n = #samples
	if n > 0 then
		local step = math.max(1, n / CURVE_POINTS)
		local i = 1
		while i <= n do
			local s = samples[math.floor(i)]
			table.insert(curve, {
				math.floor(s.rpm + 0.5),
				math.floor(s.hp * 10 + 0.5) / 10,
				math.floor(s.torque * 10 + 0.5) / 10,
				math.floor(s.boost * 10 + 0.5) / 10,
			})
			i += step
		end
		local last = samples[n]
		if curve[#curve][1] ~= math.floor(last.rpm + 0.5) then
			table.insert(curve, {
				math.floor(last.rpm + 0.5),
				math.floor(last.hp * 10 + 0.5) / 10,
				math.floor(last.torque * 10 + 0.5) / 10,
				math.floor(last.boost * 10 + 0.5) / 10,
			})
		end
	end
	return {
		peakHp = result.peakHp,
		peakHpRpm = result.peakHpRpm,
		peakTorque = result.peakTorque,
		peakTorqueRpm = result.peakTorqueRpm,
		maxBoost = result.maxBoost,
		maxEgt = result.maxEgt,
		minLambda = result.minLambda,
		knockSeconds = result.knockSeconds,
		time = now,
		tuneSlot = tuneSlot,
		reward = 0,
		naturallyAspirated = result.naturallyAspirated,
		stockBlock = result.stockBlock,
		diesel = result.diesel,
		label = label,
		curve = curve,
	}
end

function BuildOps.recordResult(ctx: any, build: any, summary: any)
	table.insert(build.results, 1, summary)
	while #build.results > Progression.MAX_RESULTS_PER_BUILD do
		table.remove(build.results)
	end
	if not build.bestResult or summary.peakHp > build.bestResult.peakHp then
		build.bestResult = summary
	end
	build.lastRunTune = Ecu.copy(build.tunes[build.activeTune])
	markBuild(ctx, build)
end

return BuildOps
