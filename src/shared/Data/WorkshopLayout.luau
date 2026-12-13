--!strict
-- Workshop geometry shared by the server (builds the room, assigns bays) and
-- the client (places engine models, cameras). Studs; the engine models use
-- 1 stud = 0.2 m so a 2.0 litre four is about 3 studs long.

local WorkshopLayout = {}

WorkshopLayout.ORIGIN = CFrame.new(0, 0, 0)
WorkshopLayout.SIZE = Vector3.new(220, 34, 140)
WorkshopLayout.BAY_COUNT = 8
WorkshopLayout.BAY_SIZE = Vector3.new(44, 0, 38)
WorkshopLayout.STAND_HEIGHT = 4.2 -- crank centreline above the bay floor
-- Stand post offset along the bay's X axis. Engine model space (see
-- Engine/EngineGeometry) has the crank along Z with the rear at +Z, which the
-- stand frame maps to the bay's +X, so the rear face meets the post's mount
-- head and the exhaust side (+X) faces the aisle.
WorkshopLayout.STAND_POST_X = 3.2
WorkshopLayout.MOUNT_FACE_Z = WorkshopLayout.STAND_POST_X - 0.6 -- mount head face, engine model space
WorkshopLayout.METRES_PER_STUD = 0.2

-- Bays: two rows of four facing a central aisle. Each bay CFrame sits on the
-- floor at the bay centre with LookVector pointing toward the aisle.
local bays: { CFrame } = {}
for i = 1, WorkshopLayout.BAY_COUNT do
	local row = if i <= 4 then -1 else 1
	local column = (i - 1) % 4
	local x = -78 + column * 52
	local z = row * 40
	local position = Vector3.new(x, 0, z)
	local toward = Vector3.new(x, 0, 0)
	bays[i] = CFrame.lookAt(position, toward)
end
WorkshopLayout.BAYS = bays

-- Engine stand mount point: the engine model's origin (crank centreline,
-- mid-length). Model +Z (rear) maps to the bay's +X, model +X (exhaust side)
-- to the bay's -Z, toward the aisle.
function WorkshopLayout.standCFrame(bayIndex: number): CFrame
	local bay = bays[bayIndex]
	return bay * CFrame.new(0, WorkshopLayout.STAND_HEIGHT, 4) * CFrame.Angles(0, math.rad(90), 0)
end

-- Workbench of a bay (bay-local placement of the bench model) and the top
-- surface where parts wait before they are installed.
WorkshopLayout.BENCH_OFFSET = CFrame.new(-12, 0, 16)
WorkshopLayout.BENCH_TOP_HEIGHT = 3.65

function WorkshopLayout.benchTop(bayIndex: number): CFrame
	return bays[bayIndex] * WorkshopLayout.BENCH_OFFSET * CFrame.new(0, WorkshopLayout.BENCH_TOP_HEIGHT, 0)
end

-- Dyno cell at the +X end of the building.
WorkshopLayout.DYNO_CELL = CFrame.new(96, 0, 0) * CFrame.Angles(0, math.rad(-90), 0)
WorkshopLayout.SPAWN = CFrame.new(-96, 0.5, 0)

-- Default orbit camera focus for a bay.
function WorkshopLayout.cameraFocus(bayIndex: number): Vector3
	return WorkshopLayout.standCFrame(bayIndex).Position
end

return WorkshopLayout
