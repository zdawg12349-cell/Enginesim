--!nocheck
-- Writes the engine data the offline audio synthesiser needs (firing
-- angles, banks, RPM range, sound profile) as JSON.
-- Usage: lune run tests/tools/audio_params.luau > tools/audio/engines.json
local serde = require("@lune/serde")
local Harness = require("../Harness")
local game = Harness.loadPlace()
local load = Harness.sharedLoader(game)
local EngineDefinitions = load("Data/EngineDefinitions")
local BuildModel = load("Engine/BuildModel")
local EngineGeometry = load("Engine/EngineGeometry")

local out = {}
for _, engine in EngineDefinitions.list do
	local spec = BuildModel.derive(engine.id, engine.stock)
	local layout = EngineGeometry.layout(engine, spec)
	local cylinders = {}
	for _, c in layout.cylinders do
		table.insert(cylinders, { index = c.index, bank = c.bank, fire = c.fire })
	end
	local rotors = {}
	for _, r in layout.rotors do
		table.insert(rotors, { index = r.index, phase = r.phase })
	end
	table.insert(out, {
		id = engine.id,
		name = engine.name,
		fuel = engine.fuel,
		architecture = engine.architecture,
		cylinders = engine.cylinders or 0,
		bankAngle = engine.bankAngle or 0,
		rotors = rotors,
		cylinderData = cylinders,
		cycle = layout.cycle,
		displacement = spec.displacement,
		idleRpm = engine.idleRpm,
		redline = engine.redline,
		limiter = engine.limiter,
		turboConfig = spec.turboConfig,
		valvesPerCylinder = engine.valvesPerCylinder or 0,
		cams = engine.cams or "",
		timingDrive = engine.timingDrive or "",
		sound = engine.sound,
	})
end
print(serde.encode("json", out, true))
