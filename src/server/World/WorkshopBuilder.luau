--!strict
-- Builds the shared workshop environment from primitive parts: the garage
-- hall, eight engine bays (stand, workbench, tool chest, shelving, lights,
-- floor markings, name board) and the glass-walled dyno cell. Everything is
-- original geometry made in code; no external assets are used.

local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local WorkshopLayout = require(Shared.Data.WorkshopLayout)
local Progression = require(Shared.Data.Progression)

local WorkshopBuilder = {}

local COLORS = {
	floor = Color3.fromRGB(118, 120, 122),
	bayFloor = Color3.fromRGB(70, 74, 80),
	wall = Color3.fromRGB(150, 92, 72),
	wallTrim = Color3.fromRGB(46, 48, 52),
	steel = Color3.fromRGB(96, 100, 106),
	darkSteel = Color3.fromRGB(42, 44, 48),
	stand = Color3.fromRGB(196, 56, 40),
	chest = Color3.fromRGB(176, 28, 32),
	bench = Color3.fromRGB(128, 96, 64),
	yellow = Color3.fromRGB(232, 184, 36),
	glass = Color3.fromRGB(170, 200, 214),
	light = Color3.fromRGB(255, 244, 222),
	rubber = Color3.fromRGB(26, 26, 28),
	cardboard = Color3.fromRGB(176, 140, 96),
}

type PartProps = {
	name: string?,
	size: Vector3,
	cframe: CFrame,
	color: Color3?,
	material: Enum.Material?,
	transparency: number?,
	shape: Enum.PartType?,
	collide: boolean?,
	reflectance: number?,
}

local function part(parent: Instance, props: PartProps): Part
	local p = Instance.new("Part")
	p.Name = props.name or "Part"
	p.Anchored = true
	p.Size = props.size
	p.CFrame = props.cframe
	p.Color = props.color or COLORS.steel
	p.Material = props.material or Enum.Material.SmoothPlastic
	p.Transparency = props.transparency or 0
	p.Reflectance = props.reflectance or 0
	p.CanCollide = if props.collide == nil then true else props.collide
	p.CastShadow = (props.transparency or 0) < 0.5
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	if props.shape then
		p.Shape = props.shape
	end
	p.Parent = parent
	return p
end

local function model(parent: Instance, name: string): Model
	local m = Instance.new("Model")
	m.Name = name
	m.Parent = parent
	return m
end

local function ceilingLight(parent: Instance, cframe: CFrame, brightness: number, range: number)
	local fixture = part(parent, {
		name = "LightFixture",
		size = Vector3.new(8, 0.4, 1.4),
		cframe = cframe,
		color = COLORS.light,
		material = Enum.Material.Neon,
		collide = false,
	})
	local housing = part(parent, {
		name = "LightHousing",
		size = Vector3.new(8.4, 0.5, 1.8),
		cframe = cframe * CFrame.new(0, 0.4, 0),
		color = COLORS.darkSteel,
		material = Enum.Material.Metal,
		collide = false,
	})
	housing.CastShadow = false
	local light = Instance.new("SpotLight")
	light.Face = Enum.NormalId.Bottom
	light.Angle = 120
	light.Brightness = brightness
	light.Range = range
	light.Color = COLORS.light
	light.Shadows = true
	light.Parent = fixture
end

--------------------------------------------------------------------------------
-- Hall
--------------------------------------------------------------------------------

local function buildHall(root: Model)
	local size = WorkshopLayout.SIZE
	local hall = model(root, "Hall")
	part(hall, {
		name = "Floor",
		size = Vector3.new(size.X, 1, size.Z),
		cframe = CFrame.new(0, -0.5, 0),
		color = COLORS.floor,
		material = Enum.Material.Concrete,
	})
	-- Walls with a dark skirting trim.
	local h = size.Y
	local walls: { { any } } = {
		{ Vector3.new(size.X, h, 2), CFrame.new(0, h / 2, -size.Z / 2 - 1) },
		{ Vector3.new(size.X, h, 2), CFrame.new(0, h / 2, size.Z / 2 + 1) },
		{ Vector3.new(2, h, size.Z), CFrame.new(-size.X / 2 - 1, h / 2, 0) },
		{ Vector3.new(2, h, size.Z), CFrame.new(size.X / 2 + 1, h / 2, 0) },
	}
	for i, w in walls do
		part(hall, {
			name = "Wall" .. i,
			size = w[1],
			cframe = w[2],
			color = COLORS.wall,
			material = Enum.Material.Brick,
		})
		local trimSize = Vector3.new(math.max(w[1].X - 0.2, 2.4), 3, math.max(w[1].Z - 0.2, 2.4))
		part(hall, {
			name = "Skirting" .. i,
			size = trimSize,
			cframe = CFrame.new(w[2].Position.X, 1.5, w[2].Position.Z),
			color = COLORS.wallTrim,
			material = Enum.Material.Metal,
		})
	end
	part(hall, {
		name = "Roof",
		size = Vector3.new(size.X + 4, 1, size.Z + 4),
		cframe = CFrame.new(0, h + 0.5, 0),
		color = COLORS.darkSteel,
		material = Enum.Material.CorrodedMetal,
	})
	-- Roof trusses.
	for x = -size.X / 2 + 14, size.X / 2 - 14, 28 do
		part(hall, {
			name = "Truss",
			size = Vector3.new(1.2, 1.6, size.Z),
			cframe = CFrame.new(x, h - 1.5, 0),
			color = COLORS.steel,
			material = Enum.Material.Metal,
		})
	end
	-- Aisle markings.
	for _, z in { -14, 14 } do
		part(hall, {
			name = "AisleLine",
			size = Vector3.new(size.X - 50, 0.05, 0.6),
			cframe = CFrame.new(-20, 0.03, z),
			color = COLORS.yellow,
			material = Enum.Material.SmoothPlastic,
			collide = false,
		})
	end
	-- Aisle lighting.
	for x = -84, 84, 28 do
		ceilingLight(hall, CFrame.new(x, h - 3, 0), 1.6, 40)
	end
	-- Roller door on the -X wall.
	part(hall, {
		name = "RollerDoor",
		size = Vector3.new(0.6, 22, 36),
		cframe = CFrame.new(-size.X / 2 + 0.2, 11, 0),
		color = COLORS.steel,
		material = Enum.Material.DiamondPlate,
	})
	local spawn = Instance.new("SpawnLocation")
	spawn.Name = "WorkshopSpawn"
	spawn.Anchored = true
	spawn.Size = Vector3.new(8, 1, 8)
	spawn.CFrame = WorkshopLayout.SPAWN
	spawn.Transparency = 1
	spawn.CanCollide = false
	spawn.Neutral = true
	spawn.Duration = 0
	spawn.Parent = hall
end

--------------------------------------------------------------------------------
-- Bays
--------------------------------------------------------------------------------

local function nameBoard(parent: Instance, cframe: CFrame, index: number): Part
	local board = part(parent, {
		name = "NameBoard",
		size = Vector3.new(14, 3.2, 0.4),
		cframe = cframe,
		color = COLORS.darkSteel,
		material = Enum.Material.Metal,
	})
	local gui = Instance.new("SurfaceGui")
	gui.Name = "Label"
	gui.Face = Enum.NormalId.Front
	gui.CanvasSize = Vector2.new(700, 160)
	gui.LightInfluence = 0.2
	gui.Parent = board
	local label = Instance.new("TextLabel")
	label.Name = "Owner"
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.GothamBold
	label.TextScaled = true
	label.TextColor3 = Color3.fromRGB(240, 240, 240)
	label.Text = string.format("BAY %d  ·  OPEN", index)
	label.Parent = gui
	return board
end

local function engineStand(parent: Instance, bay: CFrame)
	local stand = model(parent, "EngineStand")
	local base = bay * CFrame.new(0, 0, 4)
	-- H-frame base on casters.
	for _, x in { -3, 3 } do
		part(stand, {
			name = "Rail",
			size = Vector3.new(0.6, 0.5, 6),
			cframe = base * CFrame.new(x, 0.6, 0),
			color = COLORS.stand,
			material = Enum.Material.Metal,
		})
		for _, z in { -2.6, 2.6 } do
			part(stand, {
				name = "Caster",
				size = Vector3.new(0.7, 0.7, 0.7),
				cframe = base * CFrame.new(x, 0.35, z) * CFrame.Angles(0, 0, math.rad(90)),
				color = COLORS.rubber,
				material = Enum.Material.Rubber,
				shape = Enum.PartType.Cylinder,
			})
		end
	end
	part(stand, {
		name = "CrossBar",
		size = Vector3.new(6.6, 0.5, 0.6),
		cframe = base * CFrame.new(0, 0.6, 0),
		color = COLORS.stand,
		material = Enum.Material.Metal,
	})
	-- Upright post with the rotating mount head. The engine bolts to it by
	-- its rear (bellhousing) face, which points along the bay's +X.
	part(stand, {
		name = "Post",
		size = Vector3.new(0.7, WorkshopLayout.STAND_HEIGHT - 0.6, 0.7),
		cframe = base * CFrame.new(WorkshopLayout.STAND_POST_X, (WorkshopLayout.STAND_HEIGHT + 0.6) / 2, 0),
		color = COLORS.stand,
		material = Enum.Material.Metal,
	})
	part(stand, {
		name = "MountHead",
		size = Vector3.new(1.2, 1.4, 1.4),
		cframe = base * CFrame.new(WorkshopLayout.STAND_POST_X, WorkshopLayout.STAND_HEIGHT, 0),
		color = COLORS.darkSteel,
		material = Enum.Material.Metal,
	})
end

local function workbench(parent: Instance, cframe: CFrame)
	local bench = model(parent, "Workbench")
	part(bench, {
		name = "Top",
		size = Vector3.new(12, 0.5, 3.6),
		cframe = cframe * CFrame.new(0, 3.4, 0),
		color = COLORS.bench,
		material = Enum.Material.Wood,
	})
	for _, x in { -5.6, 5.6 } do
		for _, z in { -1.5, 1.5 } do
			part(bench, {
				name = "Leg",
				size = Vector3.new(0.4, 3.2, 0.4),
				cframe = cframe * CFrame.new(x, 1.6, z),
				color = COLORS.darkSteel,
				material = Enum.Material.Metal,
			})
		end
	end
	part(bench, {
		name = "Pegboard",
		size = Vector3.new(12, 6, 0.3),
		cframe = cframe * CFrame.new(0, 7, 1.9),
		color = Color3.fromRGB(64, 66, 70),
		material = Enum.Material.Metal,
	})
	-- A few hanging tools (simple shapes).
	for i = 0, 5 do
		part(bench, {
			name = "Tool",
			size = Vector3.new(0.25, 1.6 + (i % 3) * 0.4, 0.2),
			cframe = cframe
				* CFrame.new(-4.5 + i * 1.8, 7, 1.7)
				* CFrame.Angles(0, 0, math.rad(10 * (i % 2 == 0 and 1 or -1))),
			color = if i % 2 == 0 then Color3.fromRGB(190, 190, 196) else COLORS.chest,
			material = Enum.Material.Metal,
			collide = false,
		})
	end
	-- Vice.
	part(bench, {
		name = "Vice",
		size = Vector3.new(1.2, 0.9, 1.4),
		cframe = cframe * CFrame.new(4.4, 4.1, -0.6),
		color = Color3.fromRGB(40, 70, 120),
		material = Enum.Material.Metal,
	})
end

local function toolChest(parent: Instance, cframe: CFrame)
	local chest = model(parent, "ToolChest")
	part(chest, {
		name = "Body",
		size = Vector3.new(5, 5.2, 2.6),
		cframe = cframe * CFrame.new(0, 2.9, 0),
		color = COLORS.chest,
		material = Enum.Material.SmoothPlastic,
		reflectance = 0.05,
	})
	for i = 0, 5 do
		part(chest, {
			name = "DrawerLine",
			size = Vector3.new(4.6, 0.08, 0.05),
			cframe = cframe * CFrame.new(0, 0.9 + i * 0.8, -1.32),
			color = COLORS.darkSteel,
			material = Enum.Material.Metal,
			collide = false,
		})
		part(chest, {
			name = "Handle",
			size = Vector3.new(2.4, 0.12, 0.12),
			cframe = cframe * CFrame.new(0, 1.15 + i * 0.8, -1.38),
			color = Color3.fromRGB(200, 200, 204),
			material = Enum.Material.Metal,
			collide = false,
		})
	end
	for _, x in { -2, 2 } do
		part(chest, {
			name = "Caster",
			size = Vector3.new(0.6, 0.6, 0.6),
			cframe = cframe * CFrame.new(x, 0.3, 0) * CFrame.Angles(0, 0, math.rad(90)),
			color = COLORS.rubber,
			material = Enum.Material.Rubber,
			shape = Enum.PartType.Cylinder,
		})
	end
end

local function shelving(parent: Instance, cframe: CFrame, seed: number)
	local shelf = model(parent, "Shelving")
	for _, x in { -4.6, 4.6 } do
		part(shelf, {
			name = "Upright",
			size = Vector3.new(0.3, 10, 0.3),
			cframe = cframe * CFrame.new(x, 5, 0),
			color = Color3.fromRGB(40, 90, 150),
			material = Enum.Material.Metal,
		})
	end
	for level = 0, 3 do
		local y = 0.6 + level * 3
		part(shelf, {
			name = "Shelf",
			size = Vector3.new(9.6, 0.25, 2.6),
			cframe = cframe * CFrame.new(0, y, 0),
			color = COLORS.steel,
			material = Enum.Material.Metal,
		})
		-- Boxes and parts containers.
		for j = 0, 2 do
			local w = 1.6 + ((seed + level + j) % 3) * 0.5
			part(shelf, {
				name = "Box",
				size = Vector3.new(w, 1.4, 1.8),
				cframe = cframe * CFrame.new(-3 + j * 3, y + 0.82, 0),
				color = if (seed + j + level) % 4 == 0 then COLORS.chest else COLORS.cardboard,
				material = if (seed + j + level) % 4 == 0 then Enum.Material.SmoothPlastic else Enum.Material.Cardboard,
				collide = false,
			})
		end
	end
end

local function tireStack(parent: Instance, cframe: CFrame, count: number)
	for i = 0, count - 1 do
		part(parent, {
			name = "Tire",
			size = Vector3.new(1.4, 4.4, 4.4),
			cframe = cframe * CFrame.new(0, 0.7 + i * 1.4, 0) * CFrame.Angles(0, 0, math.rad(90)),
			color = COLORS.rubber,
			material = Enum.Material.Rubber,
			shape = Enum.PartType.Cylinder,
		})
	end
end

local function buildBay(root: Model, index: number): Model
	local bay = WorkshopLayout.BAYS[index]
	local m = model(root, "Bay" .. index)
	m:SetAttribute("BayIndex", index)
	local size = WorkshopLayout.BAY_SIZE
	part(m, {
		name = "BayFloor",
		size = Vector3.new(size.X, 0.1, size.Z),
		cframe = bay * CFrame.new(0, 0.05, 0),
		color = COLORS.bayFloor,
		material = Enum.Material.SmoothPlastic,
		reflectance = 0.04,
	})
	-- Hazard border on the aisle side.
	part(m, {
		name = "BayEdge",
		size = Vector3.new(size.X, 0.12, 0.6),
		cframe = bay * CFrame.new(0, 0.06, -size.Z / 2 + 0.3),
		color = COLORS.yellow,
		material = Enum.Material.SmoothPlastic,
		collide = false,
	})
	-- Back wall panel behind the bench (its finish is the owner's choice).
	part(m, {
		name = "BayBackdrop",
		size = Vector3.new(size.X - 2, 22, 0.4),
		cframe = bay * CFrame.new(0, 11, size.Z / 2 + 0.3),
		color = COLORS.wall,
		material = Enum.Material.Brick,
	})
	engineStand(m, bay)
	workbench(m, bay * WorkshopLayout.BENCH_OFFSET)
	toolChest(m, bay * CFrame.new(12, 0, 15))
	shelving(m, bay * CFrame.new(18, 0, 4) * CFrame.Angles(0, math.rad(-90), 0), index)
	tireStack(m, bay * CFrame.new(-18, 0, 4), 2 + index % 3)
	nameBoard(m, bay * CFrame.new(0, 14, size.Z / 2 - 0.4), index)
	ceilingLight(m, bay * CFrame.new(0, WorkshopLayout.SIZE.Y - 4, 4), 2.4, 36)
	-- Engine mount marker used by the client to place the engine model.
	local mount = part(m, {
		name = "EngineMount",
		size = Vector3.new(0.2, 0.2, 0.2),
		cframe = WorkshopLayout.standCFrame(index),
		transparency = 1,
		collide = false,
	})
	mount.CanQuery = false
	mount.CanTouch = false
	return m
end

-- Applies an owner's look (profile.workshop) to a bay: floor material and
-- colour, back wall finish and the bay light's colour and brightness.
-- Unknown ids fall back to the free defaults. Returns the options applied.
function WorkshopBuilder.applyBayLook(bay: Model, look: { [string]: any }?): { [string]: Progression.WorkshopOption }
	local applied: { [string]: Progression.WorkshopOption } = {}
	for _, key in Progression.WORKSHOP_KEYS do
		applied[key] = Progression.workshopOption(key, look and look[key]) or Progression.WORKSHOP[key][1]
	end
	local function material(name: string): Enum.Material
		local ok, item = pcall(function()
			return (Enum.Material :: any)[name]
		end)
		return if ok and item then item else Enum.Material.SmoothPlastic
	end
	local function rgb(option: Progression.WorkshopOption): Color3
		return Color3.fromRGB(option.rgb[1], option.rgb[2], option.rgb[3])
	end
	local floor = bay:FindFirstChild("BayFloor")
	if floor and floor:IsA("BasePart") then
		floor.Material = material(applied.floor.material)
		floor.Color = rgb(applied.floor)
		floor.Reflectance = applied.floor.reflectance or 0
	end
	local wall = bay:FindFirstChild("BayBackdrop")
	if wall and wall:IsA("BasePart") then
		wall.Material = material(applied.walls.material)
		wall.Color = rgb(applied.walls)
	end
	local fixture = bay:FindFirstChild("LightFixture")
	if fixture and fixture:IsA("BasePart") then
		fixture.Color = rgb(applied.lighting)
		local light = fixture:FindFirstChildOfClass("SpotLight")
		if light then
			light.Color = rgb(applied.lighting)
			light.Brightness = applied.lighting.brightness or 2.4
		end
	end
	return applied
end

--------------------------------------------------------------------------------
-- Dyno cell
--------------------------------------------------------------------------------

local function buildDynoCell(root: Model)
	local cell = model(root, "DynoCell")
	local origin = WorkshopLayout.DYNO_CELL
	part(cell, {
		name = "CellFloor",
		size = Vector3.new(40, 0.12, 26),
		cframe = origin * CFrame.new(0, 0.06, 0),
		color = Color3.fromRGB(56, 60, 66),
		material = Enum.Material.DiamondPlate,
	})
	-- Glass walls with steel frames.
	local panels: { { any } } = {
		{ Vector3.new(40, 14, 0.4), CFrame.new(0, 7, -13) },
		{ Vector3.new(0.4, 14, 26), CFrame.new(-20, 7, 0) },
		{ Vector3.new(0.4, 14, 26), CFrame.new(20, 7, 0) },
	}
	for i, panel in panels do
		part(cell, {
			name = "Glass" .. i,
			size = panel[1],
			cframe = origin * panel[2],
			color = COLORS.glass,
			material = Enum.Material.Glass,
			transparency = 0.6,
		})
	end
	-- Absorber unit and driveshaft housing.
	part(cell, {
		name = "Absorber",
		size = Vector3.new(6, 6, 5),
		cframe = origin * CFrame.new(8, 3.2, 2),
		color = Color3.fromRGB(30, 90, 160),
		material = Enum.Material.Metal,
	})
	part(cell, {
		name = "AbsorberDrum",
		size = Vector3.new(2, 5.4, 5.4),
		cframe = origin * CFrame.new(4.6, 3.2, 2) * CFrame.Angles(0, 0, 0),
		color = COLORS.darkSteel,
		material = Enum.Material.Metal,
		shape = Enum.PartType.Cylinder,
	})
	part(cell, {
		name = "Driveshaft",
		size = Vector3.new(6, 0.8, 0.8),
		cframe = origin * CFrame.new(0.6, 3.2, 2),
		color = Color3.fromRGB(180, 180, 186),
		material = Enum.Material.Metal,
		shape = Enum.PartType.Cylinder,
	})
	-- Control desk with a screen.
	part(cell, {
		name = "Desk",
		size = Vector3.new(10, 3.6, 3),
		cframe = origin * CFrame.new(-10, 1.8, 10),
		color = COLORS.darkSteel,
		material = Enum.Material.Metal,
	})
	local screen = part(cell, {
		name = "Screen",
		size = Vector3.new(7, 4, 0.3),
		cframe = origin * CFrame.new(-10, 6.2, 11) * CFrame.Angles(math.rad(-10), math.rad(180), 0),
		color = Color3.fromRGB(10, 12, 16),
		material = Enum.Material.Glass,
	})
	local gui = Instance.new("SurfaceGui")
	gui.Name = "DynoScreen"
	gui.Face = Enum.NormalId.Front
	gui.CanvasSize = Vector2.new(700, 400)
	gui.LightInfluence = 0
	gui.Parent = screen
	local label = Instance.new("TextLabel")
	label.Name = "Readout"
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundColor3 = Color3.fromRGB(8, 12, 18)
	label.TextColor3 = Color3.fromRGB(80, 220, 140)
	label.Font = Enum.Font.Code
	label.TextScaled = true
	label.Text = "DYNO READY"
	label.Parent = gui
	-- Extraction ducts.
	for _, x in { -12, 12 } do
		part(cell, {
			name = "Duct",
			size = Vector3.new(3, 12, 3),
			cframe = origin * CFrame.new(x, 20, -10),
			color = COLORS.steel,
			material = Enum.Material.Metal,
			shape = Enum.PartType.Block,
		})
	end
	ceilingLight(cell, origin * CFrame.new(0, WorkshopLayout.SIZE.Y - 4, 0), 3, 40)
	local sign = part(cell, {
		name = "DynoSign",
		size = Vector3.new(16, 3, 0.4),
		cframe = origin * CFrame.new(0, 16, 13.2) * CFrame.Angles(0, math.rad(180), 0),
		color = COLORS.darkSteel,
		material = Enum.Material.Metal,
	})
	local signGui = Instance.new("SurfaceGui")
	signGui.Face = Enum.NormalId.Front
	signGui.CanvasSize = Vector2.new(800, 150)
	signGui.Parent = sign
	local signLabel = Instance.new("TextLabel")
	signLabel.Size = UDim2.fromScale(1, 1)
	signLabel.BackgroundTransparency = 1
	signLabel.Font = Enum.Font.GothamBlack
	signLabel.TextScaled = true
	signLabel.TextColor3 = COLORS.yellow
	signLabel.Text = "ENGINE DYNO CELL"
	signLabel.Parent = signGui
end

-- Builds the workshop once. Returns the root model and the bay models.
function WorkshopBuilder.build(): (Model, { Model })
	local existing = Workspace:FindFirstChild("Workshop")
	if existing then
		existing:Destroy()
	end
	local root = Instance.new("Model")
	root.Name = "Workshop"
	buildHall(root)
	local bays = {}
	for i = 1, WorkshopLayout.BAY_COUNT do
		bays[i] = buildBay(root, i)
		WorkshopBuilder.applyBayLook(bays[i], nil)
	end
	buildDynoCell(root)
	root.Parent = Workspace
	return root, bays
end

return WorkshopBuilder
