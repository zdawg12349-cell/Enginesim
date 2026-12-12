--!strict
-- Part compatibility, assembly order and build completeness.
-- Used identically by the server (authoritative) and the client (UI hints).

local Shared = script.Parent.Parent
local PartSlots = require(Shared.Data.PartSlots)
local PartCatalog = require(Shared.Data.PartCatalog)

type Installed = { [string]: string }

local Compatibility = {}

local TURBO_ONLY_SLOTS: { [string]: boolean } = { Intercooler = true, Wastegate = true, BlowOff = true }

local function partOf(installed: Installed, slotKey: string): any?
	local id = installed[slotKey]
	return id and PartCatalog.byId[id] or nil
end

-- True when the engine can physically carry two parallel turbos.
function Compatibility.isTwinCapable(engine: any): boolean
	if engine.architecture == "V" or engine.architecture == "Boxer" or engine.architecture == "Rotary" then
		return true
	end
	return engine.cylinders >= 6
end

function Compatibility.turboConfig(installed: Installed): string
	local turbo = partOf(installed, "Turbo")
	if not turbo then
		return "NA"
	end
	return turbo.mods.config
end

function Compatibility.isTurbocharged(installed: Installed): boolean
	return Compatibility.turboConfig(installed) ~= "NA"
end

-- "Required" | "Optional" | "NotApplicable" for a slot given the current build.
function Compatibility.requirementState(engine: any, installed: Installed, slotKey: string): string
	local slot = PartSlots.byKey[slotKey]
	local req = slot.requirement
	if req == "Always" then
		return "Required"
	elseif req == "Optional" then
		return "Optional"
	end
	local turbo = Compatibility.isTurbocharged(installed)
	if not turbo then
		return "NotApplicable"
	end
	if req == "TurboRequired" then
		return "Required"
	end
	-- TurboGasOptional: diesels have no throttle plate, so no bypass valve.
	if engine.fuel == "Diesel" then
		return "NotApplicable"
	end
	return "Optional"
end

-- Does a part physically fit this engine at all (ignoring other parts)?
function Compatibility.fitsEngine(part: any, engine: any): (boolean, string?)
	local fits: string = part.fits
	local isRotary = engine.architecture == "Rotary"
	local isDiesel = engine.fuel == "Diesel"
	local isGasoline = not isDiesel
	if fits == "Rotary" and not isRotary then
		return false, "Rotary-engine component: this engine uses pistons, not rotors."
	elseif fits == "Diesel" and not isDiesel then
		return false, "Diesel-specific component: it cannot be used on a gasoline engine."
	elseif fits == "Gas" and not isGasoline then
		return false, "Gasoline-only component: diesel engines need compression-ignition parts."
	elseif fits == "PistonGas" and (isDiesel or isRotary) then
		if isRotary then
			return false, "Piston-engine component: a rotary has no pistons, valves or cylinders."
		end
		return false, "Gasoline piston-engine component: not suitable for a diesel."
	elseif fits == "Piston" and isRotary then
		return false, "Piston-engine component: a rotary has no pistons, valves or cylinders."
	end
	if part.engines and not table.find(part.engines, engine.id) then
		return false, "Engine-specific component designed for a different engine."
	end
	if part.minCylinders and (isRotary or engine.cylinders < part.minCylinders) then
		return false, string.format("Needs an engine with at least %d cylinders.", part.minCylinders)
	end
	if part.requires and part.requires.twinCapable and not Compatibility.isTwinCapable(engine) then
		return false, "There is no room for two parallel turbos on this engine layout."
	end
	return true, nil
end

local function headSupportsItb(engine: any, installed: Installed): boolean
	if engine.itbReadyHead then
		return true
	end
	local head = partOf(installed, "CylinderHead")
	return head ~= nil and head.tags ~= nil and head.tags.ITBReady == true
end

-- Interaction rules between a candidate part and the parts already installed.
-- `installed` should NOT contain the slot being replaced.
local function interactionCheck(engine: any, installed: Installed, part: any): (boolean, string?)
	local slot = part.slot
	local turboConfig = Compatibility.turboConfig(installed)

	if slot == "Camshaft" then
		local head = partOf(installed, "CylinderHead")
		local need = part.mods.headTier or 1
		if head and (head.mods.camTier or 2) < need then
			return false, "This cylinder head cannot clear these cam lobes. Upgrade the cylinder head first."
		end
	elseif slot == "CylinderHead" then
		local cam = partOf(installed, "Camshaft")
		if cam and (part.mods.camTier or 2) < (cam.mods.headTier or 1) then
			return false, "The installed camshafts need a higher-flowing head than this one."
		end
		local intake = partOf(installed, "IntakeManifold")
		if intake and intake.mods.itb and not engine.itbReadyHead and not (part.tags and part.tags.ITBReady) then
			return false, "Individual throttle bodies are installed and need an ITB-ready head."
		end
	elseif slot == "IntakeManifold" then
		if part.mods.itb then
			if not headSupportsItb(engine, installed) then
				return false, "Individual throttle bodies need an ITB-ready cylinder head (big-valve or race head)."
			end
			if installed.Turbo and turboConfig ~= "NA" then
				return false, "Individual throttle bodies are for naturally aspirated builds only."
			end
		end
		local stacks = partOf(installed, "AirIntake")
		if stacks and stacks.requires and stacks.requires.tag == "ITB" and not part.mods.itb then
			return false, "Velocity stacks are installed; they only fit individual throttle bodies."
		end
	elseif slot == "AirIntake" then
		if part.requires and part.requires.tag == "ITB" then
			local intake = partOf(installed, "IntakeManifold")
			if not (intake and intake.mods.itb) then
				return false, "Velocity stacks bolt onto individual throttle bodies only."
			end
		end
	elseif slot == "ExhaustManifold" then
		local turbo = partOf(installed, "Turbo")
		if turbo then
			local need = turbo.mods.config == "NA" and "None" or turbo.mods.config
			if part.mods.mount ~= need then
				return false,
					"The installed turbo arrangement (" .. turbo.mods.config .. ") cannot mount to this manifold."
			end
		end
	elseif slot == "Turbo" then
		local manifold = partOf(installed, "ExhaustManifold")
		local config = part.mods.config
		local need = config == "NA" and "None" or config
		if manifold and manifold.mods.mount ~= need then
			if config == "NA" then
				return false,
					"A turbo manifold has no exhaust outlet without a turbocharger. Fit naturally aspirated headers."
			end
			return false,
				string.format(
					"%s needs a %s exhaust manifold; the installed manifold is %s.",
					part.name,
					need == "Single" and "single-turbo" or (need == "Twin" and "twin-turbo" or "compound"),
					manifold.mods.mount == "None" and "a naturally aspirated header"
						or ("a " .. manifold.mods.mount:lower() .. " turbo type")
				)
		end
		local intake = partOf(installed, "IntakeManifold")
		if config ~= "NA" and intake and intake.mods.itb then
			return false, "Individual throttle bodies cannot be turbocharged. Fit a plenum intake first."
		end
		if config == "NA" then
			for key in TURBO_ONLY_SLOTS do
				if installed[key] then
					return false,
						"Remove the intercooler, wastegate and blow-off valve before going naturally aspirated."
				end
			end
		end
	end

	if TURBO_ONLY_SLOTS[slot] then
		if turboConfig == "NA" then
			return false, "This component only applies to turbocharged builds. Install a turbocharger first."
		end
		if slot == "BlowOff" and engine.fuel == "Diesel" then
			return false, "Diesels have no throttle plate, so there is no trapped boost to release."
		end
	end
	return true, nil
end

-- Full install check. Returns ok, reason.
function Compatibility.checkInstall(
	engine: any,
	installed: Installed,
	slotKey: string,
	partId: string
): (boolean, string?)
	local slot = PartSlots.byKey[slotKey]
	if not slot then
		return false, "Unknown slot."
	end
	local part = PartCatalog.byId[partId]
	if not part then
		return false, "Unknown part."
	end
	if part.slot ~= slotKey then
		return false, "That part does not belong in this slot."
	end
	local fits, reason = Compatibility.fitsEngine(part, engine)
	if not fits then
		return false, reason
	end
	for _, prereq in PartSlots.prerequisitesFor(slot, engine) do
		if not installed[prereq] then
			local prereqSlot = PartSlots.byKey[prereq]
			-- Turbo-only prerequisites are satisfied implicitly when they do not apply.
			local state = Compatibility.requirementState(engine, installed, prereq)
			if state ~= "NotApplicable" then
				return false, "Install the " .. PartSlots.displayName(prereqSlot, engine) .. " first."
			end
		end
	end
	local others = table.clone(installed)
	others[slotKey] = nil
	return interactionCheck(engine, others, part)
end

-- Slots whose prerequisites include `slotKey` and are currently installed.
function Compatibility.dependents(engine: any, installed: Installed, slotKey: string): { string }
	local out = {}
	for _, slot in PartSlots.list do
		if installed[slot.key] and table.find(PartSlots.prerequisitesFor(slot, engine), slotKey) then
			table.insert(out, slot.key)
		end
	end
	return out
end

function Compatibility.checkRemove(engine: any, installed: Installed, slotKey: string): (boolean, string?)
	if not installed[slotKey] then
		return false, "Nothing is installed in that slot."
	end
	if slotKey == "Block" then
		-- The bare block is the engine itself; it can be swapped but not removed.
		return false, "The block is the foundation of the build. Replace it instead of removing it."
	end
	local deps = Compatibility.dependents(engine, installed, slotKey)
	if #deps > 0 then
		local names = {}
		for _, key in deps do
			table.insert(names, PartSlots.displayName(PartSlots.byKey[key], engine))
		end
		return false, "Remove first: " .. table.concat(names, ", ")
	end
	return true, nil
end

-- Re-validates every installed part against the rest of the build.
function Compatibility.validateBuild(engine: any, installed: Installed): { { slot: string, reason: string } }
	local problems = {}
	for slotKey, partId in installed do
		local part = PartCatalog.byId[partId]
		if not part or part.slot ~= slotKey then
			table.insert(problems, { slot = slotKey, reason = "Unknown component." })
		else
			local fits, reason = Compatibility.fitsEngine(part, engine)
			if not fits then
				table.insert(problems, { slot = slotKey, reason = reason or "Does not fit." })
			else
				local others = table.clone(installed)
				others[slotKey] = nil
				local ok, why = interactionCheck(engine, others, part)
				if not ok then
					table.insert(problems, { slot = slotKey, reason = why or "Incompatible." })
				end
			end
		end
	end
	return problems
end

-- Can the engine be started? Returns ok and a list of human-readable blockers.
function Compatibility.canStart(engine: any, installed: Installed): (boolean, { string })
	local blockers = {}
	for _, slot in PartSlots.list do
		local state = Compatibility.requirementState(engine, installed, slot.key)
		if state == "Required" and not installed[slot.key] then
			table.insert(blockers, "Missing: " .. PartSlots.displayName(slot, engine))
		end
	end
	for _, problem in Compatibility.validateBuild(engine, installed) do
		table.insert(blockers, PartSlots.displayName(PartSlots.byKey[problem.slot], engine) .. ": " .. problem.reason)
	end
	return #blockers == 0, blockers
end

-- Assembly progress over the slots that currently apply.
function Compatibility.progress(engine: any, installed: Installed): (number, number)
	local done, total = 0, 0
	for _, slot in PartSlots.list do
		local state = Compatibility.requirementState(engine, installed, slot.key)
		if state ~= "NotApplicable" then
			total += 1
			if installed[slot.key] then
				done += 1
			end
		end
	end
	return done, total
end

-- Checklist status for one slot:
--   "Installed" | "Missing" | "Ready" | "Blocked" | "NotRequired" | "Incompatible"
function Compatibility.slotStatus(engine: any, installed: Installed, slotKey: string): (string, string?)
	local slot = PartSlots.byKey[slotKey]
	local state = Compatibility.requirementState(engine, installed, slotKey)
	if installed[slotKey] then
		local others = table.clone(installed)
		others[slotKey] = nil
		local part = PartCatalog.byId[installed[slotKey]]
		if not part then
			return "Incompatible", "Unknown component."
		end
		local fits, reason = Compatibility.fitsEngine(part, engine)
		if not fits then
			return "Incompatible", reason
		end
		local ok, why = interactionCheck(engine, others, part)
		if not ok then
			return "Incompatible", why
		end
		return "Installed", nil
	end
	if state == "NotApplicable" then
		if TURBO_ONLY_SLOTS[slotKey] and engine.fuel == "Diesel" and slotKey == "BlowOff" then
			return "NotRequired", "Diesels do not use a blow-off valve."
		end
		return "NotRequired", "Not required for a naturally aspirated build."
	end
	for _, prereq in PartSlots.prerequisitesFor(slot, engine) do
		if not installed[prereq] and Compatibility.requirementState(engine, installed, prereq) ~= "NotApplicable" then
			return "Blocked", "Needs: " .. PartSlots.displayName(PartSlots.byKey[prereq], engine)
		end
	end
	if state == "Optional" then
		return "Ready", "Optional"
	end
	return "Ready", nil
end

-- All parts that could go in a slot on this engine (fit-wise), in catalog order.
function Compatibility.optionsFor(engine: any, slotKey: string): { any }
	local out = {}
	local candidates: { any } = PartCatalog.bySlot[slotKey] or {}
	for _, part in candidates do
		if Compatibility.fitsEngine(part, engine) then
			table.insert(out, part)
		end
	end
	return out
end

-- Soft warnings: legal builds that will behave badly. Shown in the checklist
-- and reflected by the simulation (they are not cosmetic).
function Compatibility.warnings(engine: any, installed: Installed): { string }
	local out = {}
	local cam = partOf(installed, "Camshaft")
	local valves = partOf(installed, "Valvetrain")
	if
		cam
		and valves
		and engine.architecture ~= "Rotary"
		and (cam.mods.springReq or 1) > (valves.mods.springRate or 1)
	then
		table.insert(out, "Valve springs are too soft for these camshafts: valves will float at lower RPM.")
	end
	local turbo = partOf(installed, "Turbo")
	if turbo and turbo.mods.config ~= "NA" then
		local ic = partOf(installed, "Intercooler")
		if ic and ic.mods.effectiveness <= 0 then
			table.insert(out, "No intercooler: hot charge air will raise knock risk and cut power.")
		end
		if engine.fuel ~= "Diesel" and not installed.BlowOff then
			table.insert(out, "No blow-off valve fitted: expect compressor surge on lift-off.")
		end
		local bov = partOf(installed, "BlowOff")
		if bov and bov.mods.kind == "None" then
			table.insert(out, "Compressor surge on every lift-off will slowly wear the turbo.")
		end
		if engine.architecture == "Rotary" then
			local seals = partOf(installed, "Valvetrain")
			if seals and seals.id == "apex_stock" then
				table.insert(out, "Stock apex seals are fragile under boost. Keep timing conservative.")
			end
		end
		local ecu = partOf(installed, "ECU")
		local wg = partOf(installed, "Wastegate")
		if ecu and ecu.mods.tier == 0 and wg and wg.mods.solenoid then
			table.insert(
				out,
				"The factory ECU cannot drive the boost solenoid: boost stays at wastegate spring pressure."
			)
		end
	end
	if not installed.AirIntake and installed.IntakeManifold then
		table.insert(out, "No air filter: unfiltered air accelerates engine wear.")
	end
	if installed.ExhaustPiping and not installed.Muffler then
		table.insert(out, "No muffler: the exhaust will be extremely loud.")
	elseif not installed.ExhaustPiping and installed.Turbo then
		table.insert(out, "Open headers: no exhaust piping or muffler fitted.")
	end
	local ecu = partOf(installed, "ECU")
	local fuel = partOf(installed, "FuelSystem")
	if ecu and ecu.mods.tier == 0 and fuel and fuel.id ~= "fuel_stock" and fuel.id ~= "dfuel_stock" then
		table.insert(out, "Factory ECU: bigger injectors are used, but fuel and timing maps cannot be optimised.")
	end
	return out
end

return Compatibility
