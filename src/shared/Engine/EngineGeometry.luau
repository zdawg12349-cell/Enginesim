--!strict
-- Engine layout and kinematics in model space (studs), shared by the 3D
-- model builder, the running animation and the tests.
--
-- Model space: the crankshaft runs along Z with the timing end (front) at
-- -Z, +Y is up and +X is the exhaust side of an inline engine (the side that
-- faces the workshop aisle). Angles in the crank plane are measured from +Y
-- toward +X.
--
-- Crank phasing: cylinder i fires (piston at firing TDC) when the crank angle
-- equals F_i, its slot in the firing order (720 degrees / N apart for a
-- four-stroke). With the cylinder axis at bank angle phi_i, its crank pin
-- sits at alpha_i = phi_i - F_i, so pin and bore line up exactly at F_i. The
-- same rule covers inline, V and boxer engines (shared or split pins fall
-- out of it), which keeps the animation, firing events and sound in step.
--
-- A rotary's eccentric shaft lobes are phased 360/N apart; each rotor turns
-- at a third of shaft speed and orbits the shaft axis at the eccentricity.

local MathUtil = require(script.Parent.Parent.Util.MathUtil)

local EngineGeometry = {}

EngineGeometry.STUDS_PER_MM = 1 / 200 -- 0.2 m per stud
local S = EngineGeometry.STUDS_PER_MM
local TAU = 2 * math.pi

export type Cylinder = {
	index: number,
	bank: number,
	z: number,
	phi: number, -- cylinder axis angle (rad, from +Y toward +X)
	axis: Vector3,
	side: Vector3, -- perpendicular to the axis in the crank plane, toward the exhaust side
	pin: number, -- crank pin angle at crank angle 0 (rad)
	fire: number, -- crank angle of the firing TDC (rad, 0..4pi)
}

export type Bank = {
	index: number,
	phi: number,
	axis: Vector3,
	side: Vector3,
	zMin: number,
	zMax: number,
	cylinders: { number },
}

export type Rotor = { index: number, z: number, phase: number }

export type Layout = {
	engineId: string,
	architecture: string,
	isRotary: boolean,
	isDiesel: boolean,
	cylinders: { Cylinder },
	banks: { Bank },
	rotors: { Rotor },
	bore: number,
	stroke: number,
	crankRadius: number,
	rodLength: number,
	compressionHeight: number,
	pistonLength: number,
	deck: number, -- distance from the crank axis to the deck face, along each bank axis
	headHeight: number,
	spacing: number,
	length: number, -- block length along Z
	zFront: number,
	zRear: number,
	sumpDepth: number, -- crank axis to the pan rail
	crankcaseWidth: number,
	journals: { number }, -- main journal Z positions
	cycle: number, -- crank angle of one full cycle (4pi four-stroke, 2pi rotary)
	eccentricity: number,
	rotorRadius: number,
	rotorWidth: number,
	valvesPerCylinder: number,
	cams: string,
}

-- Unit axis for an angle measured from +Y toward +X.
function EngineGeometry.axisOf(phi: number): Vector3
	return Vector3.new(math.sin(phi), math.cos(phi), 0)
end

local function sideOf(phi: number): Vector3
	-- Perpendicular to the axis in the crank plane, pointing toward the
	-- exhaust: outboard for V and boxer banks, +X for an upright inline.
	local t = Vector3.new(math.cos(phi), -math.sin(phi), 0)
	if phi < -1e-6 then
		return -t
	end
	return t
end

local function wrap(angle: number, period: number): number
	return angle - period * math.floor(angle / period)
end
EngineGeometry.wrap = wrap

function EngineGeometry.layout(engine: any, spec: any?): Layout
	local isRotary = engine.architecture == "Rotary"
	local bore = ((spec and spec.bore) or engine.bore or 80) * S
	local stroke = ((spec and spec.stroke) or engine.stroke or 80) * S
	local rodLength = (engine.rodLength or (engine.stroke or 80) * 1.65) * S
	if spec and spec.stroke and engine.stroke and engine.rodLength then
		-- Stroker kits keep the deck height: the rod shortens by half the
		-- extra stroke.
		rodLength = (engine.rodLength - (spec.stroke - engine.stroke) / 2) * S
	end
	local spacing = (engine.boreSpacing or (engine.bore or 80) * 1.12) * S
	local n = engine.cylinders
	local layout: Layout = {
		engineId = engine.id,
		architecture = engine.architecture,
		isRotary = isRotary,
		isDiesel = engine.fuel == "Diesel",
		cylinders = {},
		banks = {},
		rotors = {},
		bore = bore,
		stroke = stroke,
		crankRadius = stroke / 2,
		rodLength = rodLength,
		compressionHeight = bore * 0.36,
		pistonLength = bore * 0.72,
		deck = 0,
		headHeight = 0,
		spacing = spacing,
		length = 0,
		zFront = 0,
		zRear = 0,
		sumpDepth = 0,
		crankcaseWidth = 0,
		journals = {},
		cycle = if isRotary then TAU else 2 * TAU,
		eccentricity = 0,
		rotorRadius = 0,
		rotorWidth = 0,
		valvesPerCylinder = engine.valvesPerCylinder or 4,
		cams = engine.cams or "DOHC",
	}

	if isRotary then
		local rotor = engine.rotor
		layout.eccentricity = rotor.eccentricity * S
		layout.rotorRadius = rotor.generatingRadius * S
		layout.rotorWidth = rotor.width * S
		-- A rotary has no bore or stroke: `bore` becomes the characteristic
		-- size that scales shared hardware (runners, pulleys, injectors) and
		-- the eccentric throw plays the crank radius.
		layout.bore = layout.rotorRadius * 0.9
		layout.stroke = layout.eccentricity * 2
		layout.crankRadius = layout.eccentricity
		local plate = layout.rotorWidth * 0.55 -- side / intermediate plate thickness
		local pitch = layout.rotorWidth + plate
		layout.length = n * pitch + plate
		layout.zFront = -layout.length / 2
		layout.zRear = layout.length / 2
		for i, rotorIndex in engine.firingOrder do
			local z = layout.zFront + plate + (rotorIndex - 1) * pitch + layout.rotorWidth / 2
			layout.rotors[rotorIndex] = { index = rotorIndex, z = z, phase = (i - 1) * TAU / n }
		end
		layout.deck = layout.rotorRadius + layout.eccentricity
		layout.sumpDepth = layout.rotorRadius + layout.eccentricity * 3
		layout.crankcaseWidth = (layout.rotorRadius + layout.eccentricity * 2) * 2
		layout.headHeight = 0
		layout.journals = { layout.zFront - plate * 0.5, layout.zRear + plate * 0.5 }
		layout.banks = {
			{
				index = 1,
				phi = 0,
				axis = Vector3.yAxis,
				side = Vector3.xAxis,
				zMin = layout.zFront,
				zMax = layout.zRear,
				cylinders = {},
			},
		}
		return layout
	end

	layout.deck = layout.crankRadius + rodLength + layout.compressionHeight + 0.6 * S
	layout.headHeight = bore * (if engine.cams == "OHV" then 0.72 elseif engine.fuel == "Diesel" then 1.05 else 0.95)
	layout.sumpDepth = layout.crankRadius + bore * 0.42

	-- Banks.
	local bankAngle = math.rad(engine.bankAngle or 0)
	local bankCount = if engine.architecture == "Inline" then 1 else 2
	local bankOf = engine.bankOf or {}
	local phis = if bankCount == 1 then { 0 } else { -bankAngle / 2, bankAngle / 2 }
	-- Bank 2 is staggered rearward so opposed rods sit side by side.
	local stagger = if bankCount == 2 then spacing * 0.42 else 0
	local perBank = {}
	for b = 1, bankCount do
		perBank[b] = {}
	end
	for i = 1, n do
		local b = if bankCount == 1 then 1 else (bankOf[i] or (if i % 2 == 1 then 1 else 2))
		table.insert(perBank[b], i)
	end
	local maxPerBank = 0
	for b = 1, bankCount do
		maxPerBank = math.max(maxPerBank, #perBank[b])
	end
	local cylinderSpan = maxPerBank * spacing + stagger
	layout.length = cylinderSpan + bore * 0.5
	layout.zFront = -layout.length / 2
	layout.zRear = layout.length / 2

	-- Firing slots.
	local fireSlot = {}
	for position, cyl in engine.firingOrder do
		fireSlot[cyl] = (position - 1) * (2 * TAU) / n
	end

	for b = 1, bankCount do
		local phi = phis[b]
		local bank: Bank = {
			index = b,
			phi = phi,
			axis = EngineGeometry.axisOf(phi),
			side = sideOf(phi),
			zMin = math.huge,
			zMax = -math.huge,
			cylinders = {},
		}
		for k, cyl in perBank[b] do
			local z = -cylinderSpan / 2 + (k - 0.5) * spacing + (if b == 2 then stagger else 0)
			local fire = fireSlot[cyl] or 0
			layout.cylinders[cyl] = {
				index = cyl,
				bank = b,
				z = z,
				phi = phi,
				axis = bank.axis,
				side = bank.side,
				pin = wrap(phi - fire, TAU),
				fire = fire,
			}
			table.insert(bank.cylinders, cyl)
			bank.zMin = math.min(bank.zMin, z - spacing / 2)
			bank.zMax = math.max(bank.zMax, z + spacing / 2)
		end
		layout.banks[b] = bank
	end

	-- Crankcase width: wide enough for the crank throw and both bank bases.
	local width = layout.crankRadius * 2 + bore * 0.9
	if bankCount == 2 then
		local spread = math.abs(math.sin(bankAngle / 2)) * (layout.crankRadius + bore * 0.6) * 2 + bore * 1.2
		width = math.max(width, spread)
	end
	layout.crankcaseWidth = width

	-- Main journals between throws (one either side of every crank pin group).
	local pinZ = {}
	for _, c in layout.cylinders do
		table.insert(pinZ, c.z)
	end
	table.sort(pinZ)
	local groups = {}
	for _, z in pinZ do
		local last = groups[#groups]
		if last and z - last[#last] < spacing * 0.6 then
			table.insert(last, z)
		else
			table.insert(groups, { z })
		end
	end
	local journals = {}
	table.insert(journals, groups[1][1] - spacing * 0.5)
	for g = 1, #groups - 1 do
		local a = groups[g][#groups[g]]
		local c = groups[g + 1][1]
		table.insert(journals, (a + c) / 2)
	end
	local lastGroup = groups[#groups]
	table.insert(journals, lastGroup[#lastGroup] + spacing * 0.5)
	layout.journals = journals
	return layout
end

--------------------------------------------------------------------------------
-- Kinematics
--------------------------------------------------------------------------------

-- Crank pin angle of a cylinder at crank angle theta.
function EngineGeometry.pinAngle(c: Cylinder, theta: number): number
	return c.pin + theta
end

-- Crank pin centre (model space) of a cylinder.
function EngineGeometry.pinPosition(layout: Layout, c: Cylinder, theta: number): Vector3
	local a = c.pin + theta
	return Vector3.new(math.sin(a) * layout.crankRadius, math.cos(a) * layout.crankRadius, c.z)
end

-- Distance from the crank axis to the wrist pin along the cylinder axis.
function EngineGeometry.pistonDistance(layout: Layout, c: Cylinder, theta: number): number
	local beta = c.pin + theta - c.phi
	local r = layout.crankRadius
	local l = layout.rodLength
	local sinB = math.sin(beta)
	return r * math.cos(beta) + math.sqrt(math.max(l * l - r * r * sinB * sinB, 0))
end

function EngineGeometry.wristPin(layout: Layout, c: Cylinder, theta: number): Vector3
	local d = EngineGeometry.pistonDistance(layout, c, theta)
	return Vector3.new(c.axis.X * d, c.axis.Y * d, c.z)
end

-- Piston CFrame (wrist pin centre, Y along the cylinder axis).
function EngineGeometry.pistonCFrame(layout: Layout, c: Cylinder, theta: number): CFrame
	local p = EngineGeometry.wristPin(layout, c, theta)
	local right = c.axis:Cross(Vector3.zAxis)
	return CFrame.fromMatrix(p, right, c.axis, Vector3.zAxis)
end

-- Connecting rod CFrame centred between big and small end, Y along the rod.
function EngineGeometry.rodCFrame(layout: Layout, c: Cylinder, theta: number): (CFrame, number)
	local big = EngineGeometry.pinPosition(layout, c, theta)
	local small = EngineGeometry.wristPin(layout, c, theta)
	local dir = small - big
	local length = dir.Magnitude
	local up = if length > 1e-9 then dir / length else c.axis
	local right = up:Cross(Vector3.zAxis)
	return CFrame.fromMatrix((big + small) / 2, right, up, Vector3.zAxis), length
end

-- Position in the four-stroke cycle (rad, 0 = firing TDC, 0..4pi).
function EngineGeometry.cyclePosition(c: Cylinder, theta: number): number
	return wrap(theta - c.fire, 2 * TAU)
end

-- Valve events (degrees of the 720 cycle, 0 = firing TDC). Wider cams
-- (duration > 1) open earlier and close later.
EngineGeometry.EXHAUST_OPEN = 130
EngineGeometry.EXHAUST_CLOSE = 380
EngineGeometry.INTAKE_OPEN = 340
EngineGeometry.INTAKE_CLOSE = 590

local function bump(cycleDeg: number, open: number, close: number): number
	local span = close - open
	local x = wrap(cycleDeg - open, 720)
	if x > span then
		return 0
	end
	local s = math.sin(math.pi * x / span)
	return s * s
end

-- Valve lift fraction (0..1) for intake or exhaust of a cylinder.
function EngineGeometry.valveLift(c: Cylinder, theta: number, exhaust: boolean, duration: number?): number
	local d = duration or 1
	local cycleDeg = math.deg(EngineGeometry.cyclePosition(c, theta))
	local open, close
	if exhaust then
		open, close = EngineGeometry.EXHAUST_OPEN, EngineGeometry.EXHAUST_CLOSE
	else
		open, close = EngineGeometry.INTAKE_OPEN, EngineGeometry.INTAKE_CLOSE
	end
	local mid = (open + close) / 2
	local half = (close - open) / 2 * MathUtil.clamp(d, 0.8, 1.3)
	return bump(cycleDeg, mid - half, mid + half)
end

-- Rotary: rotor centre and rotation about Z.
function EngineGeometry.rotorPose(layout: Layout, rotor: Rotor, theta: number): (Vector3, number)
	local a = theta + rotor.phase
	local e = layout.eccentricity
	return Vector3.new(math.sin(a) * e, math.cos(a) * e, rotor.z), a / 3
end

-- Which rotary face is firing: each rotor fires once per shaft revolution.
function EngineGeometry.rotorFiring(rotor: Rotor, theta: number): number
	return wrap(theta + rotor.phase, TAU)
end

-- Rotation of a part by our angle convention (from +Y toward +X) about Z.
function EngineGeometry.spinZ(angle: number): CFrame
	return CFrame.Angles(0, 0, -angle)
end

return EngineGeometry
