--!strict
-- Procedural 3D models for every part slot of every engine. Each builder
-- creates the parts one installed component contributes, registers moving
-- parts for the running animation, fasteners for the install animation and
-- named anchors (exhaust tips, intake mouth...) for audio and effects.
--
-- Geometry comes from Engine/EngineGeometry (layout and kinematics) and the
-- shared placement Plan, so the crank throws, rods, pistons, valves and cam
-- lobes are phased exactly like the simulation's firing order.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")
local PartCatalog = require(Shared.Data.PartCatalog)
local Progression = require(Shared.Data.Progression)
local EngineGeometry = require(Shared.Engine.EngineGeometry)
local Compatibility = require(Shared.Engine.Compatibility)
local Parts = require(script.Parent.Parts)
local Plan = require(script.Parent.Plan)
local Pose = require(script.Parent.Pose)

local ModelBuilder = {}

type SlotBuild = Parts.SlotBuild
type Ctx = {
	engine: any,
	g: EngineGeometry.Layout,
	plan: Plan.PlanData,
	part: any,
	installed: { [string]: string },
}

local L = Parts.LOOKS
local X, Y, Z = Vector3.xAxis, Vector3.yAxis, Vector3.zAxis
local TAU = 2 * math.pi

local function paintColor(id: string?): Color3
	local entry = id and Progression.paintById[id]
	if entry then
		return Color3.fromRGB(entry.rgb[1], entry.rgb[2], entry.rgb[3])
	end
	return Color3.fromRGB(165, 168, 172)
end

local function tinted(base: any, color: Color3): any
	local out = table.clone(base)
	out.color = color
	return out
end

local function blockLook(ctx: Ctx): any
	local finish = ctx.part and ctx.part.visual and ctx.part.visual.finish
	if finish then
		return Parts.finishLook(finish, L.castIron)
	end
	return if ctx.engine.visual and ctx.engine.visual.blockMaterial == "Aluminum" then L.castAluminum else L.castIron
end

local function finishOf(ctx: Ctx, default: any): any
	return Parts.finishLook(ctx.part.visual and ctx.part.visual.finish, default)
end

--------------------------------------------------------------------------------
-- Bottom end
--------------------------------------------------------------------------------

-- Stand adapter plate on the rear face: width, height and plate z.
local function adapterPlate(g: EngineGeometry.Layout, d: Plan.PlanData): (number, number, number)
	local w = if g.isRotary then d.housingHalfX * 1.6 else g.crankcaseWidth * 0.7
	local h = if g.isRotary then d.housingHalfY * 1.4 else (g.deck - d.blockBottom) * 0.6
	return w, h, g.zRear + 0.06
end

-- The block bolts to the stand adapter through the plate.
local function standBolts(sb: SlotBuild, g: EngineGeometry.Layout, d: Plan.PlanData)
	local w, h, zPlate = adapterPlate(g, d)
	for _, corner in { { -1, 1 }, { 1, -1 }, { 1, 1 }, { -1, -1 } } do
		local seat = Vector3.new(corner[1] * w * 0.28, corner[2] * h * 0.4, zPlate + 0.03)
		Parts.bolt(sb, seat, Z, 0.07, "Bolts")
	end
end

local function buildBlock(sb: SlotBuild, ctx: Ctx)
	local g, d = ctx.g, ctx.plan
	local look = blockLook(ctx)
	local opts = { name = "Block", paint = "Block" }
	sb.approach = Y
	standBolts(sb, g, d)
	if g.isRotary then
		-- End plates and intermediate plates around the rotor housings.
		local plates = {}
		table.insert(plates, g.zFront + d.plate / 2)
		for i = 1, #g.rotors - 1 do
			table.insert(plates, g.zFront + d.plate / 2 + i * (g.rotorWidth + d.plate))
		end
		table.insert(plates, g.zRear - d.plate / 2)
		for _, z in plates do
			Parts.splitBox(
				sb,
				Vector3.new(d.housingHalfX * 2.3, d.housingHalfY * 2.15, d.plate),
				Vector3.new(0, 0, z),
				look,
				opts
			)
		end
		-- Tension bolt heads on the front plate.
		for _, sx in { -1, 1 } do
			for _, sy in { -1, 0, 1 } do
				local p = Vector3.new(sx * d.housingHalfX * 0.95, sy * d.housingHalfY * 0.8, g.zFront)
				Parts.bolt(sb, p, -Z, 0.06, "Bolts")
			end
		end
		return
	end
	local r, b = g.crankRadius, g.bore
	local lowerTop = r * 0.35 + b * 0.25
	-- Lower crankcase (split for the cutaway).
	local lowerHeight = lowerTop - d.blockBottom
	Parts.splitBox(
		sb,
		Vector3.new(g.crankcaseWidth, lowerHeight, g.length),
		Vector3.new(0, (lowerTop + d.blockBottom) / 2, 0),
		look,
		opts
	)
	-- Cylinder barrels per bank.
	for _, bank in g.banks do
		local length = bank.zMax - bank.zMin + b * 0.3
		local zc = (bank.zMin + bank.zMax) / 2
		local inner = lowerTop * 0.6
		local height = g.deck - inner
		if #g.banks == 1 then
			Parts.splitBox(
				sb,
				Vector3.new(d.blockWidth, height, length),
				Vector3.new(0, inner + height / 2, zc),
				look,
				opts
			)
		else
			local center = bank.axis * (inner + height / 2) + Vector3.new(0, 0, zc)
			local cf = Parts.frame(center, bank.axis, Z)
			local bo = table.clone(opts)
			bo.cut = center.X > 0
			Parts.box(sb, Vector3.new(d.blockWidth, height, length), cf, look, bo)
		end
		-- Dark bore openings at the deck (pistons show through at TDC).
		for _, ci in bank.cylinders do
			local c = g.cylinders[ci]
			local p = Vector3.new(0, 0, c.z) + c.axis * (g.deck + 0.0015)
			Parts.cyl(sb, p, c.axis, 0.002, b * 0.98, L.bore, { name = "Bore", cut = p.X > 0.05, shadow = false })
		end
		-- Side ribs and core plugs on the outer faces.
		local count = math.max(2, #bank.cylinders)
		for k = 1, count do
			local z = bank.zMin + (k - 0.5) * (bank.zMax - bank.zMin) / count
			for _, sgn in { -1, 1 } do
				local outward = bank.side * sgn
				local p = bank.axis * (inner + height * 0.45)
					+ outward * (d.blockWidth / 2 + 0.006)
					+ Vector3.new(0, 0, z)
				if #g.banks == 1 or (sgn == 1) == (bank.phi > 0) then
					Parts.cyl(
						sb,
						p,
						outward,
						0.012,
						b * 0.28,
						L.steel,
						{ name = "CorePlug", cut = p.X > 0.05, shadow = false }
					)
				end
			end
		end
	end
	-- Valley plate for V engines.
	if g.architecture == "V" then
		local y = math.min(g.banks[1].axis.Y, g.banks[2].axis.Y) * g.deck * 0.72
		local width = math.abs(g.banks[2].axis.X) * g.deck * 1.1
		Parts.box(sb, Vector3.new(width, 0.05, g.length * 0.92), CFrame.new(0, y, 0), look, { name = "Valley" })
	end
	-- Rear face plate (meets the stand adapter) and the cast label.
	local rear = Parts.box(
		sb,
		Vector3.new(g.crankcaseWidth * 0.9, lowerHeight * 0.9, 0.04),
		CFrame.new(0, (lowerTop + d.blockBottom) / 2, g.zRear + 0.02),
		look,
		{ name = "RearFace" }
	)
	rear:SetAttribute("Cut", false)
	if ctx.engine.visual and ctx.engine.visual.label then
		local face = Parts.box(
			sb,
			Vector3.new(0.01, lowerHeight * 0.32, math.min(g.length * 0.5, 1.6)),
			CFrame.new(g.crankcaseWidth / 2 + 0.006, (lowerTop + d.blockBottom) / 2, 0),
			look,
			{ name = "Casting", cut = true, paint = "Block" }
		)
		Parts.label(face, Enum.NormalId.Right, ctx.engine.visual.label, Color3.fromRGB(40, 40, 44))
	end
end

local function buildCrank(sb: SlotBuild, ctx: Ctx)
	local g = ctx.g
	local look = finishOf(ctx, L.forged)
	sb.approach = -Y
	sb.internal = true
	local function spin(part: BasePart)
		Parts.mover(sb, part, { kind = "spin", source = "crank", center = Vector3.zero, axis = Z, ratio = 1 })
	end
	if g.isRotary then
		local shaft =
			Parts.cyl(sb, Vector3.zero, Z, g.length + 0.5, g.rotorRadius * 0.28, look, { name = "EccentricShaft" })
		spin(shaft)
		for _, rotor in g.rotors do
			local a = rotor.phase
			local p = Vector3.new(math.sin(a) * g.eccentricity, math.cos(a) * g.eccentricity, rotor.z)
			spin(Parts.cyl(sb, p, Z, g.rotorWidth * 0.92, g.rotorRadius * 0.62, look, { name = "Lobe" }))
		end
		local nose = Parts.cyl(sb, Vector3.new(0, 0, g.zFront - 0.12), Z, 0.22, g.rotorRadius * 0.2, look)
		spin(nose)
		return
	end
	local b, r = g.bore, g.crankRadius
	local journalD = b * 0.58
	-- Main journals and the nose/flange.
	for _, z in g.journals do
		spin(Parts.cyl(sb, Vector3.new(0, 0, z), Z, g.spacing * 0.2, journalD, look, { name = "Journal" }))
	end
	spin(Parts.cyl(sb, Vector3.new(0, 0, g.journals[1] - 0.16), Z, 0.3, journalD * 0.7, look, { name = "Snout" }))
	spin(
		Parts.cyl(
			sb,
			Vector3.new(0, 0, g.journals[#g.journals] + 0.06),
			Z,
			0.05,
			journalD * 1.6,
			look,
			{ name = "Flange" }
		)
	)
	-- Throws: pin, two cheeks and counterweights per cylinder.
	local pinLength = g.spacing * (if #g.banks == 2 then 0.36 else 0.44)
	local cheek = g.spacing * 0.12
	for _, c in g.cylinders do
		local a = c.pin
		local dir = Vector3.new(math.sin(a), math.cos(a), 0)
		local pinCenter = dir * r + Vector3.new(0, 0, c.z)
		spin(Parts.cyl(sb, pinCenter, Z, pinLength, b * 0.48, look, { name = "CrankPin" }))
		for _, sgn in { -1, 1 } do
			local z = c.z + sgn * (pinLength / 2 + cheek / 2)
			local webCenter = dir * (r * 0.5) + Vector3.new(0, 0, z)
			spin(
				Parts.box(
					sb,
					Vector3.new(b * 0.62, r + b * 0.55, cheek),
					Parts.frame(webCenter, dir, Z),
					look,
					{ name = "Web" }
				)
			)
			local cwCenter = -dir * (r * 0.62) + Vector3.new(0, 0, z)
			spin(
				Parts.box(
					sb,
					Vector3.new(b * 1.05, r * 0.75, cheek),
					Parts.frame(cwCenter, dir, Z),
					look,
					{ name = "Counterweight" }
				)
			)
		end
	end
end

local function buildBearings(sb: SlotBuild, ctx: Ctx)
	local g = ctx.g
	sb.approach = -Y
	sb.internal = true
	local shellLook = if ctx.part.id:find("coated")
		then L.graphite
		elseif ctx.part.id:find("trimetal") then L.bronze
		else L.copper
	if g.isRotary then
		for i, z in g.journals do
			Parts.cyl(sb, Vector3.new(0, 0, z), Z, 0.08, g.rotorRadius * 0.36, shellLook, { name = "MainBearing" })
			-- Stationary gear flange bolts on the end plates.
			local outward = if i == 1 then -Z else Z
			Parts.boltCircle(sb, Vector3.new(0, 0, z) + outward * 0.045, outward, g.rotorRadius * 0.26, 3, 0.035)
		end
		return
	end
	local b = g.bore
	local capLook = finishOf(ctx, L.castIron)
	local girdle = ctx.part.id == "bearings_girdle"
	local capY = -b * 0.42
	for _, z in g.journals do
		Parts.cyl(sb, Vector3.new(0, 0, z), Z, g.spacing * 0.17, b * 0.64, shellLook, { name = "Shell" })
		Parts.box(sb, Vector3.new(b * 1.25, b * 0.34, g.spacing * 0.22), CFrame.new(0, capY, z), capLook, {
			name = "Cap",
		})
		for _, sx in { -1, 1 } do
			Parts.bolt(sb, Vector3.new(sx * b * 0.44, capY - b * 0.17, z), -Y, b * 0.13, "Bolts")
		end
	end
	if girdle then
		Parts.box(
			sb,
			Vector3.new(b * 1.4, b * 0.12, g.journals[#g.journals] - g.journals[1] + g.spacing * 0.3),
			CFrame.new(0, capY - b * 0.24, (g.journals[1] + g.journals[#g.journals]) / 2),
			L.billet,
			{ name = "Girdle" }
		)
	end
end

local function buildRods(sb: SlotBuild, ctx: Ctx)
	local g = ctx.g
	sb.approach = Y
	sb.internal = true
	local look = finishOf(ctx, L.forged)
	if g.isRotary then
		-- Rotor bearings ride on the eccentric lobes (move with the rotor).
		for _, rotor in g.rotors do
			local ring = Parts.cyl(sb, Vector3.zero, Z, g.rotorWidth * 0.96, g.rotorRadius * 0.66, L.bronze, {
				name = "RotorBearing",
			})
			Parts.mover(sb, ring, { kind = "rotor", rotor = rotor.index, offset = CFrame.Angles(0, math.rad(90), 0) })
		end
		return
	end
	local b, l = g.bore, g.rodLength
	local hBeam = ctx.part.id:find("hbeam") ~= nil
	local width = if #g.banks == 2 then g.spacing * 0.3 else g.spacing * 0.36
	for _, c in g.cylinders do
		local function attach(part: BasePart, offset: CFrame)
			Parts.mover(sb, part, { kind = "rod", cyl = c.index, offset = offset })
		end
		local beamLength = l * 0.78
		if hBeam then
			for _, sx in { -1, 1 } do
				local off = CFrame.new(sx * b * 0.07, 0, 0)
				attach(Parts.box(sb, Vector3.new(b * 0.05, beamLength, width * 0.8), off, look, { name = "Beam" }), off)
			end
		else
			attach(
				Parts.box(sb, Vector3.new(b * 0.2, beamLength, width * 0.35), CFrame.new(), look, { name = "Beam" }),
				CFrame.new()
			)
			for _, sz in { -1, 1 } do
				local off = CFrame.new(0, 0, sz * width * 0.38)
				attach(
					Parts.box(sb, Vector3.new(b * 0.2, beamLength, width * 0.12), off, look, { name = "Flange" }),
					off
				)
			end
		end
		local bigOff = CFrame.new(0, -l / 2, 0) * CFrame.Angles(0, math.rad(90), 0)
		attach(Parts.cyl(sb, Vector3.zero, X, width, b * 0.68, look, { name = "BigEnd" }), bigOff)
		local smallOff = CFrame.new(0, l / 2, 0) * CFrame.Angles(0, math.rad(90), 0)
		attach(Parts.cyl(sb, Vector3.zero, X, width * 0.9, b * 0.36, look, { name = "SmallEnd" }), smallOff)
		local capOff = CFrame.new(0, -l / 2 - b * 0.3, 0)
		attach(Parts.box(sb, Vector3.new(b * 0.72, b * 0.16, width), capOff, look, { name = "RodCap" }), capOff)
		for _, sx in { -1, 1 } do
			local boltOff = CFrame.new(sx * b * 0.26, -l / 2 - b * 0.4, 0) * CFrame.Angles(0, 0, math.rad(90))
			attach(
				Parts.cyl(sb, Vector3.zero, X, b * 0.1, b * 0.11, L.darkSteel, { name = "RodBolt", shadow = false }),
				boltOff
			)
		end
	end
end

local function rotorTriangle(sb: SlotBuild, g: EngineGeometry.Layout, rotorIndex: number, look: any)
	local R = g.rotorRadius * 0.97
	local s = R * math.sqrt(3)
	local h = 1.5 * R
	local w = g.rotorWidth * 0.98
	-- Two mirrored wedges form the triangular rotor (see EngineGeometry).
	local right = CFrame.fromMatrix(Vector3.new(s / 4, R / 4, 0), Z, Y, -X)
	local left = CFrame.fromMatrix(Vector3.new(-s / 4, R / 4, 0), -Z, Y, X)
	for _, off in { right, left } do
		local part = Parts.wedge(sb, Vector3.new(w, h, s / 2), off, look, { name = "Rotor" })
		Parts.mover(sb, part, { kind = "rotor", rotor = rotorIndex, offset = off })
	end
	-- Combustion recesses on each flank.
	for k = 0, 2 do
		local a = math.pi + k * TAU / 3
		local p = Vector3.new(math.sin(a), math.cos(a), 0) * (R * 0.5 + 0.004)
		local off = Parts.frame(p, Vector3.new(math.sin(a), math.cos(a), 0), Z)
		local recess =
			Parts.box(sb, Vector3.new(R * 0.45, 0.006, w * 0.5), off, L.graphite, { name = "Recess", shadow = false })
		Parts.mover(sb, recess, { kind = "rotor", rotor = rotorIndex, offset = off })
	end
end

local function buildPistons(sb: SlotBuild, ctx: Ctx)
	local g = ctx.g
	sb.approach = Y
	sb.internal = true
	local visual = ctx.part.visual or {}
	if g.isRotary then
		for _, rotor in g.rotors do
			rotorTriangle(sb, g, rotor.index, finishOf(ctx, L.castIron))
		end
		return
	end
	local b = g.bore
	local look = finishOf(ctx, L.castAluminum)
	local skirtLook = if visual.finish == "Coated" then L.coated else look
	local crown = visual.crown or (if g.isDiesel then "Bowl" else "Flat")
	local ch, pl = g.compressionHeight, g.pistonLength
	for _, c in g.cylinders do
		local function attach(part: BasePart, offset: CFrame)
			Parts.mover(sb, part, { kind = "piston", cyl = c.index, offset = offset })
		end
		-- Body (top portion is the crown land, lower part the skirt).
		local up = CFrame.Angles(0, 0, math.rad(90)) -- cylinder X axis -> piston Y axis
		local landH = ch * 0.75
		attach(
			Parts.cyl(sb, Vector3.zero, Y, landH, b * 0.985, look, { name = "Crown" }),
			CFrame.new(0, ch - landH / 2, 0) * up
		)
		local skirtH = pl - landH
		attach(
			Parts.cyl(sb, Vector3.zero, Y, skirtH, b * 0.95, skirtLook, { name = "Skirt" }),
			CFrame.new(0, ch - landH - skirtH / 2, 0) * up
		)
		-- Ring grooves.
		for k = 1, 3 do
			attach(
				Parts.cyl(sb, Vector3.zero, Y, b * 0.018, b * 0.99, L.darkSteel, { name = "Ring", shadow = false }),
				CFrame.new(0, ch - b * 0.05 - k * b * 0.055, 0) * up
			)
		end
		-- Crown shape.
		if crown == "Dome" then
			attach(
				Parts.cyl(sb, Vector3.zero, Y, b * 0.06, b * 0.62, look, { name = "Dome", shadow = false }),
				CFrame.new(0, ch + b * 0.03, 0) * up
			)
		elseif crown == "Dish" or crown == "Bowl" then
			attach(
				Parts.cyl(
					sb,
					Vector3.zero,
					Y,
					0.003,
					b * (if crown == "Bowl" then 0.5 else 0.7),
					L.graphite,
					{ name = "Bowl", shadow = false }
				),
				CFrame.new(0, ch + 0.0015, 0) * up
			)
		end
		-- Wrist pin.
		attach(
			Parts.cyl(sb, Vector3.zero, Z, b * 0.8, b * 0.24, L.steel, { name = "WristPin", shadow = false }),
			CFrame.Angles(0, math.rad(90), 0)
		)
	end
end

--------------------------------------------------------------------------------
-- Top end
--------------------------------------------------------------------------------

local function headBox(ctx: Ctx, bank: EngineGeometry.Bank, along0: number, height: number): (Vector3, CFrame, number)
	local g = ctx.g
	local length = bank.zMax - bank.zMin + g.bore * 0.3
	local zc = (bank.zMin + bank.zMax) / 2
	local center = bank.axis * (along0 + height / 2) + Vector3.new(0, 0, zc)
	return center, Parts.frame(center, bank.axis, Z), length
end

local function buildGasket(sb: SlotBuild, ctx: Ctx)
	local g, d = ctx.g, ctx.plan
	sb.approach = Y
	local id = ctx.part.id
	local look = if id:find("copper") then L.copper elseif id:find("mls") then L.steel else L.graphite
	if g.isRotary then
		-- Side seals on both faces of every rotor.
		sb.internal = true
		local sealLook = if id:find("race") then L.steel elseif id:find("viton") then L.red else L.darkSteel
		for _, rotor in g.rotors do
			for _, sz in { -1, 1 } do
				local off = CFrame.new(0, 0, sz * g.rotorWidth * 0.5) * CFrame.Angles(0, math.rad(90), 0)
				local ring = Parts.cyl(sb, Vector3.zero, Z, 0.006, g.rotorRadius * 1.15, sealLook, {
					name = "SideSeal",
					shadow = false,
				})
				Parts.mover(sb, ring, { kind = "rotor", rotor = rotor.index, offset = off })
			end
		end
		return
	end
	for _, bank in g.banks do
		local center, cf, length = headBox(ctx, bank, g.deck, 0.012)
		Parts.box(sb, Vector3.new(d.headWidth * 0.96, 0.012, length), cf, look, {
			name = "Gasket",
			cut = #g.banks == 2 and center.X > 0,
		})
	end
end

local function buildHead(sb: SlotBuild, ctx: Ctx)
	local g, d = ctx.g, ctx.plan
	sb.approach = Y
	local finish = ctx.part.visual and ctx.part.visual.finish
	local baseLook = if ctx.engine.visual
			and ctx.engine.visual.blockMaterial == "Iron"
			and g.isDiesel
		then L.castIron
		else L.castAluminum
	local look = Parts.finishLook(finish, baseLook)
	if g.isRotary then
		-- Trochoid rotor housings with water jackets, plug bosses and ports.
		for _, rotor in g.rotors do
			Parts.splitBox(
				sb,
				Vector3.new(d.housingHalfX * 2, d.housingHalfY * 2, g.rotorWidth),
				Vector3.new(0, 0, rotor.z),
				look,
				{ name = "RotorHousing", paint = "Head" }
			)
			-- Chrome running surface visible in the cutaway.
			Parts.box(
				sb,
				Vector3.new(0.01, d.housingHalfY * 1.6, g.rotorWidth * 0.98),
				CFrame.new(-d.housingHalfX * 0.02, 0, rotor.z),
				L.chrome,
				{ name = "Trochoid", shadow = false }
			)
		end
		sb.explode = Y * 0.6
		return
	end
	local gasket = Plan.partOf(ctx.installed, "HeadGasket")
	local fastenerStyle = gasket and gasket.visual and gasket.visual.fasteners or "Bolts"
	for _, bank in g.banks do
		local along0 = g.deck + 0.012
		local center, cf, length = headBox(ctx, bank, along0, d.headHeight)
		local size = Vector3.new(d.headWidth, d.headHeight, length)
		if #g.banks == 1 and bank.phi == 0 then
			Parts.splitBox(sb, size, center, look, { name = "Head", paint = "Head" })
		else
			Parts.box(sb, size, cf, look, { name = "Head", paint = "Head", cut = center.X > 0 })
		end
		-- Port flanges on both sides.
		for _, ci in bank.cylinders do
			local c = g.cylinders[ci]
			local inPort = d.runnerPorts[ci]
			local exPort = d.exhaustPorts[ci]
			Parts.cyl(sb, inPort.Position - c.side * 0.01, c.side, 0.02, g.bore * 0.5, L.machined, {
				name = "IntakePort",
				cut = inPort.Position.X > 0.05,
				shadow = false,
			})
			Parts.cyl(sb, exPort.Position + c.side * 0.01, c.side, 0.02, g.bore * 0.45, L.machined, {
				name = "ExhaustPort",
				cut = exPort.Position.X > 0.05,
				shadow = false,
			})
		end
		-- Head bolts in the factory torque sequence: centre outward, alternating sides.
		local zs = {}
		local n = #bank.cylinders
		for k = 0, n do
			table.insert(zs, bank.zMin + k * (bank.zMax - bank.zMin) / n)
		end
		table.sort(zs, function(a, b2)
			return math.abs(a - (bank.zMin + bank.zMax) / 2) < math.abs(b2 - (bank.zMin + bank.zMax) / 2)
		end)
		local top = along0 + d.headHeight
		local count = 0
		for _, z in zs do
			for _, sgn in { 1, -1 } do
				count += 1
				if count <= 12 then
					local seat = bank.axis * top + bank.side * (sgn * d.headWidth * 0.36) + Vector3.new(0, 0, z)
					Parts.bolt(sb, seat, bank.axis, g.bore * 0.14, fastenerStyle)
				end
			end
		end
	end
	-- Thermostat housing on the front of the (first) head.
	local bank1 = g.banks[1]
	local tPos = bank1.axis * (g.deck + d.headHeight * 0.55) + Vector3.new(0, 0, bank1.zMin - g.bore * 0.18)
	Parts.cyl(sb, tPos, Z, g.bore * 0.2, g.bore * 0.34, look, { name = "Thermostat" })
	Parts.anchor(sb, "Thermostat", CFrame.lookAt(tPos - Z * g.bore * 0.1, tPos - Z))
	sb.explode = Y * 1.9
end

-- Valve stem geometry for one side of a bank: the stem axis (from the seat
-- upward, leaning outward), the seat's offset along `side` and the stem
-- length. Shared by the valvetrain and the cams so lobes sit on the stems.
local function valveAxis(g: EngineGeometry.Layout, d: Plan.PlanData, axis: Vector3, side: Vector3, exhaust: boolean)
	local sideSign = if exhaust then 1 else -1
	local lean = math.rad(if g.isDiesel then 4 else 20)
	local axisUp = (axis * math.cos(lean) + side * (sideSign * math.sin(lean))).Unit
	return axisUp, sideSign * g.bore * 0.2, d.headHeight * 0.9
end

-- Cam lobe direction at crank angle 0 such that, turning at half crank speed
-- (EngineView rotates angles from +Y toward +X), the lobe points along
-- `pointAt` exactly when EngineGeometry.valveLift peaks for that valve.
local function lobeDirection(c: EngineGeometry.Cylinder, exhaust: boolean, pointAt: Vector3): Vector3
	local open = if exhaust then EngineGeometry.EXHAUST_OPEN else EngineGeometry.INTAKE_OPEN
	local close = if exhaust then EngineGeometry.EXHAUST_CLOSE else EngineGeometry.INTAKE_CLOSE
	local peak = c.fire + math.rad((open + close) / 2)
	local a = math.atan2(pointAt.X, pointAt.Y) - peak / 2
	return Vector3.new(math.sin(a), math.cos(a), 0)
end

-- Block-mounted (OHV) camshaft centre and the pushrod line of a cylinder.
local function ohvCamCenter(g: EngineGeometry.Layout): Vector3
	return Vector3.new(0, g.crankRadius + g.bore * 0.75, 0)
end

local function pushrodTop(g: EngineGeometry.Layout, d: Plan.PlanData, c: EngineGeometry.Cylinder): Vector3
	return c.axis * (g.deck + d.headHeight) - c.side * (g.bore * 0.1) + Vector3.new(0, 0, c.z)
end

-- Overhead camshaft axes of a bank (engine-local point at z = 0). DOHC cams
-- sit on their valve rows' stem lines with the base circle touching the stem
-- tips; a SOHC cam sits on the bank centreline and works both rows.
local function camAxes(ctx: Ctx, bank: EngineGeometry.Bank): { { point: Vector3, exhaust: boolean? } }
	local g, d = ctx.g, ctx.plan
	if g.cams == "DOHC" then
		local out = {}
		for _, exhaust in { false, true } do
			local axisUp, seat, stem = valveAxis(g, d, bank.axis, bank.side, exhaust)
			local point = bank.axis * (g.deck + 0.012) + bank.side * seat + axisUp * (stem + g.bore * 0.1)
			table.insert(out, { point = point, exhaust = exhaust })
		end
		return out
	elseif g.cams == "SOHC" then
		return { { point = bank.axis * (g.deck + 0.012 + d.headHeight + g.bore * 0.06), exhaust = nil } }
	end
	return {}
end

local function buildCams(sb: SlotBuild, ctx: Ctx)
	local g, d = ctx.g, ctx.plan
	sb.approach = Y
	sb.internal = true
	if g.isRotary then
		-- Porting: intake port tubes in the side plates sized by the port job.
		local id = ctx.part.id
		local size = if id:find("peripheral")
			then 0.9
			elseif id:find("bridge") then 0.75
			elseif id:find("street") then 0.6
			else 0.5
		for _, rotor in g.rotors do
			local port = d.runnerPorts[rotor.index]
			Parts.cyl(sb, port.Position - X * 0.08, X, 0.18, g.rotorRadius * 0.4 * size, L.machined, { name = "Port" })
			if id:find("bridge") then
				Parts.cyl(
					sb,
					port.Position - X * 0.08 + Y * g.rotorRadius * 0.25,
					X,
					0.18,
					g.rotorRadius * 0.22,
					L.machined,
					{ name = "BridgePort" }
				)
			end
		end
		sb.internal = false
		return
	end
	local look = finishOf(ctx, L.forged)
	local lift = ctx.part.mods and ctx.part.mods.lift or 1
	local lobeH = g.bore * (0.13 + 0.06 * math.clamp(lift - 1, 0, 1))
	if g.cams == "OHV" then
		-- Single block-mounted cam in the V valley.
		local center = ohvCamCenter(g)
		local shaft = Parts.cyl(sb, center, Z, g.length * 0.95, g.bore * 0.26, look, { name = "Camshaft" })
		Parts.mover(sb, shaft, { kind = "spin", source = "crank", center = center, axis = Z, ratio = 0.5, phase = 0 })
		for _, c in g.cylinders do
			-- Lobes lift the tappet under the pushrod.
			local push = pushrodTop(g, d, c) - Vector3.new(0, 0, c.z) - center
			for _, exhaust in { false, true } do
				local zOff = c.z + (if exhaust then 1 else -1) * g.bore * 0.18
				local dir = lobeDirection(c, exhaust, push)
				local p = center + dir * (g.bore * 0.1) + Vector3.new(0, 0, zOff)
				local lobe = Parts.box(
					sb,
					Vector3.new(g.bore * 0.22, lobeH + g.bore * 0.12, g.bore * 0.12),
					Parts.frame(p, dir, Z),
					look,
					{
						name = "Lobe",
						shadow = false,
					}
				)
				Parts.mover(sb, lobe, {
					kind = "spin",
					source = "crank",
					center = center,
					axis = Z,
					ratio = 0.5,
					phase = 0,
					cyl = c.index,
					exhaust = exhaust,
					pointAt = push.Unit,
				})
			end
		end
		-- Thrust plate at the front of the cam.
		local plate = center + Vector3.new(0, 0, -g.length * 0.475)
		for _, sx in { -1, 1 } do
			Parts.bolt(sb, plate + X * (sx * g.bore * 0.22), -Z, g.bore * 0.08, "Bolts")
		end
		sb.explode = Y * 1.2 + X * 1.0
		return
	end
	for _, bank in g.banks do
		for _, axisInfo in camAxes(ctx, bank) do
			local center = axisInfo.point + Vector3.new(0, 0, (bank.zMin + bank.zMax) / 2)
			local length = bank.zMax - bank.zMin + g.bore * 0.2
			local shaft = Parts.cyl(sb, center, Z, length, g.bore * 0.2, look, { name = "Camshaft" })
			local pivot = Vector3.new(axisInfo.point.X, axisInfo.point.Y, 0)
			Parts.mover(
				sb,
				shaft,
				{ kind = "spin", source = "crank", center = pivot, axis = Z, ratio = 0.5, phase = 0 }
			)
			for _, ci in bank.cylinders do
				local c = g.cylinders[ci]
				local kinds: { boolean } = if axisInfo.exhaust == nil
					then { false, true }
					else { axisInfo.exhaust :: boolean }
				for _, exhaust in kinds do
					-- Overhead lobes press down the stem (DOHC) or the rocker
					-- pad above the bank centreline (SOHC).
					local pointAt = if axisInfo.exhaust == nil
						then -c.axis
						else -(valveAxis(g, d, c.axis, c.side, exhaust))
					local dir = lobeDirection(c, exhaust, pointAt)
					for _, zOff in { -g.bore * 0.2, g.bore * 0.2 } do
						local p = Vector3.new(pivot.X, pivot.Y, c.z + zOff) + dir * (g.bore * 0.07)
						local lobe = Parts.box(
							sb,
							Vector3.new(g.bore * 0.2, lobeH + g.bore * 0.12, g.bore * 0.1),
							Parts.frame(p, dir, Z),
							look,
							{ name = "Lobe", shadow = false }
						)
						Parts.mover(sb, lobe, {
							kind = "spin",
							source = "crank",
							center = pivot,
							axis = Z,
							ratio = 0.5,
							phase = 0,
							cyl = c.index,
							exhaust = exhaust,
							pointAt = pointAt,
						})
					end
				end
			end
			-- Bearing caps.
			-- One cap more than cylinders: between bores and at both ends.
			for cap = 1, #bank.cylinders + 1 do
				local k = cap - 1
				local z = bank.zMin + k * (bank.zMax - bank.zMin) / #bank.cylinders
				local capCenter = Vector3.new(pivot.X, pivot.Y, z) + bank.axis * (g.bore * 0.1)
				Parts.box(
					sb,
					Vector3.new(g.bore * 0.34, g.bore * 0.1, g.bore * 0.12),
					Parts.frame(capCenter, bank.axis, Z),
					L.castAluminum,
					{ name = "CamCap", shadow = false }
				)
				-- The end caps carry the fasteners shown in the install.
				if k == 0 or k == #bank.cylinders then
					local across = bank.axis:Cross(Z).Unit
					for _, sgn in { -1, 1 } do
						local seat = capCenter + bank.axis * (g.bore * 0.05) + across * (sgn * g.bore * 0.12)
						Parts.bolt(sb, seat, bank.axis, g.bore * 0.06, "Bolts")
					end
				end
			end
		end
	end
	sb.explode = Y * 2.6
end

local function valveCounts(n: number): (number, number)
	if n >= 5 then
		return 3, 2
	elseif n == 3 then
		return 2, 1
	elseif n == 2 then
		return 1, 1
	end
	return 2, 2
end

local function buildValvetrain(sb: SlotBuild, ctx: Ctx)
	local g, d = ctx.g, ctx.plan
	sb.approach = Y
	sb.internal = true
	local id = ctx.part.id
	if g.isRotary then
		-- Apex seals ride in the rotor tips.
		local look = if id:find("ceramic") then L.machined elseif id:find("race") then L.steel else L.darkSteel
		for _, rotor in g.rotors do
			for k = 0, 2 do
				local a = k * TAU / 3
				local p = Vector3.new(math.sin(a), math.cos(a), 0) * (g.rotorRadius * 0.97)
				local off = CFrame.new(p)
				local seal = Parts.box(
					sb,
					Vector3.new(0.02, 0.03, g.rotorWidth),
					off,
					look,
					{ name = "ApexSeal", shadow = false }
				)
				Parts.mover(sb, seal, { kind = "rotor", rotor = rotor.index, offset = off })
			end
		end
		return
	end
	local springLook = if id:find("race")
		then L.yellow
		elseif id:find("uprated") or id:find("dual") then L.blue
		else L.steel
	local retainerLook = if id:find("ti") or id:find("race") then L.titanium else L.steel
	local nIn, nEx = valveCounts(g.valvesPerCylinder)
	local b = g.bore
	local liftScale = (ctx.part.mods and ctx.part.mods.liftMult) or 1
	for _, c in g.cylinders do
		for _, exhaust in { false, true } do
			local count = if exhaust then nEx else nIn
			local headD = b * (if exhaust then 0.3 else 0.35) * (if count >= 3 then 0.85 else 1)
			local axisUp, seatOffset, stemLength = valveAxis(g, d, c.axis, c.side, exhaust)
			for k = 1, count do
				local zOff = if count == 1 then 0 else ((k - 1) / (count - 1) - 0.5) * b * 0.46
				local seat = c.axis * (g.deck + 0.012) + c.side * seatOffset + Vector3.new(0, 0, c.z + zOff)
				local liftAmount = headD * 0.26 * liftScale
				local function attach(part: BasePart)
					Parts.mover(sb, part, {
						kind = "valve",
						cyl = c.index,
						exhaust = exhaust,
						dir = -axisUp,
						lift = liftAmount,
					})
				end
				attach(
					Parts.cyl(
						sb,
						seat + axisUp * 0.006,
						axisUp,
						0.012,
						headD,
						L.steel,
						{ name = "ValveHead", shadow = false }
					)
				)
				attach(Parts.cyl(sb, seat + axisUp * (stemLength / 2), axisUp, stemLength, b * 0.06, L.steel, {
					name = "Stem",
					shadow = false,
				}))
				attach(Parts.cyl(sb, seat + axisUp * (stemLength * 0.97), axisUp, b * 0.04, b * 0.2, retainerLook, {
					name = "Retainer",
					shadow = false,
				}))
				-- Springs stay in place (they compress against the head).
				Parts.cyl(sb, seat + axisUp * (stemLength * 0.78), axisUp, stemLength * 0.32, b * 0.17, springLook, {
					name = "Spring",
					shadow = false,
				})
			end
		end
	end
	if g.cams == "OHV" then
		-- Pushrods and rockers above each bank.
		for _, c in g.cylinders do
			local top = c.axis * (g.deck + d.headHeight) + Vector3.new(0, 0, c.z)
			local camPoint = ohvCamCenter(g) + Vector3.new(0, 0, c.z)
			Parts.pipe(sb, { camPoint, pushrodTop(g, d, c) }, b * 0.05, L.steel, { name = "Pushrod", shadow = false })
			Parts.box(
				sb,
				Vector3.new(b * 0.5, b * 0.08, b * 0.1),
				Parts.frame(top + c.axis * b * 0.04, c.axis, Z),
				L.forged,
				{
					name = "Rocker",
					shadow = false,
				}
			)
		end
	end
	sb.explode = Y * 3.3
end

--------------------------------------------------------------------------------
-- Timing, covers, lubrication
--------------------------------------------------------------------------------

local function coverLook(ctx: Ctx): any
	local visual = ctx.engine.visual or {}
	local color = paintColor(visual.coverColor)
	local base = if visual.coverStyle == "Crinkle" then L.graphite else L.castAluminum
	if visual.coverColor == "Carbon" then
		return L.carbon
	end
	return tinted(base, color)
end

local function buildTiming(sb: SlotBuild, ctx: Ctx)
	local g, d = ctx.g, ctx.plan
	sb.approach = -Z
	local id = ctx.part.id
	if g.isRotary then
		-- Oil metering pump and its lines on the front cover.
		local pumpPos = Vector3.new(-d.housingHalfX * 0.4, d.housingHalfY * 0.75, g.zFront - 0.12)
		local look = if id:find("electronic") then L.billet else L.castAluminum
		Parts.box(sb, Vector3.new(0.22, 0.16, 0.18), CFrame.new(pumpPos), look, { name = "OilMeteringPump" })
		Parts.pipe(
			sb,
			{ pumpPos + X * 0.11, pumpPos + X * 0.4, Vector3.new(d.housingHalfX * 0.2, d.housingHalfY, g.zFront + 0.2) },
			0.025,
			L.braided,
			{ name = "MeterLine", shadow = false }
		)
		Parts.splitBox(
			sb,
			Vector3.new(d.housingHalfX * 2.1, d.housingHalfY * 2.0, 0.06),
			Vector3.new(0, 0, g.zFront - 0.04),
			L.castAluminum,
			{ name = "FrontCover", paint = "ValveCover" }
		)
		for _, sx in { -1, 1 } do
			for _, sy in { -1, 1 } do
				Parts.bolt(
					sb,
					Vector3.new(sx * d.housingHalfX * 0.85, sy * d.housingHalfY * 0.85, g.zFront - 0.07),
					-Z,
					0.05,
					"Bolts"
				)
			end
		end
		sb.explode = -Z * 1.2
		return
	end
	local b = g.bore
	local drive = ctx.engine.timingDrive
	if id == "timing_gear" then
		drive = "Gear"
	elseif id == "timing_race_belt" then
		drive = "Belt"
	end
	local driveLook = if drive == "Belt" then L.rubber elseif drive == "Gear" then L.billet else L.darkSteel
	local z = d.timingZ
	local crankSprocketD = b * 0.5
	local crankPos = Vector3.new(0, 0, z)
	local sprocket = Parts.cyl(sb, crankPos, Z, 0.05, crankSprocketD, L.steel, { name = "CrankSprocket" })
	Parts.mover(sb, sprocket, { kind = "spin", source = "crank", center = Vector3.zero, axis = Z, ratio = 1 })
	local camPoints = {}
	for _, bank in g.banks do
		for _, info in camAxes(ctx, bank) do
			table.insert(camPoints, info.point)
		end
	end
	if g.cams == "OHV" then
		table.insert(camPoints, ohvCamCenter(g))
	end
	-- Cam sprockets are twice the crank sprocket (half speed), shrunk where
	-- neighbouring cams sit closer than that.
	local camSprocketD = crankSprocketD * 2
	for i = 1, #camPoints do
		for j = i + 1, #camPoints do
			local gap = (
				Vector3.new(camPoints[i].X, camPoints[i].Y, 0) - Vector3.new(camPoints[j].X, camPoints[j].Y, 0)
			).Magnitude
			camSprocketD = math.min(camSprocketD, gap * 0.94)
		end
	end
	for _, p in camPoints do
		local pos = Vector3.new(p.X, p.Y, z)
		local cam = Parts.cyl(sb, pos, Z, 0.05, camSprocketD, L.steel, { name = "CamSprocket" })
		Parts.mover(
			sb,
			cam,
			{ kind = "spin", source = "crank", center = Vector3.new(p.X, p.Y, 0), axis = Z, ratio = 0.5 }
		)
		-- Spokes make the rotation visible.
		local spoke =
			Parts.box(sb, Vector3.new(camSprocketD * 0.85, b * 0.06, 0.02), CFrame.new(pos - Z * 0.03), L.darkSteel, {
				name = "Spoke",
				shadow = false,
			})
		Parts.mover(
			sb,
			spoke,
			{ kind = "spin", source = "crank", center = Vector3.new(p.X, p.Y, 0), axis = Z, ratio = 0.5 }
		)
		if drive == "Gear" then
			local mid = (crankPos + pos) / 2
			local idlerD = (pos - crankPos).Magnitude * 0.55
			local idler = Parts.cyl(sb, mid, Z, 0.05, idlerD, L.billet, { name = "Idler" })
			-- Meshes with the crank gear, so it turns the other way.
			Parts.mover(sb, idler, {
				kind = "spin",
				source = "crank",
				center = Vector3.new(mid.X, mid.Y, 0),
				axis = Z,
				ratio = -crankSprocketD / idlerD,
			})
		else
			-- Belt / chain runs on both sides of the sprockets.
			local dir = (pos - crankPos).Unit
			local perp = Vector3.new(-dir.Y, dir.X, 0)
			for _, sgn in { -1, 1 } do
				local a = crankPos + perp * (sgn * crankSprocketD / 2)
				local c2 = pos + perp * (sgn * camSprocketD / 2)
				Parts.pipe(
					sb,
					{ a, c2 },
					b * 0.05,
					driveLook,
					{ name = if drive == "Belt" then "Belt" else "Chain", shadow = false }
				)
			end
		end
	end
	-- Timing cover over the front, and valve covers on every head.
	local frontHeight = d.yTop - d.blockBottom
	Parts.splitBox(
		sb,
		Vector3.new(g.crankcaseWidth * 0.95, frontHeight * 0.92, 0.05),
		Vector3.new(0, (d.yTop + d.blockBottom) / 2 - frontHeight * 0.03, d.coverZ),
		L.castAluminum,
		{ name = "TimingCover", paint = "ValveCover" }
	)
	local style = ctx.engine.visual and ctx.engine.visual.coverStyle or "Smooth"
	local look = coverLook(ctx)
	local accent = paintColor(ctx.engine.visual and ctx.engine.visual.accent)
	for _, bank in g.banks do
		local along0 = g.deck + 0.012 + d.headHeight
		local center, cf, length = headBox(ctx, bank, along0, d.coverHeight)
		local size = Vector3.new(d.headWidth * 0.9, d.coverHeight, length)
		local coverParts
		if #g.banks == 1 and bank.phi == 0 then
			coverParts = Parts.splitBox(sb, size, center, look, { name = "ValveCover", paint = "ValveCover" })
		else
			coverParts = {
				Parts.box(sb, size, cf, look, { name = "ValveCover", paint = "ValveCover", cut = center.X > 0 }),
			}
		end
		if style == "Ribbed" or style == "DieselCover" then
			for k = 1, 5 do
				local zRib = bank.zMin + k * (bank.zMax - bank.zMin) / 6
				local p = bank.axis * (along0 + d.coverHeight + 0.008) + Vector3.new(0, 0, zRib)
				Parts.box(sb, Vector3.new(d.headWidth * 0.7, 0.016, 0.03), Parts.frame(p, bank.axis, Z), look, {
					name = "Rib",
					paint = "ValveCover",
					cut = #g.banks == 2 and p.X > 0,
					shadow = false,
				})
			end
		end
		-- Oil filler cap and an accent strip.
		local capPos = bank.axis * (along0 + d.coverHeight + 0.02)
			+ bank.side * (d.headWidth * 0.22)
			+ Vector3.new(0, 0, bank.zMin + (bank.zMax - bank.zMin) * 0.2)
		Parts.cyl(
			sb,
			capPos,
			bank.axis,
			0.04,
			b * 0.32,
			tinted(L.plastic, accent),
			{ name = "FillerCap", shadow = false }
		)
		local label = ctx.engine.visual and ctx.engine.visual.label
		if label and bank.index == #g.banks then
			local strip = Parts.box(
				sb,
				Vector3.new(d.headWidth * 0.34, 0.004, math.min(length * 0.55, 1.4)),
				Parts.frame(
					bank.axis * (along0 + d.coverHeight + 0.002)
						- bank.side * (d.headWidth * 0.12)
						+ Vector3.new(0, 0, (bank.zMin + bank.zMax) / 2),
					bank.axis,
					Z
				),
				tinted(L.plastic, accent),
				{ name = "Badge", shadow = false }
			)
			Parts.label(strip, Enum.NormalId.Top, label, Color3.fromRGB(240, 240, 240))
		end
		for _, part in coverParts do
			part:SetAttribute("Cover", true)
		end
		-- Cover bolts (perimeter).
		for _, sgn in { -1, 1 } do
			for _, frac in { 0.15, 0.5, 0.85 } do
				local seat = bank.axis * (along0 + d.coverHeight)
					+ bank.side * (sgn * d.headWidth * 0.4)
					+ Vector3.new(0, 0, bank.zMin + (bank.zMax - bank.zMin) * frac)
				Parts.bolt(sb, seat, bank.axis, b * 0.1, "Bolts")
			end
		end
	end
	for _, sx in { -1, 1 } do
		for _, frac in { 0.1, 0.5, 0.9 } do
			local y = d.blockBottom + (d.yTop - d.blockBottom) * frac
			Parts.bolt(sb, Vector3.new(sx * g.crankcaseWidth * 0.42, y, d.coverZ - 0.025), -Z, b * 0.1, "Bolts")
		end
	end
	sb.explode = -Z * 1.0 + Y * 1.8
end

local function buildLubrication(sb: SlotBuild, ctx: Ctx)
	local g, d = ctx.g, ctx.plan
	sb.approach = -Y
	local id = ctx.part.id
	local width = if g.isRotary then d.housingHalfX * 2 else g.crankcaseWidth
	local panLook = if id == "oil_drysump" then L.billet else L.castAluminum
	local panCenter = Vector3.new(0, d.blockBottom - d.panDepth / 2, 0)
	Parts.splitBox(sb, Vector3.new(width * 0.96, d.panDepth, g.length * 0.94), panCenter, panLook, { name = "OilPan" })
	-- Sump bowl at the rear.
	if id ~= "oil_drysump" then
		Parts.splitBox(
			sb,
			Vector3.new(width * 0.7, d.panDepth * 0.5, g.length * 0.4),
			Vector3.new(0, d.blockBottom - d.panDepth * 1.2, g.length * 0.22),
			panLook,
			{ name = "Sump" }
		)
		Parts.cyl(sb, Vector3.new(0, d.blockBottom - d.panDepth * 1.45, g.length * 0.3), Y, 0.04, 0.08, L.steel, {
			name = "DrainPlug",
			shadow = false,
		})
	end
	-- Oil filter on the intake side.
	local filterPos = Vector3.new(-width / 2 - 0.12, d.blockBottom + 0.12, g.length * 0.15)
	Parts.cyl(sb, filterPos, -X, 0.22, 0.2, if id == "oil_highvolume" then L.blue else L.red, { name = "OilFilter" })
	if id == "oil_cooler" or id == "oil_drysump" then
		-- Oil cooler stacked in front of the radiator, with braided lines.
		local cooler = d.radiatorCenter + Vector3.new(0, -d.radiatorSize.Y * 0.62, -0.1)
		Parts.box(
			sb,
			Vector3.new(d.radiatorSize.X * 0.55, 0.16, 0.06),
			CFrame.new(cooler),
			L.radiatorCore,
			{ name = "OilCooler" }
		)
		Parts.pipe(
			sb,
			{ filterPos - X * 0.1, filterPos - X * 0.1 - Z * 0.2, cooler + Vector3.new(-0.3, 0, 0.05) },
			0.035,
			L.braided,
			{
				name = "OilLine",
				shadow = false,
			}
		)
	end
	if id == "oil_drysump" then
		-- External stage pump and a tank.
		local pump = Vector3.new(-width / 2 - 0.1, d.blockBottom - 0.05, -g.length * 0.2)
		Parts.cyl(sb, pump, Z, g.length * 0.4, 0.16, L.billet, { name = "ScavengePump" })
		local tank = Vector3.new(d.xMin - 0.35, 0.2, g.zRear - 0.4)
		Parts.cyl(sb, tank, Y, 0.9, 0.3, L.billet, { name = "OilTank" })
		Parts.pipe(sb, { pump - X * 0.08, pump - X * 0.25, tank - Y * 0.45 - X * 0.0 }, 0.04, L.braided, {
			name = "OilLine",
			shadow = false,
		})
	end
	-- Pan bolts.
	for _, sx in { -1, 1 } do
		for _, frac in { -0.4, 0, 0.4 } do
			Parts.bolt(
				sb,
				Vector3.new(sx * width * 0.44, d.blockBottom - 0.015, g.length * frac),
				-Y,
				g.bore * 0.09,
				"Bolts"
			)
		end
	end
	sb.explode = -Y * 2.6
end

--------------------------------------------------------------------------------
-- Intake, fuel, ignition, ECU
--------------------------------------------------------------------------------

local function buildIntake(sb: SlotBuild, ctx: Ctx)
	local g, d = ctx.g, ctx.plan
	local look = Parts.finishLook(ctx.part.visual and ctx.part.visual.finish, L.castAluminum)
	sb.approach = if g.architecture == "Inline" or g.isRotary then -X else Y
	local runnerD = g.bore * (if g.isRotary then 0.36 else 0.42)
	local count = if g.isRotary then #g.rotors else #g.cylinders
	if d.itb then
		-- Individual throttle bodies: short runner, butterfly housing, bell.
		for i = 1, count do
			local port = d.runnerPorts[i]
			local out = port.LookVector
			local tbPos = port.Position + out * (g.bore * 0.55)
			Parts.pipe(sb, { port.Position, tbPos }, runnerD, look, { name = "Runner", paint = "Intake" })
			Parts.cyl(sb, tbPos + out * 0.05, out, 0.12, runnerD * 1.25, L.machined, { name = "ThrottleBody" })
			local plate = Parts.cyl(
				sb,
				tbPos + out * 0.05,
				Y,
				0.004,
				runnerD * 0.95,
				L.steel,
				{ name = "Butterfly", shadow = false }
			)
			Parts.mover(sb, plate, {
				kind = "channel",
				channel = "throttle",
				center = tbPos + out * 0.05,
				axis = Z,
				angle = math.rad(85),
			})
			Parts.anchor(sb, "ITB" .. i, CFrame.lookAt(tbPos + out * 0.11, tbPos + out))
		end
		Parts.flangeBolts(sb, d.runnerPorts, runnerD * 0.72, g.bore * 0.09, "Bolts")
		-- Linkage bar.
		local first = d.runnerPorts[1].Position + d.runnerPorts[1].LookVector * (g.bore * 0.7)
		local last = d.runnerPorts[count].Position + d.runnerPorts[count].LookVector * (g.bore * 0.7)
		Parts.pipe(sb, { first + Y * 0.08, last + Y * 0.08 }, 0.025, L.steel, { name = "Linkage", shadow = false })
		sb.explode = -X * 1.4 + Y * 0.4
		return
	end
	-- Plenum with runners to every port and a throttle body at the front.
	local plenum = Parts.box(sb, d.plenumSize, CFrame.new(d.plenumCenter), look, { name = "Plenum", paint = "Intake" })
	plenum:SetAttribute("Cut", d.plenumCenter.X > 0.05)
	for i = 1, count do
		local port = d.runnerPorts[i]
		local out = port.LookVector
		local mid = port.Position + out * (g.bore * 0.35)
		local entry = Vector3.new(d.plenumCenter.X, d.plenumCenter.Y - d.plenumSize.Y * 0.2, port.Position.Z)
		Parts.pipe(sb, { port.Position, mid, entry }, runnerD, look, { name = "Runner", paint = "Intake" })
	end
	Parts.flangeBolts(sb, d.runnerPorts, runnerD * 0.72, g.bore * 0.09, "Bolts")
	local throttle = d.throttle
	-- Throttle body (or charge inlet) flange.
	Parts.boltCircle(sb, throttle.Position, throttle.LookVector, g.bore * 0.38, 4, 0.035, "Bolts", math.pi / 4)
	if not g.isDiesel then
		Parts.cyl(
			sb,
			throttle.Position + throttle.LookVector * -0.08,
			Z,
			0.18,
			g.bore * 0.62,
			L.machined,
			{ name = "ThrottleBody" }
		)
		local plate = Parts.cyl(sb, throttle.Position - throttle.LookVector * 0.08, Y, 0.004, g.bore * 0.55, L.steel, {
			name = "Butterfly",
			shadow = false,
		})
		Parts.mover(sb, plate, {
			kind = "channel",
			channel = "throttle",
			center = throttle.Position - throttle.LookVector * 0.08,
			axis = X,
			angle = math.rad(85),
		})
	else
		Parts.cyl(
			sb,
			throttle.Position - throttle.LookVector * 0.05,
			Z,
			0.12,
			g.bore * 0.6,
			look,
			{ name = "ChargeInlet" }
		)
	end
	Parts.anchor(sb, "Throttle", throttle)
	sb.explode = (if g.architecture == "Inline" or g.isRotary then -X * 1.4 else Y * 1.2) + Y * 0.6
end

local function filterAt(sb: SlotBuild, mouth: CFrame, diameter: number, kind: string, scale: number)
	local out = mouth.LookVector
	if kind == "Box" then
		local center = mouth.Position + out * (0.35 * scale)
		Parts.box(sb, Vector3.new(0.5 * scale, 0.32 * scale, 0.55 * scale), Parts.frame(center, Y, out), L.plastic, {
			name = "Airbox",
		})
		Parts.box(
			sb,
			Vector3.new(0.48 * scale, 0.03, 0.5 * scale),
			Parts.frame(center + Y * 0.17 * scale, Y, out),
			L.greyPlastic,
			{
				name = "AirboxLid",
				shadow = false,
			}
		)
		return center + out * 0.28 * scale
	elseif kind == "Stack" then
		Parts.cyl(sb, mouth.Position + out * 0.08, out, 0.16, diameter * 1.1, L.polished, { name = "VelocityStack" })
		Parts.cyl(
			sb,
			mouth.Position + out * 0.17,
			out,
			0.03,
			diameter * 1.6,
			L.polished,
			{ name = "StackLip", shadow = false }
		)
		return mouth.Position + out * 0.18
	end
	-- Cone filter: stacked rings narrowing toward the end cap.
	local look = if kind == "ConeBlack" then L.filterBlack else L.filterRed
	local length = 0.36 * scale
	for k = 0, 3 do
		local t = k / 4
		Parts.cyl(
			sb,
			mouth.Position + out * (length * (t + 0.125)),
			out,
			length / 4,
			diameter * (1.5 - 0.35 * t),
			look,
			{
				name = "Filter",
				shadow = false,
			}
		)
	end
	Parts.cyl(
		sb,
		mouth.Position + out * (length + 0.01),
		out,
		0.02,
		diameter * 1.15,
		L.machined,
		{ name = "FilterCap" }
	)
	return mouth.Position + out * length
end

local function buildAirIntake(sb: SlotBuild, ctx: Ctx)
	local g, d = ctx.g, ctx.plan
	sb.approach = -Z
	local id = ctx.part.id
	local kind = if id == "air_stacks"
		then "Stack"
		elseif id == "air_cone" then "Cone"
		elseif id == "air_cai" then "ConeBlack"
		else "Box"
	local tubeLook = if id == "air_stock" then L.plastic else L.polished
	local mouths = {}
	if d.itb then
		local count = if g.isRotary then #g.rotors else #g.cylinders
		for i = 1, count do
			local port = d.runnerPorts[i]
			local out = port.LookVector
			local tb = port.Position + out * (g.bore * 0.55 + 0.11)
			local mouth = CFrame.lookAt(tb, tb + out)
			local f = filterAt(sb, mouth, g.bore * 0.42, if kind == "Box" then "Cone" else kind, 0.5)
			table.insert(mouths, f)
			if i == 1 or i == count then
				Parts.clamp(sb, tb + out * 0.02, out, g.bore * 0.46)
			end
		end
	elseif #d.turbos > 0 then
		for _, t in d.turbos do
			if t.role ~= "HP" then
				local inlet = t.compIn
				local tubeEnd = inlet.Position + inlet.LookVector * 0.25
				Parts.pipe(sb, { inlet.Position, tubeEnd }, t.size * 0.55, L.rubber, { name = "Coupler" })
				Parts.clamp(sb, inlet.Position + inlet.LookVector * 0.05, inlet.LookVector, t.size * 0.55)
				local f = filterAt(
					sb,
					CFrame.lookAt(tubeEnd, tubeEnd + inlet.LookVector),
					t.size * 0.5,
					if kind == "Stack" then "Cone" else kind,
					1
				)
				table.insert(mouths, f)
			end
		end
	else
		local throttle = d.throttle
		local start = throttle.Position
		local points = { start, start + throttle.LookVector * 0.25 }
		local diameter = g.bore * 0.62
		Parts.clamp(sb, start + throttle.LookVector * 0.05, throttle.LookVector, diameter)
		if kind == "ConeBlack" then
			-- Cold-air intake drops low and forward, away from engine heat.
			local low = Vector3.new(start.X - 0.2, d.blockBottom, d.pulleyZ - 0.6)
			table.insert(points, Vector3.new(start.X - 0.2, start.Y, low.Z + 0.3))
			table.insert(points, low + Z * 0.3)
			table.insert(points, low)
			Parts.pipe(sb, points, diameter, tubeLook, { name = "IntakeTube" })
			table.insert(mouths, filterAt(sb, CFrame.lookAt(low, low - Z), diameter, kind, 1))
		elseif kind == "Box" then
			local boxMouth = start + throttle.LookVector * 0.5
			table.insert(points, boxMouth)
			Parts.pipe(
				sb,
				points,
				diameter,
				if id == "air_panel" then L.polished else L.rubber,
				{ name = "IntakeTube" }
			)
			table.insert(
				mouths,
				filterAt(sb, CFrame.lookAt(boxMouth, boxMouth + throttle.LookVector), diameter, "Box", 1)
			)
			if id == "air_panel" then
				Parts.box(
					sb,
					Vector3.new(0.4, 0.02, 0.4),
					CFrame.new(boxMouth + throttle.LookVector * 0.35 + Y * 0.17),
					L.filterRed,
					{
						name = "PanelFilter",
						shadow = false,
					}
				)
			end
		else
			local tip = start + throttle.LookVector * 0.12
			Parts.pipe(sb, { start, tip }, diameter, L.rubber, { name = "Coupler" })
			table.insert(mouths, filterAt(sb, CFrame.lookAt(tip, tip + throttle.LookVector), diameter, kind, 1))
		end
	end
	for i, p in mouths do
		Parts.anchor(sb, "IntakeMouth" .. i, CFrame.new(p))
	end
	if mouths[1] then
		Parts.anchor(sb, "Intake", CFrame.new(mouths[1]))
	end
	sb.explode = -X * 1.6 - Z * 1.0
end

local function buildFuel(sb: SlotBuild, ctx: Ctx)
	local g, d = ctx.g, ctx.plan
	local id = ctx.part.id
	sb.approach = if g.architecture == "Inline" then -X else Y
	local railLook = if id == "fuel_stock" or id == "dfuel_stock" then L.steel else L.red
	local lineLook = if id == "fuel_stock" or id == "dfuel_stock" then L.rubber else L.braided
	if g.isDiesel then
		-- Common rail with a high-pressure pump and a line to every injector.
		for _, bank in g.banks do
			local top = g.deck + d.headHeight + d.coverHeight
			local railPos = bank.axis * (top + 0.1) - bank.side * (d.headWidth * 0.32)
			local railCenter = railPos + Vector3.new(0, 0, (bank.zMin + bank.zMax) / 2)
			Parts.cyl(sb, railCenter, Z, bank.zMax - bank.zMin, g.bore * 0.18, railLook, { name = "CommonRail" })
			for _, ci in bank.cylinders do
				local c = g.cylinders[ci]
				local inj = c.axis * (top + 0.04) + Vector3.new(0, 0, c.z)
				Parts.cyl(sb, inj, c.axis, 0.2, g.bore * 0.12, L.machined, { name = "Injector" })
				Parts.pipe(sb, { Vector3.new(railPos.X, railPos.Y, c.z), inj + c.axis * 0.1 }, 0.02, L.steel, {
					name = "InjectorLine",
					shadow = false,
				})
			end
		end
		local pump = Vector3.new(d.xMin - 0.1, g.deck * 0.3, g.zFront + 0.3)
		Parts.cyl(sb, pump, Z, 0.32, 0.22, L.castAluminum, { name = "HighPressurePump" })
		Parts.boltCircle(sb, pump - Z * 0.17, -Z, 0.08, 3, 0.03, "Bolts")
		for _, bank in g.banks do
			local top = g.deck + d.headHeight + d.coverHeight
			local railPos = bank.axis * (top + 0.1) - bank.side * (d.headWidth * 0.32)
			for _, t in { 0.2, 0.8 } do
				local z = bank.zMin + (bank.zMax - bank.zMin) * t
				Parts.bolt(sb, railPos + bank.axis * (g.bore * 0.09) + Vector3.new(0, 0, z), bank.axis, 0.03, "Bolts")
			end
		end
		sb.explode = Y * 1.3 - X * 0.8
		return
	end
	local count = if g.isRotary then #g.rotors else #g.cylinders
	local cc = ctx.part.mods.injectorCc
	local injScale = if type(cc) == "number" then math.clamp(cc / 600, 0.8, 1.6) else 1
	local injPositions = {}
	for i = 1, count do
		local port = d.runnerPorts[i]
		local out = port.LookVector
		local p = port.Position + out * (g.bore * 0.3) + Y * (g.bore * 0.22)
		injPositions[i] = p
		Parts.cyl(
			sb,
			p,
			Y + out * 0.3,
			g.bore * 0.32 * injScale,
			g.bore * 0.1 * injScale,
			if id == "fuel_stock" then L.plastic else L.blue,
			{
				name = "Injector",
				shadow = false,
			}
		)
	end
	local first, last = injPositions[1], injPositions[count]
	local railY = first.Y + g.bore * 0.18
	local railA = Vector3.new(first.X, railY, math.min(first.Z, last.Z) - 0.08)
	local railB = Vector3.new(first.X, railY, math.max(first.Z, last.Z) + 0.08)
	Parts.pipe(sb, { railA, railB }, g.bore * 0.14, railLook, { name = "FuelRail" })
	for _, t in { 0.2, 0.8 } do
		Parts.bolt(sb, railA:Lerp(railB, t) + Y * (g.bore * 0.07), Y, 0.03, "Bolts")
	end
	if g.architecture ~= "Inline" and not g.isRotary and count > 1 then
		-- Second bank rail for V/boxer engines.
		local other = injPositions[g.banks[2].cylinders[1]]
		if other then
			local a2, b2 = Vector3.new(other.X, railY, railA.Z), Vector3.new(other.X, railY, railB.Z)
			Parts.pipe(sb, { a2, b2 }, g.bore * 0.14, railLook, { name = "FuelRail" })
			for _, t in { 0.2, 0.8 } do
				Parts.bolt(sb, a2:Lerp(b2, t) + Y * (g.bore * 0.07), Y, 0.03, "Bolts")
			end
		end
	end
	local regulator = railB + Z * 0.1
	Parts.cyl(sb, regulator, Z, 0.1, g.bore * 0.26, L.machined, { name = "Regulator" })
	Parts.pipe(
		sb,
		{ regulator + Z * 0.05, regulator + Z * 0.3, Vector3.new(regulator.X, d.blockBottom, regulator.Z + 0.3) },
		0.03,
		lineLook,
		{
			name = "FuelLine",
			shadow = false,
		}
	)
	sb.explode = (if g.architecture == "Inline" then -X * 1.0 else Vector3.zero) + Y * 1.1
end

local function buildIgnition(sb: SlotBuild, ctx: Ctx)
	local g, d = ctx.g, ctx.plan
	local id = ctx.part.id
	sb.approach = Y
	if g.isDiesel then
		-- Glow plugs on the intake side with a bus bar (grid heater adds an intake heater).
		for _, c in g.cylinders do
			local p = c.axis * (g.deck + d.headHeight * 0.4)
				- c.side * (d.headWidth / 2 + 0.03)
				+ Vector3.new(0, 0, c.z + g.bore * 0.25)
			local plug = Parts.cyl(sb, p, -c.side, 0.08, 0.05, L.machined, { name = "GlowPlug", shadow = false })
			Parts.fastener(sb, { plug }, -c.side, 0.08)
		end
		local bank = g.banks[1]
		local busY = bank.axis * (g.deck + d.headHeight * 0.4) - bank.side * (d.headWidth / 2 + 0.08)
		Parts.pipe(sb, { busY + Vector3.new(0, 0, bank.zMin), busY + Vector3.new(0, 0, bank.zMax) }, 0.02, L.copper, {
			name = "BusBar",
			shadow = false,
		})
		if id == "glow_grid" then
			Parts.box(
				sb,
				Vector3.new(0.3, 0.1, 0.24),
				CFrame.new(d.throttle.Position + d.throttle.LookVector * 0.15),
				L.machined,
				{
					name = "GridHeater",
				}
			)
		end
		sb.explode = Y * 1.0 - X * 1.2
		return
	end
	local coilLook = if id == "ign_race"
		then L.yellow
		elseif id == "ign_cold" then L.blue
		elseif id == "ign_perf" then L.red
		else L.plastic
	if g.isRotary then
		for _, rotor in g.rotors do
			for _, dy in { -0.18, 0.18 } do
				local p = Vector3.new(d.housingHalfX + 0.06, dy * d.housingHalfY * 2, rotor.z)
				local plug =
					Parts.cyl(sb, p, X, 0.14, 0.07, L.machined, { name = "SparkPlug", shadow = false, cut = true })
				Parts.fastener(sb, { plug }, X, 0.1)
				Parts.box(
					sb,
					Vector3.new(0.12, 0.1, 0.1),
					CFrame.new(p + X * 0.12),
					coilLook,
					{ name = "Coil", cut = true }
				)
			end
		end
		sb.explode = X * 1.2
		return
	end
	local top = g.deck + d.headHeight + d.coverHeight
	for _, c in g.cylinders do
		local base = c.axis * top + Vector3.new(0, 0, c.z)
		Parts.cyl(
			sb,
			base + c.axis * 0.07,
			c.axis,
			0.18,
			g.bore * 0.22,
			coilLook,
			{ name = "Coil", cut = #g.banks == 2 and base.X > 0 }
		)
		Parts.box(
			sb,
			Vector3.new(g.bore * 0.2, g.bore * 0.12, g.bore * 0.3),
			Parts.frame(base + c.axis * 0.17, c.axis, Z),
			L.plastic,
			{
				name = "Connector",
				shadow = false,
			}
		)
		-- Hold-down bolt on the coil's tab.
		Parts.bolt(sb, base + Vector3.new(0, 0, g.bore * 0.24), c.axis, 0.03, "Bolts")
	end
	sb.explode = Y * 3.4
end

local function buildEcu(sb: SlotBuild, ctx: Ctx)
	local d = ctx.plan
	local id = ctx.part.id
	sb.approach = -X
	local center = d.ecuCenter
	local bodyLook = if id == "ecu_race" then L.carbon elseif id == "ecu_standalone" then L.red else L.castAluminum
	local size = if id == "ecu_race" then Vector3.new(0.12, 0.5, 0.62) else Vector3.new(0.1, 0.42, 0.52)
	Parts.box(sb, size, CFrame.new(center), bodyLook, { name = "EcuCase" })
	Parts.box(
		sb,
		Vector3.new(0.04, size.Y * 0.6, 0.08),
		CFrame.new(center + X * 0.06 + Z * (size.Z / 2 - 0.08)),
		L.plastic,
		{
			name = "Connector",
			shadow = false,
		}
	)
	if id == "ecu_piggyback" then
		Parts.box(sb, Vector3.new(0.08, 0.22, 0.26), CFrame.new(center - Y * 0.35), L.blue, { name = "Piggyback" })
	elseif id == "ecu_race" then
		local screen =
			Parts.box(sb, Vector3.new(0.01, 0.2, 0.3), CFrame.new(center - X * 0.065), L.plastic, { name = "Display" })
		screen.Material = Enum.Material.Neon
		screen.Color = Color3.fromRGB(40, 180, 255)
	end
	-- Bracket to the block and the harness running forward.
	local bracket = center + X * 0.18 - Y * (size.Y / 2)
	Parts.box(sb, Vector3.new(0.3, 0.04, 0.3), CFrame.new(bracket), L.darkSteel, { name = "Bracket" })
	for _, corner in { { -1, -1 }, { 1, 1 }, { 1, -1 }, { -1, 1 } } do
		Parts.bolt(sb, bracket + Vector3.new(corner[1] * 0.1, 0.02, corner[2] * 0.1), Y, 0.03, "Bolts")
	end
	local harnessStart = center + X * 0.06 + Z * (size.Z / 2 - 0.08)
	local g = ctx.g
	Parts.pipe(sb, {
		harnessStart,
		harnessStart + X * 0.2,
		Vector3.new(d.xMin * 0.5, d.yTop - 0.05, g.zRear - 0.2),
		Vector3.new(d.xMin * 0.5, d.yTop - 0.05, g.zFront + 0.2),
	}, 0.05, L.plastic, { name = "Harness", shadow = false })
	sb.explode = -X * 2.2
end

--------------------------------------------------------------------------------
-- Cooling and accessory drive
--------------------------------------------------------------------------------

local function buildCooling(sb: SlotBuild, ctx: Ctx)
	local g, d = ctx.g, ctx.plan
	sb.approach = -Z
	local id = ctx.part.id
	local fanCap = ctx.part.mods.fan or 1
	local rc, rs = d.radiatorCenter, d.radiatorSize
	local tankLook = if id == "cool_race" or id == "cool_3row" then L.billet else L.plastic
	Parts.box(sb, rs, CFrame.new(rc), L.radiatorCore, { name = "RadiatorCore" })
	for _, sx in { -1, 1 } do
		Parts.box(
			sb,
			Vector3.new(0.1, rs.Y * 1.04, rs.Z * 1.2),
			CFrame.new(rc + X * (sx * (rs.X / 2 + 0.05))),
			tankLook,
			{
				name = "EndTank",
			}
		)
	end
	-- Upper mounting brackets on the end tanks.
	for _, sx in { -1, 1 } do
		Parts.bolt(sb, rc + X * (sx * (rs.X / 2 + 0.05)) + Y * (rs.Y * 0.52), Y, 0.04, "Bolts")
	end
	-- Shroud and fan(s) between the radiator and the engine.
	local fanD = math.min(rs.X, rs.Y) * 0.82
	local fanZ = rc.Z + rs.Z / 2 + 0.12
	Parts.box(sb, Vector3.new(rs.X * 0.96, rs.Y * 0.96, 0.04), CFrame.new(rc.X, rc.Y, fanZ - 0.06), L.plastic, {
		name = "Shroud",
		transparency = 0.2,
	})
	local fanCount = if fanCap >= 1.4 then 2 else 1
	for k = 1, fanCount do
		local fx = if fanCount == 1 then 0 else (k - 1.5) * rs.X * 0.48
		local hub = Vector3.new(fx, rc.Y, fanZ)
		local blades = if fanCount == 2 then fanD * 0.55 else fanD
		Parts.cyl(sb, hub, Z, 0.06, 0.1, L.plastic, { name = "FanMotor" })
		for blade = 0, 4 do
			local a = blade * TAU / 5
			local dir = Vector3.new(math.sin(a), math.cos(a), 0)
			local p = hub + dir * blades * 0.25
			local part = Parts.box(
				sb,
				Vector3.new(blades * 0.14, blades * 0.46, 0.012),
				Parts.frame(p, dir, Z) * CFrame.Angles(0, math.rad(25), 0),
				L.plastic,
				{
					name = "FanBlade",
					shadow = false,
				}
			)
			Parts.mover(
				sb,
				part,
				{ kind = "spin", source = "fan", center = Vector3.new(fx, rc.Y, 0), axis = Z, ratio = 1 }
			)
		end
	end
	Parts.anchor(sb, "Fan", CFrame.new(rc.X, rc.Y, fanZ))
	-- Radiator support legs to the floor.
	for _, sx in { -1, 1 } do
		local top = rc + X * (sx * rs.X * 0.4) - Y * (rs.Y / 2)
		Parts.box(
			sb,
			Vector3.new(0.08, top.Y - d.floorY, 0.08),
			CFrame.new(top.X, (top.Y + d.floorY) / 2, top.Z),
			L.darkSteel,
			{
				name = "Support",
			}
		)
	end
	-- Hoses: radiator top tank -> thermostat, bottom tank -> water pump.
	local hoseLook = if id == "cool_race" then L.blue else L.rubber
	local bank1 = g.banks[1]
	local thermo = if g.isRotary
		then Vector3.new(0, d.housingHalfY * 0.7, g.zFront - 0.1)
		else bank1.axis * (g.deck + d.headHeight * 0.55) + Vector3.new(0, 0, bank1.zMin - g.bore * 0.3)
	local topTank = rc + X * (rs.X / 2 + 0.05) + Y * (rs.Y * 0.35)
	Parts.pipe(
		sb,
		{ topTank, topTank + Z * 0.25, Vector3.new(thermo.X, thermo.Y, topTank.Z + 0.25), thermo },
		0.12,
		hoseLook,
		{
			name = "UpperHose",
		}
	)
	local pumpPos = Vector3.new(
		g.crankcaseWidth * 0.18,
		(if g.isRotary then 0 else g.crankRadius + g.bore * 0.35),
		d.pulleyZ + 0.05
	)
	local bottomTank = rc - X * (rs.X / 2 + 0.05) - Y * (rs.Y * 0.35)
	Parts.pipe(
		sb,
		{ bottomTank, bottomTank + Z * 0.3, Vector3.new(pumpPos.X, bottomTank.Y, bottomTank.Z + 0.3), pumpPos },
		0.12,
		hoseLook,
		{
			name = "LowerHose",
		}
	)
	-- Accessory drive: crank pulley, water pump pulley, alternator and the belt.
	local crankPulleyD = g.bore * (if g.isRotary then 0.9 else 1.1)
	local crankPulley =
		Parts.cyl(sb, Vector3.new(0, 0, d.pulleyZ), Z, 0.08, crankPulleyD, L.castIron, { name = "CrankPulley" })
	Parts.mover(sb, crankPulley, { kind = "spin", source = "crank", center = Vector3.zero, axis = Z, ratio = 1 })
	local mark = Parts.box(
		sb,
		Vector3.new(0.02, crankPulleyD * 0.4, 0.01),
		CFrame.new(0, crankPulleyD * 0.25, d.pulleyZ - 0.045),
		L.yellow,
		{
			name = "TimingMark",
			shadow = false,
		}
	)
	Parts.mover(sb, mark, { kind = "spin", source = "crank", center = Vector3.zero, axis = Z, ratio = 1 })
	local wpD = crankPulleyD * 0.7
	local wp =
		Parts.cyl(sb, Vector3.new(pumpPos.X, pumpPos.Y, d.pulleyZ), Z, 0.07, wpD, L.steel, { name = "WaterPumpPulley" })
	Parts.mover(sb, wp, {
		kind = "spin",
		source = "crank",
		center = Vector3.new(pumpPos.X, pumpPos.Y, 0),
		axis = Z,
		ratio = crankPulleyD / wpD,
	})
	local altPos =
		Vector3.new(-g.crankcaseWidth * 0.42, (if g.isRotary then d.housingHalfY * 0.4 else g.deck * 0.55), d.pulleyZ)
	local altD = crankPulleyD * 0.45
	Parts.cyl(sb, altPos + Z * 0.25, Z, 0.42, 0.34, L.castAluminum, { name = "Alternator" })
	local alt = Parts.cyl(sb, altPos, Z, 0.07, altD, L.steel, { name = "AlternatorPulley" })
	-- Pivot and adjuster bolts through the alternator's ears.
	Parts.bolt(sb, altPos + Z * 0.04 - Y * 0.19, -Z, 0.035, "Bolts")
	Parts.bolt(sb, altPos + Z * 0.04 + X * 0.19, -Z, 0.035, "Bolts")
	Parts.mover(sb, alt, {
		kind = "spin",
		source = "crank",
		center = Vector3.new(altPos.X, altPos.Y, 0),
		axis = Z,
		ratio = crankPulleyD / altD,
	})
	local crankP = Vector3.new(0, 0, d.pulleyZ)
	local wpP = Vector3.new(pumpPos.X, pumpPos.Y, d.pulleyZ)
	Parts.pipe(
		sb,
		{ crankP + Y * (crankPulleyD / 2), wpP + Y * (wpD / 2) },
		0.03,
		L.rubber,
		{ name = "Belt", shadow = false }
	)
	Parts.pipe(
		sb,
		{ wpP + X * (wpD / 2), altPos + X * (altD / 2) + Y * 0.02 },
		0.03,
		L.rubber,
		{ name = "Belt", shadow = false }
	)
	Parts.pipe(
		sb,
		{ altPos - Y * (altD / 2), crankP - X * (crankPulleyD / 2) },
		0.03,
		L.rubber,
		{ name = "Belt", shadow = false }
	)
	sb.explode = -Z * 1.6
end

--------------------------------------------------------------------------------
-- Exhaust and forced induction
--------------------------------------------------------------------------------

local function buildExhaustManifold(sb: SlotBuild, ctx: Ctx)
	local g, d = ctx.g, ctx.plan
	sb.approach = X
	local tubular = ctx.part.id:find("tubular") ~= nil or ctx.part.id:find("longtube") ~= nil
	local look = if tubular then L.steel else L.castIron
	local runnerD = g.bore * (if tubular then 0.36 else 0.42)
	local count = if g.isRotary then #g.rotors else #g.cylinders
	-- Each port routes to the nearest collector (bank-local for V twins).
	local function collectorFor(i: number): CFrame
		if #d.collectors == 1 then
			return d.collectors[1]
		end
		local port = d.exhaustPorts[i].Position
		local best, bestDist = d.collectors[1], math.huge
		for _, cf in d.collectors do
			local dist = (cf.Position - port).Magnitude
			if dist < bestDist then
				best, bestDist = cf, dist
			end
		end
		return best
	end
	local length = if ctx.part.id:find("longtube") then 0.55 elseif tubular then 0.35 else 0.18
	for i = 1, count do
		local port = d.exhaustPorts[i]
		local out = port.LookVector
		local col = collectorFor(i)
		local p1 = port.Position + out * (g.bore * 0.25)
		local p2 = p1 + out * length * 0.5 - Y * length
		local target = col.Position - col.LookVector * 0.06
		local points = if tubular then { port.Position, p1, p2, target } else { port.Position, p1, target }
		Parts.pipe(sb, points, runnerD, look, { name = "Primary", glow = true })
	end
	for _, col in d.collectors do
		Parts.cyl(sb, col.Position, col.LookVector, 0.1, runnerD * 1.5, look, { name = "Collector", glow = true })
	end
	Parts.flangeBolts(sb, d.exhaustPorts, runnerD * 0.72, g.bore * 0.09, "Studs")
	if #d.turbos >= 2 and d.turbos[2].role == "HP" then
		-- Inter-stage pipe: HP turbine outlet into the LP turbine inlet.
		local hp, lp = d.turbos[2], d.turbos[1]
		Parts.pipe(
			sb,
			{ hp.turbineOut.Position, hp.turbineOut.Position + hp.turbineOut.LookVector * 0.2, lp.turbineIn.Position },
			hp.size * 0.45,
			L.castIron,
			{
				name = "InterstagePipe",
				glow = true,
			}
		)
	end
	-- Heat shield over cast manifolds.
	if not tubular and not g.isRotary then
		for _, bank in g.banks do
			local p = bank.axis * (g.deck + d.headHeight * 0.4)
				+ bank.side * (d.headWidth / 2 + g.bore * 0.32)
				+ Vector3.new(0, 0, (bank.zMin + bank.zMax) / 2)
			Parts.box(
				sb,
				Vector3.new(0.02, d.headHeight * 0.8, bank.zMax - bank.zMin),
				Parts.frame(p, bank.axis, Z) * CFrame.Angles(0, 0, 0),
				L.heatShield,
				{
					name = "HeatShield",
					cut = p.X > 0.05,
				}
			)
		end
	end
	for i, col in d.collectors do
		Parts.anchor(sb, "Collector" .. i, col)
	end
	sb.explode = X * 1.3
end

local function wheel(
	sb: SlotBuild,
	center: Vector3,
	axis: Vector3,
	diameter: number,
	look: any,
	unit: number,
	name: string
)
	local hub =
		Parts.cyl(sb, center, axis, diameter * 0.25, diameter * 0.3, look, { name = name .. "Hub", shadow = false })
	Parts.mover(sb, hub, { kind = "spin", source = "turbo" .. unit, center = center, axis = axis, ratio = 1 })
	local perp = Parts.axisCFrame(center, axis)
	for blade = 0, 5 do
		local a = blade * TAU / 6
		local dir = (perp.UpVector * math.cos(a) + perp.LookVector * math.sin(a)).Unit
		local bladeCf = Parts.frame(center + dir * diameter * 0.25, dir, axis) * CFrame.Angles(0, math.rad(30), 0)
		local part = Parts.box(
			sb,
			Vector3.new(0.01, diameter * 0.42, diameter * 0.22),
			bladeCf,
			look,
			{ name = name .. "Blade", shadow = false }
		)
		Parts.mover(sb, part, { kind = "spin", source = "turbo" .. unit, center = center, axis = axis, ratio = 1 })
	end
end

local function buildTurbo(sb: SlotBuild, ctx: Ctx)
	local d = ctx.plan
	sb.approach = X
	local id = ctx.part.id
	local compressorLook = if id:find("bb") then L.billet else L.castAluminum
	for _, t in d.turbos do
		local s = t.size
		-- Turbine housing (cast iron, glows), centre housing, compressor housing.
		Parts.cyl(sb, t.turbine, t.axis, s * 0.42, s * 0.92, L.castIron, { name = "TurbineHousing", glow = true })
		Parts.ball(
			sb,
			t.turbine + (t.turbineIn.LookVector * s * 0.25),
			s * 0.5,
			L.castIron,
			{ name = "Volute", glow = true }
		)
		Parts.cyl(sb, t.center, t.axis, s * 0.36, s * 0.48, L.steel, { name = "CenterHousing" })
		Parts.cyl(
			sb,
			t.compressor,
			t.axis,
			s * 0.4,
			s * 1.02,
			compressorLook,
			{ name = "CompressorHousing", paint = "Turbo" }
		)
		Parts.cyl(sb, t.compIn.Position - t.compIn.LookVector * s * 0.08, t.axis, s * 0.18, s * 0.6, compressorLook, {
			name = "Inducer",
			paint = "Turbo",
		})
		Parts.pipe(
			sb,
			{ t.compressor, t.compOut.Position },
			s * 0.36,
			compressorLook,
			{ name = "CompressorOutlet", paint = "Turbo" }
		)
		Parts.pipe(
			sb,
			{ t.turbine, t.turbineOut.Position },
			s * 0.42,
			L.castIron,
			{ name = "TurbineOutlet", glow = true }
		)
		Parts.cyl(
			sb,
			t.turbineIn.Position,
			t.turbineIn.LookVector,
			0.04,
			s * 0.6,
			L.castIron,
			{ name = "TurbineFlange", glow = true }
		)
		-- Turbine inlet studs into the manifold flange.
		Parts.boltCircle(sb, t.turbineIn.Position, -t.turbineIn.LookVector, s * 0.34, 4, 0.04, "Studs", math.pi / 4)
		-- Spinning wheels at the inlet and outlet faces.
		wheel(sb, t.compIn.Position - t.compIn.LookVector * s * 0.15, t.axis, s * 0.5, L.billet, t.index, "Compressor")
		wheel(sb, t.turbineOut.Position + t.axis * s * 0.12, t.axis, s * 0.45, L.forged, t.index, "Turbine")
		-- Oil and coolant feed lines.
		Parts.pipe(
			sb,
			{ t.center + Y * s * 0.24, t.center + Y * s * 0.6 - X * 0.2 },
			0.025,
			L.braided,
			{ name = "OilFeed", shadow = false }
		)
		if d.diesel then
			-- Variable vane actuator.
			Parts.box(
				sb,
				Vector3.new(0.12, 0.12, 0.16),
				CFrame.new(t.turbine - Y * s * 0.55),
				L.plastic,
				{ name = "VaneActuator" }
			)
		end
		Parts.anchor(sb, "Turbo" .. t.index, CFrame.lookAt(t.compressor, t.compressor + t.axis))
		Parts.anchor(sb, "CompIn" .. t.index, t.compIn)
		Parts.anchor(sb, "TurbineOut" .. t.index, t.turbineOut)
	end
	if #d.turbos >= 2 and d.turbos[2].role == "HP" then
		local lp, hp = d.turbos[1], d.turbos[2]
		-- LP compressor feeds the HP compressor.
		Parts.pipe(
			sb,
			{
				lp.compOut.Position,
				lp.compOut.Position + Y * 0.1,
				hp.compIn.Position + hp.compIn.LookVector * 0.25,
				hp.compIn.Position,
			},
			lp.size * 0.35,
			L.polished,
			{
				name = "InterstageCharge",
			}
		)
	end
	sb.explode = X * 2.3 + Y * 0.4
end

-- Charge piping route between two flanges with a margin out of each.
local function route(a: CFrame, b: CFrame, margin: number): { Vector3 }
	local pa = a.Position
	local pb = b.Position
	local p1 = pa + a.LookVector * margin
	local p4 = pb + b.LookVector * margin
	local p2 = Vector3.new(p1.X, p1.Y, p4.Z)
	local p3 = Vector3.new(p1.X, p4.Y, p4.Z)
	return { pa, p1, p2, p3, p4, pb }
end
ModelBuilder.route = route

local function buildIntercooler(sb: SlotBuild, ctx: Ctx)
	local d = ctx.plan
	sb.approach = -Z
	local kind = d.intercoolerKind
	if not kind or #d.turbos == 0 then
		return
	end
	local c, s = d.intercoolerCenter, d.intercoolerSize
	local pipeD = d.b * 0.55
	local pipeLook = L.polished
	if kind == "Front" or kind == "TopMount" then
		Parts.box(sb, s, CFrame.new(c), L.radiatorCore, { name = "IntercoolerCore" })
		for _, sx in { -1, 1 } do
			local tankSize = if kind == "Front"
				then Vector3.new(0.12, s.Y * 1.05, s.Z * 1.3)
				else Vector3.new(0.12, s.Y * 1.3, s.Z * 1.02)
			Parts.box(sb, tankSize, CFrame.new(c + X * (sx * (s.X / 2 + 0.06))), L.castAluminum, { name = "EndTank" })
			-- Mounting bolts through the end tank brackets.
			local tank = c + X * (sx * (s.X / 2 + 0.06))
			if kind == "Front" then
				Parts.bolt(sb, tank + Y * (tankSize.Y / 2 + 0.01), Y, 0.035, "Bolts")
			else
				Parts.bolt(sb, tank + Y * (tankSize.Y / 2), Y, 0.035, "Bolts")
			end
		end
	elseif kind == "AirToWater" then
		Parts.box(sb, s, CFrame.new(c), L.castAluminum, { name = "ChargeCooler" })
		for _, corner in { { -1, -1 }, { 1, 1 }, { 1, -1 }, { -1, 1 } } do
			local seat = c + Vector3.new(corner[1] * s.X * 0.42, s.Y / 2, corner[2] * s.Z * 0.42)
			Parts.bolt(sb, seat, Y, 0.03, "Bolts")
		end
		Parts.pipe(
			sb,
			{ c + Y * (s.Y / 2), c + Y * (s.Y / 2 + 0.2) - X * 0.3 },
			0.05,
			L.rubber,
			{ name = "CoolantLine", shadow = false }
		)
	end
	-- Hot side: compressor outlet(s) to the intercooler inlet.
	for _, t in d.turbos do
		-- In a compound pair the LP stage feeds the HP compressor instead.
		if t.role ~= "LP" then
			Parts.pipe(sb, route(t.compOut, d.icIn, 0.2), pipeD, pipeLook, { name = "HotPipe" })
		end
	end
	-- Cold side: intercooler outlet to the throttle / charge inlet.
	local coldRoute = route(d.icOut, d.throttle, 0.25)
	Parts.pipe(sb, coldRoute, pipeD, pipeLook, { name = "ColdPipe" })
	-- Silicone couplers at the ends, clamped.
	Parts.clamp(sb, d.throttle.Position + d.throttle.LookVector * 0.1, d.throttle.LookVector, pipeD * 1.15)
	Parts.cyl(
		sb,
		d.throttle.Position + d.throttle.LookVector * 0.06,
		d.throttle.LookVector,
		0.1,
		pipeD * 1.15,
		L.blue,
		{
			name = "Coupler",
			shadow = false,
		}
	)
	-- Where the blow-off valve mounts: 70 % along the cold pipe.
	local a, b2 = coldRoute[#coldRoute - 2], coldRoute[#coldRoute - 1]
	local bovPoint = a:Lerp(b2, 0.5)
	Parts.anchor(sb, "BovMount", CFrame.lookAt(bovPoint, bovPoint + Y))
	sb.explode = -Z * 2.2 - Y * 0.4
end

local function buildWastegate(sb: SlotBuild, ctx: Ctx)
	local d = ctx.plan
	sb.approach = X
	local mods = ctx.part.mods
	if #d.turbos == 0 then
		return
	end
	local t = d.turbos[1]
	local s = t.size
	if mods.external then
		-- External gate on the manifold just ahead of the turbine.
		local feed = t.turbineIn.Position + t.turbineIn.LookVector * 0.18
		local body = feed + Y * 0.22
		Parts.pipe(sb, { feed, body - Y * 0.08 }, 0.12, L.steel, { name = "GateFeed", glow = true })
		Parts.cyl(sb, body, Y, 0.14, 0.2, L.castAluminum, { name = "WastegateBody" })
		Parts.boltCircle(sb, body - Y * 0.07, Y, 0.12, 2, 0.03, "Studs")
		local dome = Parts.cyl(
			sb,
			body + Y * 0.12,
			Y,
			0.1,
			0.24,
			if mods.vented then L.red else L.blue,
			{ name = "WastegateDome" }
		)
		dome:SetAttribute("PaintZone", nil)
		local valve = Parts.cyl(sb, body - Y * 0.02, Y, 0.02, 0.1, L.steel, { name = "GateValve", shadow = false })
		Parts.mover(sb, valve, { kind = "channel", channel = "wastegate", slide = Y * 0.04 })
		if mods.vented then
			-- Screamer pipe vents straight to atmosphere.
			local tip = body + X * 0.35 + Y * 0.55
			Parts.pipe(
				sb,
				{ body + X * 0.08, body + X * 0.3, tip },
				0.11,
				L.steel,
				{ name = "ScreamerPipe", glow = true }
			)
			Parts.anchor(sb, "WastegateVent", CFrame.lookAt(tip, tip + Y))
		else
			-- Dump tube rejoins the downpipe.
			local join = t.turbineOut.Position + t.turbineOut.LookVector * 0.3 - Y * 0.25
			Parts.pipe(
				sb,
				{ body + X * 0.08, body + X * 0.25, join + X * 0.1, join },
				0.1,
				L.steel,
				{ name = "DumpTube", glow = true }
			)
			Parts.anchor(sb, "WastegateVent", CFrame.lookAt(join, join + t.turbineOut.LookVector))
		end
	else
		-- Internal gate: actuator can on the compressor bracket and a rod.
		local can = t.compressor - Y * s * 0.7 + X * s * 0.1
		Parts.cyl(sb, can, t.axis, s * 0.16, s * 0.34, L.steel, { name = "Actuator" })
		-- Bracket bolts to the compressor housing.
		for _, sgn in { -1, 1 } do
			Parts.bolt(sb, can + Y * (s * 0.17) + t.axis * (sgn * s * 0.05), Y, 0.025, "Bolts")
		end
		local rod = Parts.pipe(
			sb,
			{ can - t.axis * s * 0.08, t.turbine - Y * s * 0.45 },
			0.02,
			L.steel,
			{ name = "ActuatorRod", shadow = false }
		)
		for _, part in rod do
			Parts.mover(sb, part, { kind = "channel", channel = "wastegate", slide = -t.axis * 0.03 })
		end
		Parts.anchor(sb, "WastegateVent", t.turbineOut)
	end
	if mods.solenoid then
		local sol = t.compressor + Y * s * 0.8 + X * 0.1
		Parts.box(sb, Vector3.new(0.1, 0.08, 0.12), CFrame.new(sol), L.plastic, { name = "BoostSolenoid" })
		Parts.pipe(
			sb,
			{ sol, sol - Y * 0.2, t.compressor + Y * s * 0.45 },
			0.02,
			L.rubber,
			{ name = "VacuumLine", shadow = false }
		)
	end
	sb.explode = X * 2.9 + Y * 1.0
end

local function buildBlowOff(sb: SlotBuild, ctx: Ctx)
	local d = ctx.plan
	sb.approach = Y
	local kind = ctx.part.mods.kind
	if kind == "None" or #d.turbos == 0 or not d.intercoolerKind then
		return
	end
	-- Recompute the mount point exactly as the intercooler piping does.
	local coldRoute = route(d.icOut, d.throttle, 0.25)
	local a, b2 = coldRoute[#coldRoute - 2], coldRoute[#coldRoute - 1]
	local mount = a:Lerp(b2, 0.5) + Y * (d.b * 0.3)
	local scale = if kind == "Race" then 1.3 else 1
	local look = if kind == "Race" then L.billet elseif kind == "Hybrid" then L.red else L.castAluminum
	Parts.cyl(sb, mount + Y * 0.08, Y, 0.16, 0.2 * scale, look, { name = "BovBody" })
	Parts.boltCircle(sb, mount + Y * 0.01, Y, 0.14 * scale, 2, 0.025, "Bolts", math.pi / 2)
	local piston =
		Parts.cyl(sb, mount + Y * 0.2, Y, 0.08, 0.16 * scale, L.machined, { name = "BovPiston", shadow = false })
	Parts.mover(sb, piston, { kind = "channel", channel = "bov", slide = Y * 0.05 })
	Parts.pipe(
		sb,
		{ mount + Y * 0.22, mount + Y * 0.32 - X * 0.15 },
		0.02,
		L.rubber,
		{ name = "VacuumLine", shadow = false }
	)
	if kind == "Recirculating" then
		-- Return hose back to the compressor inlet side.
		local t = d.turbos[1]
		local back = t.compIn.Position + t.compIn.LookVector * 0.2 + Y * 0.1
		Parts.pipe(
			sb,
			{ mount + X * 0.1, mount + X * 0.1 + Y * 0.15, back + Y * 0.3, back },
			0.08,
			L.rubber,
			{ name = "ReturnHose" }
		)
		Parts.anchor(sb, "Bov", CFrame.lookAt(back, back + Y))
	else
		local vent = mount + Y * 0.22 + X * 0.12
		Parts.cyl(sb, vent, X, 0.08, 0.12 * scale, look, { name = "BovTrumpet" })
		Parts.anchor(sb, "Bov", CFrame.lookAt(vent, vent + X))
	end
	sb.explode = Y * 1.6 - X * 0.6
end

-- Exhaust sources: turbine outlets of the last stage, else manifold collectors.
local function exhaustSources(d: Plan.PlanData): { CFrame }
	local out = {}
	if #d.turbos > 0 then
		for _, t in d.turbos do
			if t.role ~= "HP" then
				table.insert(out, t.turbineOut)
			end
		end
	else
		for _, col in d.collectors do
			table.insert(out, col)
		end
	end
	return out
end
ModelBuilder.exhaustSources = exhaustSources

local function buildExhaustPiping(sb: SlotBuild, ctx: Ctx)
	local d = ctx.plan
	sb.approach = -Y
	local mods = ctx.part.mods
	local dia = d.pipeDiameter
	local look = if (mods.diameter or 2.5) >= 3.5
		then L.titanium
		elseif ctx.part.id == "pipe_stock" then L.steel
		else L.polished
	local merge = d.mergePoint
	for _, src in exhaustSources(d) do
		local p0 = src.Position
		Parts.boltCircle(sb, p0 + src.LookVector * 0.02, src.LookVector, dia * 0.78, 3, 0.035, "Studs")
		local p1 = p0 + src.LookVector * 0.15
		local p2 = Vector3.new(p1.X, merge.Y, p1.Z)
		local p3 = Vector3.new(p1.X, merge.Y, merge.Z)
		Parts.pipe(sb, { p0, p1, p2, p3, merge }, dia, look, { name = "Downpipe", glow = true })
	end
	-- Main run out toward the aisle with the catalyst/DPF and resonator.
	local runEnd = d.mufflerIn
	Parts.pipe(sb, { merge, runEnd }, dia, look, { name = "MidPipe" })
	local catalyst = mods.catalyst
	if catalyst and catalyst ~= "None" then
		local catLength = if catalyst == "DPF" then 0.8 else 0.45
		local catD = dia * (if catalyst == "DPF" then 2.3 else 1.7)
		Parts.cyl(
			sb,
			merge + X * 0.55,
			X,
			catLength,
			catD,
			L.heatShield,
			{ name = if catalyst == "DPF" then "Dpf" else "Catalyst" }
		)
	end
	local res = mods.resonator
	if res and res ~= "None" then
		local resD = dia * (if res == "Chambered" then 1.8 elseif res == "Helmholtz" then 1.6 else 1.35)
		local resLength = if res == "Helmholtz" then 0.3 else 0.5
		Parts.cyl(sb, merge + X * 1.35, X, resLength, resD, L.polished, { name = "Resonator" })
		if res == "Helmholtz" then
			Parts.cyl(
				sb,
				merge + X * 1.35 + Z * resD * 0.7,
				Z,
				resD * 0.5,
				resD,
				L.polished,
				{ name = "HelmholtzChamber" }
			)
		end
	end
	-- Hangers to the floor keep the run supported.
	for _, frac in { 0.3, 0.85 } do
		local p = merge:Lerp(runEnd, frac)
		Parts.box(
			sb,
			Vector3.new(0.04, p.Y - d.floorY, 0.04),
			CFrame.new(p.X, (p.Y + d.floorY) / 2, p.Z),
			L.darkSteel,
			{
				name = "Hanger",
				shadow = false,
			}
		)
	end
	Parts.anchor(sb, "PipeEnd", CFrame.lookAt(runEnd, runEnd + X))
	sb.explode = -Y * 1.5 + X * 0.6
end

local TIP_LAYOUT = {
	SingleRound = { offsets = { Vector3.zero }, scale = 1.1 },
	DualRound = { offsets = { -Z * 0.22, Z * 0.22 }, scale = 1.0 },
	QuadRound = {
		offsets = { -Z * 0.32 - Y * 0.08, -Z * 0.12 - Y * 0.08, Z * 0.12 - Y * 0.08, Z * 0.32 - Y * 0.08 },
		scale = 0.8,
	},
	TitaniumBurnt = { offsets = { -Z * 0.2, Z * 0.2 }, scale = 1.15 },
	Straight = { offsets = { Vector3.zero }, scale = 1.0 },
}

local function buildMuffler(sb: SlotBuild, ctx: Ctx)
	local d = ctx.plan
	sb.approach = X
	local mods = ctx.part.mods
	local kind = mods.kind or "Stock"
	local dia = d.pipeDiameter
	local start = d.mufflerIn
	local tips = mods.tips or "SingleRound"
	local layout = TIP_LAYOUT[tips] or TIP_LAYOUT.SingleRound
	local tipLook = if tips == "TitaniumBurnt" then L.burntTitanium else L.chrome
	local canEnd
	if kind == "Delete" then
		-- Straight pipe in place of the muffler.
		canEnd = start + X * 0.9
		Parts.pipe(sb, { start, canEnd }, dia, L.polished, { name = "StraightPipe" })
		Parts.clamp(sb, start + X * 0.03, X, dia)
	else
		local caseScale = (ctx.part.visual and ctx.part.visual.caseScale) or 1
		local length = (if kind == "StraightThrough" then 1.3 elseif kind == "Performance" then 1.0 else 1.1)
			* caseScale
		local center = start + X * (length / 2 + 0.06)
		local look = if kind == "Titanium"
			then L.burntTitanium
			elseif kind == "Stock" or kind == "Touring" then L.steel
			else L.polished
		if kind == "Stock" or kind == "Touring" then
			-- Oval case approximated by a box with rounded edges.
			Parts.box(
				sb,
				Vector3.new(length, dia * 2.2 * caseScale, dia * 3.4 * caseScale),
				CFrame.new(center),
				look,
				{ name = "MufflerCase" }
			)
			for _, sz in { -1, 1 } do
				Parts.cyl(
					sb,
					center + Z * (sz * dia * 1.7 * caseScale),
					X,
					length,
					dia * 2.2 * caseScale,
					look,
					{ name = "MufflerEdge" }
				)
			end
		else
			Parts.cyl(
				sb,
				center,
				X,
				length,
				dia * (if kind == "StraightThrough" then 2.0 else 2.6),
				look,
				{ name = "MufflerCase" }
			)
		end
		Parts.clamp(sb, start + X * 0.03, X, dia)
		canEnd = center + X * (length / 2)
	end
	for i, off in layout.offsets do
		local base = canEnd + off
		local tipEnd = base + X * 0.42
		local tipD = dia * 1.35 * layout.scale
		if tips ~= "Straight" then
			Parts.cyl(sb, base + X * 0.21, X, 0.42, tipD, tipLook, { name = "Tip", glow = false })
			Parts.cyl(sb, tipEnd - X * 0.01, X, 0.02, tipD * 0.86, L.graphite, { name = "TipSoot", shadow = false })
		else
			Parts.cyl(sb, base + X * 0.21, X, 0.42, dia, L.polished, { name = "Tip" })
		end
		Parts.anchor(sb, "ExhaustTip" .. i, CFrame.lookAt(tipEnd, tipEnd + X))
	end
	Parts.box(
		sb,
		Vector3.new(0.04, canEnd.Y - d.floorY, 0.04),
		CFrame.new(canEnd.X - 0.3, (canEnd.Y + d.floorY) / 2, canEnd.Z),
		L.darkSteel,
		{
			name = "Hanger",
			shadow = false,
		}
	)
	sb.explode = X * 1.6 - Y * 0.6
end

local BUILDERS: { [string]: (SlotBuild, Ctx) -> () } = {
	Block = buildBlock,
	Crankshaft = buildCrank,
	MainBearings = buildBearings,
	ConnectingRods = buildRods,
	Pistons = buildPistons,
	HeadGasket = buildGasket,
	CylinderHead = buildHead,
	Camshaft = buildCams,
	Valvetrain = buildValvetrain,
	Timing = buildTiming,
	Lubrication = buildLubrication,
	IntakeManifold = buildIntake,
	AirIntake = buildAirIntake,
	FuelSystem = buildFuel,
	Ignition = buildIgnition,
	ECU = buildEcu,
	Cooling = buildCooling,
	ExhaustManifold = buildExhaustManifold,
	Turbo = buildTurbo,
	Intercooler = buildIntercooler,
	Wastegate = buildWastegate,
	BlowOff = buildBlowOff,
	ExhaustPiping = buildExhaustPiping,
	Muffler = buildMuffler,
}
ModelBuilder.BUILDERS = BUILDERS

-- Default exploded offsets (used when a builder does not set one).
local EXPLODE_DEFAULT: { [string]: Vector3 } = {
	Block = Vector3.zero,
	Crankshaft = -Y * 1.5,
	MainBearings = -Y * 2.1,
	ConnectingRods = -Y * 0.7 + X * 1.3,
	Pistons = X * 2.1 + Y * 0.5,
	HeadGasket = Y * 1.3,
}

-- Slots whose geometry depends on the whole plumbing plan; they are rebuilt
-- together whenever any of them (or the plan) changes.
ModelBuilder.PLUMBING = {
	IntakeManifold = true,
	AirIntake = true,
	FuelSystem = true,
	Ignition = true,
	ExhaustManifold = true,
	Turbo = true,
	Intercooler = true,
	Wastegate = true,
	BlowOff = true,
	ExhaustPiping = true,
	Muffler = true,
	Lubrication = true,
	Cooling = true,
} :: { [string]: boolean }

-- Slots whose model reads another slot's part (the head's fasteners follow
-- the gasket: studs for MLS/race gaskets).
ModelBuilder.DEPENDS = {
	CylinderHead = { "HeadGasket" },
} :: { [string]: { string } }

-- Internal slots and the slots that hide them. Their moving parts only need
-- animating when one of the covers is missing or the cutaway/exploded view
-- shows them.
ModelBuilder.COVERED_BY = {
	Crankshaft = { "Lubrication", "CylinderHead" },
	MainBearings = { "Lubrication" },
	ConnectingRods = { "Lubrication", "CylinderHead" },
	Pistons = { "Lubrication", "CylinderHead" },
	Camshaft = { "Timing" },
	Valvetrain = { "Timing" },
} :: { [string]: { string } }
ModelBuilder.ROTARY_COVERED_BY = {
	Crankshaft = { "CylinderHead" },
	MainBearings = { "CylinderHead" },
	ConnectingRods = { "CylinderHead" },
	Pistons = { "CylinderHead" },
	Valvetrain = { "CylinderHead" },
} :: { [string]: { string } }

-- Key of everything the engine's geometry (EngineGeometry.layout) depends
-- on: a change rebuilds the whole model.
function ModelBuilder.geometryKey(layout: EngineGeometry.Layout): string
	return string.format("%s|%.5f|%.5f|%.5f", layout.engineId, layout.bore, layout.stroke, layout.rodLength)
end

-- Which slots must be rebuilt (or removed) going from one installed map to
-- another with the same geometry.
function ModelBuilder.slotsToRebuild(old: { [string]: string }, new: { [string]: string }): { [string]: boolean }
	local changed: { [string]: boolean } = {}
	for slot, partId in new do
		if old[slot] ~= partId then
			changed[slot] = true
		end
	end
	for slot in old do
		if new[slot] == nil then
			changed[slot] = true
		end
	end
	local out: { [string]: boolean } = {}
	local plumbing = false
	for slot in changed do
		out[slot] = true
		if ModelBuilder.PLUMBING[slot] then
			plumbing = true
		end
	end
	if plumbing then
		for slot in ModelBuilder.PLUMBING do
			if new[slot] or old[slot] then
				out[slot] = true
			end
		end
	end
	for slot, deps in ModelBuilder.DEPENDS do
		for _, dep in deps do
			if changed[dep] and (new[slot] or old[slot]) then
				out[slot] = true
			end
		end
	end
	return out
end

-- Builds one slot. Returns the SlotBuild (parts parented to its folder).
function ModelBuilder.buildSlot(
	engine: any,
	layout: EngineGeometry.Layout,
	plan: Plan.PlanData,
	installed: { [string]: string },
	slot: string,
	partId: string
): SlotBuild
	local sb = Parts.newSlot(slot, partId)
	local part = PartCatalog.byId[partId]
	local builder = BUILDERS[slot]
	if part and builder then
		builder(sb, { engine = engine, g = layout, plan = plan, part = part, installed = installed })
	end
	if sb.explode == Vector3.zero and EXPLODE_DEFAULT[slot] then
		sb.explode = EXPLODE_DEFAULT[slot]
	end
	-- Pistons, rods and rotors are placed purely by the kinematics, so their
	-- `home` is their crank-angle-0 pose. Every moving part starts posed at
	-- crank angle 0 (valves of other cylinders may be open there).
	for _, mover in sb.movers do
		if mover.kind == "piston" or mover.kind == "rod" or mover.kind == "rotor" then
			sb.home[mover.part] = Pose.rest(layout, mover, CFrame.new())
		end
		mover.part.CFrame = Pose.rest(layout, mover, sb.home[mover.part])
	end
	sb.explode *= plan.scale
	return sb
end

-- Stand adapter (not a part slot): plate on the rear face and arms to the
-- stand's mount head.
function ModelBuilder.buildAdapter(layout: EngineGeometry.Layout, plan: Plan.PlanData, mountFaceZ: number): Model
	local sb = Parts.newSlot("StandAdapter", "adapter")
	local w, h, zPlate = adapterPlate(layout, plan)
	Parts.box(sb, Vector3.new(w, h, 0.06), CFrame.new(0, 0, zPlate), L.darkSteel, { name = "AdapterPlate" })
	local reach = mountFaceZ - zPlate
	for _, sx in { -1, 1 } do
		for _, sy in { -1, 1 } do
			local from = Vector3.new(sx * w * 0.42, sy * h * 0.42, zPlate)
			local to = Vector3.new(sx * 0.3, sy * 0.3, mountFaceZ)
			Parts.pipe(sb, { from, to }, 0.1, L.darkSteel, { name = "AdapterArm" })
		end
	end
	if reach > 0.05 then
		Parts.cyl(sb, Vector3.new(0, 0, mountFaceZ - 0.05), Z, 0.1, 0.9, L.darkSteel, { name = "AdapterHub" })
	end
	return sb.folder
end

-- Every part id that can be installed in a slot on this engine (for tests
-- and the shop's 3D previews).
function ModelBuilder.slotOptions(engine: any, slot: string): { string }
	local out = {}
	for _, part in PartCatalog.list do
		if part.slot == slot and Compatibility.fitsEngine(part, engine) then
			table.insert(out, part.id)
		end
	end
	return out
end

return ModelBuilder
