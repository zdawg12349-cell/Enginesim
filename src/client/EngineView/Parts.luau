--!strict
-- Primitive builders for the procedural engine models. Every engine is built
-- from basic part shapes (boxes, cylinders, balls, wedges), so it needs no
-- mesh or texture assets.
--
-- A SlotBuild collects everything one part slot contributes:
--   parts       the BaseParts (anchored, non-colliding)
--   home        engine-local reference CFrame of each part: where a static
--               part sits; for a mover, the pose Pose.of transforms (valves
--               seated, spinning parts at angle 0)
--   movers      animation bindings (see EngineView)
--   fasteners   bolts the install animation threads in, in torque order
--   anchors     named engine-local CFrames (exhaust tip, intake mouth, ...)
--   approach    direction the part arrives from when it is installed
--   explode     offset used by the exploded view

local Parts = {}

export type Look = {
	color: Color3,
	material: Enum.Material,
	reflectance: number?,
	transparency: number?,
}

export type Fastener = {
	parts: { BasePart },
	seat: Vector3, -- engine-local point where it seats (spins about axis here)
	axis: Vector3, -- engine-local direction the bolt backs out along
	length: number, -- how far it backs out when loosened
}

export type SlotBuild = {
	slot: string,
	partId: string,
	folder: Model,
	parts: { BasePart },
	home: { [BasePart]: CFrame },
	movers: { any },
	fasteners: { Fastener },
	anchors: { [string]: CFrame },
	approach: Vector3,
	explode: Vector3,
	internal: boolean,
}

export type PartOptions = {
	name: string?,
	cut: boolean?, -- hidden by the cutaway view
	paint: string?, -- paint zone
	glow: boolean?, -- glows with exhaust temperature
	shadow: boolean?,
	transparency: number?,
}

local function rgb(r: number, g: number, b: number): Color3
	return Color3.fromRGB(r, g, b)
end

local M = Enum.Material
local LOOKS: { [string]: Look } = {
	castIron = { color = rgb(74, 76, 80), material = M.Metal },
	aluminum = { color = rgb(172, 174, 178), material = M.Metal },
	castAluminum = { color = rgb(150, 152, 156), material = M.Metal },
	machined = { color = rgb(194, 196, 200), material = M.Metal },
	billet = { color = rgb(216, 218, 222), material = M.Metal, reflectance = 0.15 },
	forged = { color = rgb(112, 114, 118), material = M.Metal },
	steel = { color = rgb(150, 152, 158), material = M.Metal },
	darkSteel = { color = rgb(52, 54, 58), material = M.Metal },
	chrome = { color = rgb(222, 224, 228), material = M.Metal, reflectance = 0.32 },
	polished = { color = rgb(206, 208, 212), material = M.Metal, reflectance = 0.25 },
	titanium = { color = rgb(142, 132, 168), material = M.Foil },
	burntTitanium = { color = rgb(96, 84, 160), material = M.Foil, reflectance = 0.1 },
	copper = { color = rgb(184, 110, 64), material = M.Metal },
	bronze = { color = rgb(170, 122, 70), material = M.Metal },
	gold = { color = rgb(206, 168, 70), material = M.Foil },
	graphite = { color = rgb(44, 44, 48), material = M.Slate },
	rubber = { color = rgb(26, 26, 28), material = M.Rubber },
	plastic = { color = rgb(30, 30, 33), material = M.Plastic },
	greyPlastic = { color = rgb(70, 72, 76), material = M.Plastic },
	filterRed = { color = rgb(170, 34, 38), material = M.Fabric },
	filterBlack = { color = rgb(36, 36, 38), material = M.Fabric },
	heatShield = { color = rgb(186, 186, 180), material = M.DiamondPlate },
	coated = { color = rgb(60, 62, 66), material = M.Plastic },
	bore = { color = rgb(12, 12, 14), material = M.SmoothPlastic, transparency = 0.35 },
	coolant = { color = rgb(40, 120, 70), material = M.SmoothPlastic },
	braided = { color = rgb(168, 170, 176), material = M.Fabric },
	red = { color = rgb(186, 32, 36), material = M.SmoothPlastic },
	blue = { color = rgb(32, 82, 180), material = M.SmoothPlastic },
	yellow = { color = rgb(222, 180, 30), material = M.SmoothPlastic },
	carbon = { color = rgb(28, 29, 32), material = M.Fabric },
	radiatorCore = { color = rgb(60, 62, 66), material = M.DiamondPlate },
}
Parts.LOOKS = LOOKS

-- Visual finish keyword (catalog `visual.finish`) to a look.
local FINISH = {
	Machined = "machined",
	Billet = "billet",
	Forged = "forged",
	Alloy = "aluminum",
	Titanium = "titanium",
	Steel = "steel",
	Polished = "polished",
	Coated = "coated",
	CNC = "billet",
}

function Parts.finishLook(finish: string?, default: Look): Look
	local key = finish and FINISH[finish]
	return if key then LOOKS[key] else default
end

-- Paint finish to material and reflectance.
Parts.PAINT_FINISH = {
	Gloss = { material = M.SmoothPlastic, reflectance = 0.12 },
	Satin = { material = M.SmoothPlastic, reflectance = 0.03 },
	Matte = { material = M.Plastic, reflectance = 0 },
	Metallic = { material = M.Foil, reflectance = 0.06 },
	Crinkle = { material = M.Slate, reflectance = 0 },
}

--------------------------------------------------------------------------------
-- CFrame helpers
--------------------------------------------------------------------------------

-- CFrame at `p` whose X axis points along `dir` (Roblox cylinders extend
-- along their X axis).
function Parts.axisCFrame(p: Vector3, dir: Vector3): CFrame
	local x = if dir.Magnitude > 1e-6 then dir.Unit else Vector3.xAxis
	local ref = if math.abs(x.Y) < 0.95 then Vector3.yAxis else Vector3.zAxis
	local z = x:Cross(ref).Unit
	local y = z:Cross(x).Unit
	return CFrame.fromMatrix(p, x, y, z)
end

-- CFrame for a box whose Y axis follows `up` and Z axis follows `forward`.
function Parts.frame(p: Vector3, up: Vector3, forward: Vector3): CFrame
	local y = up.Unit
	local zRaw = forward - y * forward:Dot(y)
	local z = if zRaw.Magnitude > 1e-6 then zRaw.Unit else y:Cross(Vector3.xAxis).Unit
	local x = y:Cross(z)
	return CFrame.fromMatrix(p, x, y, z)
end

--------------------------------------------------------------------------------
-- Slot builds
--------------------------------------------------------------------------------

function Parts.newSlot(slot: string, partId: string, parent: Instance?): SlotBuild
	local folder = Instance.new("Model")
	folder.Name = slot
	folder:SetAttribute("Slot", slot)
	folder:SetAttribute("PartId", partId)
	if parent then
		folder.Parent = parent
	end
	return {
		slot = slot,
		partId = partId,
		folder = folder,
		parts = {},
		home = {},
		movers = {},
		fasteners = {},
		anchors = {},
		approach = Vector3.yAxis,
		explode = Vector3.zero,
		internal = false,
	}
end

local function apply(sb: SlotBuild, p: BasePart, cf: CFrame, look: Look, opts: PartOptions?)
	local o: PartOptions = opts or {}
	p.Name = o.name or sb.slot
	p.Anchored = true
	p.CanCollide = false
	p.CanTouch = false
	p.CanQuery = true
	p.Massless = true
	p.Color = look.color
	p.Material = look.material
	p.Reflectance = look.reflectance or 0
	p.Transparency = o.transparency or look.transparency or 0
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	local size = p.Size
	p.CastShadow = if o.shadow ~= nil then o.shadow else math.max(size.X, size.Y, size.Z) > 0.35
	p.CFrame = cf
	p:SetAttribute("Slot", sb.slot)
	p:SetAttribute("BaseTransparency", p.Transparency)
	if o.cut then
		p:SetAttribute("Cut", true)
	end
	if o.paint or o.glow then
		-- Paint and exhaust glow restore the part's own look from these.
		p:SetAttribute("BaseColor", look.color)
		p:SetAttribute("BaseMaterial", look.material.Name)
		p:SetAttribute("BaseReflectance", look.reflectance or 0)
	end
	if o.paint then
		p:SetAttribute("PaintZone", o.paint)
	end
	if o.glow then
		p:SetAttribute("Glow", true)
	end
	p.Parent = sb.folder
	table.insert(sb.parts, p)
	sb.home[p] = cf
end

-- Smallest dimension a part is given. A builder asking for less (or for a
-- non-finite size) has a scaling bug; the count lets tests catch it instead
-- of the clamp hiding it.
local MIN = 0.002
Parts.diagnostics = { undersized = 0 }
local function clampSize(v: Vector3): Vector3
	if not (v.X >= MIN and v.Y >= MIN and v.Z >= MIN) then
		Parts.diagnostics.undersized += 1
	end
	return Vector3.new(math.max(v.X, MIN), math.max(v.Y, MIN), math.max(v.Z, MIN))
end

function Parts.box(sb: SlotBuild, size: Vector3, cf: CFrame, look: Look, opts: PartOptions?): BasePart
	local p = Instance.new("Part")
	p.Shape = Enum.PartType.Block
	p.Size = clampSize(size)
	apply(sb, p, cf, look, opts)
	return p
end

-- Cylinder of `length` along `dir`, centred at `p`.
function Parts.cyl(
	sb: SlotBuild,
	p: Vector3,
	dir: Vector3,
	length: number,
	diameter: number,
	look: Look,
	opts: PartOptions?
): BasePart
	local part = Instance.new("Part")
	part.Shape = Enum.PartType.Cylinder
	part.Size = clampSize(Vector3.new(length, diameter, diameter))
	apply(sb, part, Parts.axisCFrame(p, dir), look, opts)
	return part
end

function Parts.ball(sb: SlotBuild, p: Vector3, diameter: number, look: Look, opts: PartOptions?): BasePart
	local part = Instance.new("Part")
	part.Shape = Enum.PartType.Ball
	part.Size = clampSize(Vector3.new(diameter, diameter, diameter))
	apply(sb, part, CFrame.new(p), look, opts)
	return part
end

function Parts.wedge(sb: SlotBuild, size: Vector3, cf: CFrame, look: Look, opts: PartOptions?): BasePart
	local p = Instance.new("WedgePart")
	p.Size = clampSize(size)
	apply(sb, p, cf, look, opts)
	return p
end

-- Axis-aligned box that straddles the cutaway plane (x = 0) is split into
-- two halves so the cutaway view can hide the +X half.
function Parts.splitBox(sb: SlotBuild, size: Vector3, center: Vector3, look: Look, opts: PartOptions?): { BasePart }
	local o: PartOptions = table.clone(opts or {})
	local x0 = center.X - size.X / 2
	local x1 = center.X + size.X / 2
	if x0 >= -1e-6 then
		o.cut = true
		return { Parts.box(sb, size, CFrame.new(center), look, o) }
	elseif x1 <= 1e-6 then
		return { Parts.box(sb, size, CFrame.new(center), look, o) }
	end
	local left = table.clone(o)
	left.cut = false
	local right = table.clone(o)
	right.cut = true
	return {
		Parts.box(sb, Vector3.new(-x0, size.Y, size.Z), CFrame.new(x0 / 2, center.Y, center.Z), look, left),
		Parts.box(sb, Vector3.new(x1, size.Y, size.Z), CFrame.new(x1 / 2, center.Y, center.Z), look, right),
	}
end

-- Tube through `points` (segments plus ball joints at the bends).
function Parts.pipe(sb: SlotBuild, points: { Vector3 }, diameter: number, look: Look, opts: PartOptions?): { BasePart }
	local out = {}
	for i = 1, #points - 1 do
		local a, b = points[i], points[i + 1]
		local d = b - a
		local length = d.Magnitude
		if length > 1e-4 then
			-- Overlap slightly into the joints so bends look continuous.
			table.insert(out, Parts.cyl(sb, (a + b) / 2, d, length, diameter, look, opts))
		end
		if i > 1 then
			table.insert(out, Parts.ball(sb, a, diameter, look, opts))
		end
	end
	return out
end

-- A bolt seated at `seat` (engine-local point) that backs out along `axis`.
-- Registers it as a fastener for the install animation.
function Parts.bolt(
	sb: SlotBuild,
	seat: Vector3,
	axis: Vector3,
	diameter: number,
	style: string?,
	look: Look?
): Fastener
	local dir = axis.Unit
	local l = look or Parts.LOOKS.darkSteel
	local parts = {}
	local headHeight = diameter * 0.7
	if style == "Studs" then
		-- Threaded stud with a nut and washer.
		table.insert(
			parts,
			Parts.cyl(
				sb,
				seat + dir * diameter * 0.9,
				dir,
				diameter * 1.8,
				diameter * 0.55,
				Parts.LOOKS.steel,
				{ name = "Stud", shadow = false }
			)
		)
		table.insert(
			parts,
			Parts.cyl(
				sb,
				seat + dir * headHeight * 0.5,
				dir,
				headHeight,
				diameter * 1.25,
				l,
				{ name = "Nut", shadow = false }
			)
		)
	else
		table.insert(
			parts,
			Parts.cyl(
				sb,
				seat + dir * headHeight * 0.5,
				dir,
				headHeight,
				diameter * 1.2,
				l,
				{ name = "Bolt", shadow = false }
			)
		)
	end
	-- Structural fasteners get a hardened washer; on small bolts it would be
	-- too small to see and only cost a part.
	if diameter >= 0.05 then
		table.insert(
			parts,
			Parts.cyl(
				sb,
				seat + dir * 0.004,
				dir,
				0.006,
				diameter * 1.7,
				Parts.LOOKS.steel,
				{ name = "Washer", shadow = false }
			)
		)
	end
	local fastener: Fastener = { parts = parts, seat = seat, axis = dir, length = diameter * 3 }
	table.insert(sb.fasteners, fastener)
	return fastener
end

-- Registers parts that thread in themselves (spark and glow plugs) as a
-- fastener for the install animation.
function Parts.fastener(sb: SlotBuild, parts: { BasePart }, axis: Vector3, length: number): Fastener
	local seat = sb.home[parts[1]].Position
	local fastener: Fastener = { parts = parts, seat = seat, axis = axis.Unit, length = length }
	table.insert(sb.fasteners, fastener)
	return fastener
end

-- Bolts evenly spaced on a circle around a flange. `axis` is the direction
-- the bolts back out along.
function Parts.boltCircle(
	sb: SlotBuild,
	center: Vector3,
	axis: Vector3,
	radius: number,
	count: number,
	diameter: number,
	style: string?,
	phase: number?
)
	local frame = Parts.axisCFrame(center, axis)
	for k = 0, count - 1 do
		local a = (phase or 0) + k * 2 * math.pi / count
		local p = center + (frame.UpVector * math.cos(a) + frame.LookVector * math.sin(a)) * radius
		Parts.bolt(sb, p, axis, diameter, style)
	end
end

-- Flange bolts along each row of ports (ports facing the same way share a
-- flange): one between neighbouring ports and one past each end, alternating
-- above and below the ports, tightened from the centre outward.
function Parts.flangeBolts(sb: SlotBuild, ports: { CFrame }, offset: number, diameter: number, style: string?)
	local keys, rows = {}, {}
	for _, port in ports do
		local v = port.LookVector
		local key = string.format("%.2f,%.2f,%.2f", v.X, v.Y, v.Z)
		if not rows[key] then
			rows[key] = {}
			table.insert(keys, key)
		end
		table.insert(rows[key], port)
	end
	for _, key in keys do
		local row = rows[key]
		table.sort(row, function(a, b)
			return a.Position.Z < b.Position.Z
		end)
		local first, last = row[1].Position, row[#row].Position
		local pitch = if #row > 1 then (last.Z - first.Z) / (#row - 1) else offset * 2
		local up = row[1].UpVector
		local mid = (first.Z + last.Z) / 2
		local seats = {}
		-- One seat more than the row: between neighbours and at both ends.
		for seat = 1, #row + 1 do
			local k = seat - 1
			local z = first.Z - pitch / 2 + k * pitch
			local sign = if k % 2 == 0 then 1 else -1
			table.insert(seats, Vector3.new(first.X, first.Y, z) + up * (sign * offset))
		end
		table.sort(seats, function(a, b)
			return math.abs(a.Z - mid) < math.abs(b.Z - mid)
		end)
		for _, seat in seats do
			Parts.bolt(sb, seat, row[1].LookVector, diameter, style)
		end
	end
end

-- Hose clamp: a band around a pipe end with its tightening screw on top.
function Parts.clamp(sb: SlotBuild, center: Vector3, dir: Vector3, pipeDiameter: number)
	Parts.cyl(sb, center, dir, 0.04, pipeDiameter * 1.12, Parts.LOOKS.steel, { name = "Clamp", shadow = false })
	local x = dir.Unit
	local up = if math.abs(x.Y) < 0.9 then (Vector3.yAxis - x * x.Y).Unit else Vector3.xAxis
	Parts.bolt(sb, center + up * (pipeDiameter * 0.56), up, 0.025, "Bolts", Parts.LOOKS.steel)
end

function Parts.mover(sb: SlotBuild, part: BasePart, spec: { [string]: any })
	spec.part = part
	table.insert(sb.movers, spec)
end

function Parts.anchor(sb: SlotBuild, name: string, cf: CFrame)
	sb.anchors[name] = cf
end

-- Text plate (e.g. the engine's name cast into a cover).
function Parts.label(part: BasePart, face: Enum.NormalId, text: string, color: Color3)
	local gui = Instance.new("SurfaceGui")
	gui.Name = "Label"
	gui.Face = face
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 120
	gui.LightInfluence = 1
	gui.Parent = part
	local t = Instance.new("TextLabel")
	t.BackgroundTransparency = 1
	t.Size = UDim2.fromScale(1, 1)
	t.Text = text
	t.TextScaled = true
	t.Font = Enum.Font.GothamBlack
	t.TextColor3 = color
	t.Parent = gui
end

return Parts
