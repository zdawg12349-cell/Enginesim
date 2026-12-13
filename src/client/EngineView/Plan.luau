--!strict
-- Shared placement plan for one engine build: envelope dimensions plus where
-- the plumbing goes (throttle, plenum, turbos, intercooler, radiator, the
-- exhaust run and its exits). Every slot builder reads the same plan, so a
-- pipe built by one slot always meets the flange built by another, and
-- rebuilding a single slot never needs the others' parts.
--
-- Engine model space: see Engine/EngineGeometry (crank along Z, front at -Z,
-- exhaust side +X for an inline, up +Y).

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")
local PartCatalog = require(Shared.Data.PartCatalog)
local EngineGeometry = require(Shared.Engine.EngineGeometry)

local Plan = {}

export type Turbo = {
	index: number,
	role: string, -- "Single" | "Twin" | "HP" | "LP"
	size: number, -- compressor housing diameter (studs)
	center: Vector3, -- centre housing
	axis: Vector3, -- shaft direction, turbine -> compressor
	compressor: Vector3,
	turbine: Vector3,
	compIn: CFrame, -- LookVector = direction air enters from (outward)
	compOut: CFrame, -- LookVector = outflow direction
	turbineIn: CFrame, -- LookVector = direction gas arrives from (toward the manifold)
	turbineOut: CFrame, -- LookVector = outflow direction
	bank: number?,
}

export type PlanData = {
	layout: EngineGeometry.Layout,
	-- envelope
	b: number,
	headWidth: number,
	headHeight: number,
	coverHeight: number,
	blockWidth: number,
	blockBottom: number,
	panDepth: number,
	panBottom: number,
	xMin: number,
	xMax: number,
	yTop: number,
	timingZ: number,
	coverZ: number,
	pulleyZ: number,
	scale: number,
	-- rotary housings
	housingHalfX: number,
	housingHalfY: number,
	plate: number,
	-- plumbing
	config: string, -- "NA" | "Single" | "Twin" | "Compound"
	itb: boolean,
	diesel: boolean,
	turbos: { Turbo },
	collectors: { CFrame }, -- manifold outlets (NA) or turbine feeds
	throttle: CFrame, -- throttle / charge inlet (LookVector points outward, away from the plenum)
	plenumCenter: Vector3,
	plenumSize: Vector3,
	runnerPorts: { CFrame }, -- per cylinder intake port (LookVector outward)
	exhaustPorts: { CFrame }, -- per cylinder exhaust port (LookVector outward)
	radiatorCenter: Vector3,
	radiatorSize: Vector3,
	fanCenter: Vector3,
	intercoolerKind: string?,
	intercoolerCenter: Vector3,
	intercoolerSize: Vector3,
	icIn: CFrame,
	icOut: CFrame,
	mergePoint: Vector3,
	exhaustLow: number,
	pipeDiameter: number,
	mufflerIn: Vector3,
	floorY: number,
	ecuCenter: Vector3,
}

local function partOf(installed: { [string]: string }, slot: string): any?
	local id = installed[slot]
	return if id then PartCatalog.byId[id] else nil
end
Plan.partOf = partOf

-- Housing diameter for a turbo unit from its compressor flow capacity.
function Plan.turboSize(unit: any): number
	return 0.26 + 0.8 * math.sqrt(math.max(unit.flowMax or 0.2, 0.05))
end

local function turboFrame(
	index: number,
	role: string,
	size: number,
	center: Vector3,
	axis: Vector3,
	outward: Vector3,
	bank: number?
): Turbo
	-- outward: direction from the engine toward the turbo (the manifold feeds
	-- the turbine from the opposite direction).
	local up = Vector3.yAxis
	local turbine = center - axis * size * 0.42
	local compressor = center + axis * size * 0.45
	return {
		index = index,
		role = role,
		size = size,
		center = center,
		axis = axis,
		compressor = compressor,
		turbine = turbine,
		compIn = CFrame.lookAt(compressor + axis * size * 0.42, compressor + axis * size * 2),
		compOut = CFrame.lookAt(compressor + up * size * 0.62, compressor + up * size * 2),
		turbineIn = CFrame.lookAt(turbine - outward * size * 0.52, turbine - outward * size * 2),
		turbineOut = CFrame.lookAt(turbine - axis * size * 0.36, turbine - axis * size * 2),
		bank = bank,
	}
end

function Plan.compute(layout: EngineGeometry.Layout, installed: { [string]: string }): PlanData
	local g = layout
	local isRotary = g.isRotary
	local b = g.bore -- the rotary layout already sets this to its characteristic size
	local scale = math.clamp(g.length / 2.2, 0.8, 1.6)
	local d: PlanData = {
		layout = g,
		b = b,
		headWidth = b * 1.62,
		headHeight = g.headHeight,
		coverHeight = if g.cams == "OHV" then b * 0.34 else b * 0.3,
		blockWidth = b * 1.5,
		blockBottom = -g.sumpDepth,
		panDepth = b * 0.8,
		panBottom = 0,
		xMin = 0,
		xMax = 0,
		yTop = 0,
		timingZ = g.zFront - 0.05,
		coverZ = g.zFront - 0.13,
		pulleyZ = g.zFront - 0.3,
		scale = scale,
		housingHalfX = 0,
		housingHalfY = 0,
		plate = 0,
		config = "NA",
		itb = false,
		diesel = g.isDiesel,
		turbos = {},
		collectors = {},
		throttle = CFrame.new(),
		plenumCenter = Vector3.zero,
		plenumSize = Vector3.one,
		runnerPorts = {},
		exhaustPorts = {},
		radiatorCenter = Vector3.zero,
		radiatorSize = Vector3.one,
		fanCenter = Vector3.zero,
		intercoolerKind = nil,
		intercoolerCenter = Vector3.zero,
		intercoolerSize = Vector3.one,
		icIn = CFrame.new(),
		icOut = CFrame.new(),
		mergePoint = Vector3.zero,
		exhaustLow = 0,
		pipeDiameter = 0.3,
		mufflerIn = Vector3.zero,
		floorY = -4.2,
		ecuCenter = Vector3.zero,
	}
	local lube = partOf(installed, "Lubrication")
	if lube and lube.id == "oil_drysump" then
		d.panDepth = b * 0.36
	end

	-- Envelope.
	if isRotary then
		local reach = g.rotorRadius + g.eccentricity
		d.housingHalfX = reach * 0.84
		d.housingHalfY = reach * 1.12
		d.plate = g.rotorWidth * 0.55
		d.blockBottom = -d.housingHalfY * 1.04
		d.xMin = -d.housingHalfX * 1.12
		d.xMax = d.housingHalfX * 1.12
		d.yTop = d.housingHalfY * 1.08
		d.timingZ = g.zFront - 0.04
		d.coverZ = g.zFront - 0.1
		d.pulleyZ = g.zFront - 0.24
	else
		local xMin, xMax, yTop = -g.crankcaseWidth / 2, g.crankcaseWidth / 2, g.deck
		for _, bank in g.banks do
			local top = g.deck + d.headHeight + d.coverHeight
			for _, along in { g.deck, top } do
				for _, across in { -d.headWidth / 2, d.headWidth / 2 } do
					local p = bank.axis * along + bank.side * across
					xMin = math.min(xMin, p.X)
					xMax = math.max(xMax, p.X)
					yTop = math.max(yTop, p.Y)
				end
			end
		end
		d.xMin, d.xMax, d.yTop = xMin, xMax, yTop
	end
	d.panBottom = d.blockBottom - d.panDepth
	d.floorY = -4.2

	-- Ports.
	if not isRotary then
		for _, c in g.cylinders do
			local base = Vector3.new(0, 0, c.z)
			local inPos = base + c.axis * (g.deck + d.headHeight * 0.45) - c.side * (d.headWidth / 2)
			local exPos = base + c.axis * (g.deck + d.headHeight * 0.4) + c.side * (d.headWidth / 2)
			d.runnerPorts[c.index] = CFrame.lookAt(inPos, inPos - c.side)
			d.exhaustPorts[c.index] = CFrame.lookAt(exPos, exPos + c.side)
		end
	else
		for _, rotor in g.rotors do
			local inPos = Vector3.new(-d.housingHalfX, -d.housingHalfY * 0.25, rotor.z)
			local exPos = Vector3.new(d.housingHalfX, -d.housingHalfY * 0.3, rotor.z)
			d.runnerPorts[rotor.index] = CFrame.lookAt(inPos, inPos - Vector3.xAxis)
			d.exhaustPorts[rotor.index] = CFrame.lookAt(exPos, exPos + Vector3.xAxis)
		end
	end

	-- Intake: plenum and throttle.
	local intake = partOf(installed, "IntakeManifold")
	d.itb = intake ~= nil and intake.mods.itb == true
	local arch = g.architecture
	local plenumLength = math.max(g.length * 0.72, 0.8)
	if arch == "V" then
		local valleyTop = 0
		for _, bank in g.banks do
			valleyTop = math.max(valleyTop, (bank.axis * (g.deck + d.headHeight)).Y)
		end
		d.plenumCenter = Vector3.new(0, valleyTop + b * 0.45, 0)
		d.plenumSize = Vector3.new(b * 1.1, b * 0.7, plenumLength)
	elseif arch == "Boxer" then
		d.plenumCenter = Vector3.new(0, g.crankcaseWidth * 0.5 + b * 0.9, 0)
		d.plenumSize = Vector3.new(b * 1.2, b * 0.6, plenumLength)
	else
		local xIntake = d.xMin
		d.plenumCenter =
			Vector3.new(xIntake - b * 0.75, (g.deck + d.headHeight * 0.3) * (if isRotary then 0.4 else 1), 0)
		d.plenumSize = Vector3.new(b * 0.8, b * 1.0, plenumLength)
	end
	local throttlePos = d.plenumCenter - Vector3.zAxis * (d.plenumSize.Z / 2 + b * 0.22)
	d.throttle = CFrame.lookAt(throttlePos, throttlePos - Vector3.zAxis)

	-- Turbo arrangement.
	local turboPart = partOf(installed, "Turbo")
	local manifold = partOf(installed, "ExhaustManifold")
	local config = "NA"
	if turboPart then
		config = turboPart.mods.config or "NA"
	elseif manifold then
		local mount = manifold.mods.mount
		config = if mount == "Single" or mount == "Twin" or mount == "Compound" then mount else "NA"
	end
	d.config = config
	local units = if turboPart and turboPart.mods.turbos then turboPart.mods.turbos else {}
	local function sizeOf(i: number, default: number): number
		local unit = units[i]
		return if unit then Plan.turboSize(unit) else default
	end
	local front = -Vector3.zAxis
	local exhaustX = d.xMax
	if config == "Single" or config == "Compound" then
		local s = sizeOf(if config == "Compound" then 2 else 1, 0.62)
		local center
		local outward = Vector3.xAxis
		if arch == "Boxer" then
			center = Vector3.new(b * 0.4, d.panBottom - s * 0.6, g.zFront + s * 0.6)
			outward = -Vector3.yAxis
		else
			center = Vector3.new(exhaustX + s * 0.55 + 0.12, (if isRotary then 0 else g.deck * 0.42), g.length * 0.08)
		end
		local role = if config == "Compound" then "LP" else "Single"
		table.insert(d.turbos, turboFrame(1, role, s, center, front, outward, nil))
		if config == "Compound" then
			local hs = sizeOf(1, 0.5)
			local hpCenter = center + Vector3.yAxis * (s * 0.5 + hs * 0.55 + 0.08)
			table.insert(d.turbos, turboFrame(2, "HP", hs, hpCenter, front, outward, nil))
		end
	elseif config == "Twin" then
		if arch == "V" or arch == "Boxer" then
			for bankIndex, bank in g.banks do
				local s = sizeOf(bankIndex, 0.52)
				local sideSign = if bank.phi < 0 then -1 else 1
				local x = if sideSign < 0 then d.xMin - s * 0.55 - 0.12 else d.xMax + s * 0.55 + 0.12
				local y = if arch == "Boxer" then d.panBottom - s * 0.5 else g.deck * 0.15
				local center = Vector3.new(x, y, g.length * 0.08)
				local outward = Vector3.xAxis * sideSign
				if arch == "Boxer" then
					outward = -Vector3.yAxis
				end
				table.insert(d.turbos, turboFrame(bankIndex, "Twin", s, center, front, outward, bankIndex))
			end
		else
			for i = 1, 2 do
				local s = sizeOf(i, 0.52)
				local z = (if i == 1 then -1 else 1) * g.length * 0.26
				local center = Vector3.new(exhaustX + s * 0.55 + 0.12, (if isRotary then 0 else g.deck * 0.38), z)
				table.insert(d.turbos, turboFrame(i, "Twin", s, center, front, Vector3.xAxis, nil))
			end
		end
	end

	-- Manifold collectors: where the exhaust leaves the manifold.
	if config == "NA" then
		for _, bank in g.banks do
			local pos
			if arch == "Boxer" then
				pos = Vector3.new(bank.axis.X * (g.deck + d.headHeight * 0.5), -d.headWidth / 2 - b * 0.9, 0)
			elseif isRotary then
				pos = Vector3.new(d.xMax + b * 0.35, -d.housingHalfY * 0.6, 0)
			else
				local sideSign = if bank.phi < 0 then -1 else 1
				local x = if sideSign < 0 then d.xMin - b * 0.45 else d.xMax + b * 0.45
				pos = Vector3.new(x, g.deck * 0.05, (bank.zMin + bank.zMax) / 2)
			end
			table.insert(d.collectors, CFrame.lookAt(pos, pos - Vector3.yAxis))
		end
	else
		-- Feed the first-stage turbine(s).
		for _, t in d.turbos do
			if t.role ~= "LP" then
				table.insert(d.collectors, t.turbineIn)
			end
		end
	end

	-- Radiator, fan, intercooler.
	local cooling = partOf(installed, "Cooling")
	local radiator = if cooling then cooling.mods.radiator or 1 else 1
	local radWidth = (0.95 + 0.25 * radiator) * scale
	local radHeight = (0.85 + 0.18 * radiator) * scale
	d.radiatorSize = Vector3.new(radWidth, radHeight, 0.16 + 0.04 * radiator)
	d.radiatorCenter = Vector3.new(0, radHeight * 0.18, d.pulleyZ - 1.15)
	d.fanCenter = Vector3.new(0, d.radiatorCenter.Y, d.pulleyZ - 0.55)
	local ic = partOf(installed, "Intercooler")
	if config ~= "NA" and ic then
		local volume = ic.mods.volume or 1
		if ic.id == "ic_pipes" then
			d.intercoolerKind = "Pipes"
		elseif ic.mods.airToWater then
			d.intercoolerKind = "AirToWater"
		elseif ic.id == "ic_topmount" then
			d.intercoolerKind = "TopMount"
		else
			d.intercoolerKind = "Front"
		end
		if d.intercoolerKind == "Front" then
			local w = (1.2 + 0.45 * volume) * scale
			d.intercoolerSize = Vector3.new(w, (0.42 + 0.14 * volume) * scale, 0.16 + 0.03 * volume)
			d.intercoolerCenter = Vector3.new(0, -radHeight * 0.32, d.radiatorCenter.Z - 0.42)
			local half = d.intercoolerSize.X / 2
			local inPos = d.intercoolerCenter + Vector3.new(half + 0.08, 0, 0)
			local outPos = d.intercoolerCenter - Vector3.new(half + 0.08, 0, 0)
			d.icIn = CFrame.lookAt(inPos, inPos + Vector3.xAxis)
			d.icOut = CFrame.lookAt(outPos, outPos - Vector3.xAxis)
		elseif d.intercoolerKind == "TopMount" then
			d.intercoolerSize = Vector3.new(b * 1.6 * scale, 0.14, (0.55 + 0.3 * volume) * scale)
			d.intercoolerCenter = Vector3.new(0, d.yTop + 0.3, -g.length * 0.12)
			local inPos = d.intercoolerCenter + Vector3.new(d.intercoolerSize.X / 2 + 0.06, 0, 0)
			local outPos = d.intercoolerCenter - Vector3.new(d.intercoolerSize.X / 2 + 0.06, 0, 0)
			d.icIn = CFrame.lookAt(inPos, inPos + Vector3.xAxis)
			d.icOut = CFrame.lookAt(outPos, outPos - Vector3.xAxis)
		elseif d.intercoolerKind == "AirToWater" then
			d.intercoolerSize = Vector3.new(b * 0.7, b * 0.8, (0.45 + 0.2 * volume) * scale)
			d.intercoolerCenter = d.throttle.Position + Vector3.new(0, 0, -d.intercoolerSize.Z / 2 - b * 0.4)
			local inPos = d.intercoolerCenter - Vector3.zAxis * (d.intercoolerSize.Z / 2 + 0.05)
			local outPos = d.intercoolerCenter + Vector3.zAxis * (d.intercoolerSize.Z / 2 + 0.05)
			d.icIn = CFrame.lookAt(inPos, inPos - Vector3.zAxis)
			d.icOut = CFrame.lookAt(outPos, outPos + Vector3.zAxis)
		else
			-- Plain charge pipes: the "intercooler" is a joiner in front of the engine.
			d.intercoolerSize = Vector3.new(0.01, 0.01, 0.01)
			local joint = Vector3.new(0, d.yTop + 0.25, g.zFront - 0.2)
			d.intercoolerCenter = joint
			d.icIn = CFrame.lookAt(joint + Vector3.xAxis * 0.05, joint + Vector3.xAxis)
			d.icOut = CFrame.lookAt(joint - Vector3.xAxis * 0.05, joint - Vector3.xAxis)
		end
	end

	-- Exhaust run: down below the sump, then out toward the aisle (+X).
	local pipe = partOf(installed, "ExhaustPiping")
	local inches = if pipe then pipe.mods.diameter or 2.5 else 2.5
	d.pipeDiameter = inches * 25.4 * EngineGeometry.STUDS_PER_MM * 1.05
	local low = d.panBottom - 0.3 - d.pipeDiameter
	for _, t in d.turbos do
		low = math.min(low, t.center.Y - t.size * 0.7 - 0.2)
	end
	d.exhaustLow = low
	d.mergePoint = Vector3.new(math.max(d.xMax, 0) + 0.5, low, g.length * 0.12)
	d.mufflerIn = d.mergePoint + Vector3.xAxis * (2.0 * math.clamp(scale, 1, 1.3))
	d.ecuCenter = Vector3.new(d.xMin - 0.32, 0, g.zRear - 0.35)
	return d
end

return Plan
