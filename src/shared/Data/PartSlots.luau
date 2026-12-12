--!strict
-- The 24 installation categories. Each slot has:
--   key            stable identifier used in save data
--   name           display name for piston engines
--   names          architecture/fuel specific display names (rotary, diesel)
--   prerequisites  slots that must already be installed (assembly order)
--   requirement    when the slot must be filled before the engine can start:
--                    "Always"          always required
--                    "Optional"        engine runs without it (with consequences)
--                    "TurboRequired"   n/a when naturally aspirated, else required
--                    "TurboGasOptional" n/a when NA or diesel, else optional
--   group          checklist grouping
--   paintZone      which paint zone recolours this slot's visuals (if any)

export type Requirement = "Always" | "Optional" | "TurboRequired" | "TurboGasOptional"

export type SlotDef = {
	index: number,
	key: string,
	name: string,
	names: { Rotary: string?, Diesel: string? },
	description: string,
	prerequisites: { string },
	dieselPrerequisites: { string }?,
	requirement: Requirement,
	group: string,
	paintZone: string?,
}

local SLOTS: { SlotDef } = {
	{
		index = 1,
		key = "Block",
		name = "Engine Block & Crankcase",
		names = { Rotary = "Housing Stack (Iron Plates)" },
		description = "The foundation every other component bolts to. Sets how much cylinder pressure the engine can contain.",
		prerequisites = {},
		requirement = "Always",
		group = "Bottom End",
		paintZone = "Block",
	},
	{
		index = 2,
		key = "Crankshaft",
		name = "Crankshaft & Flywheel",
		names = { Rotary = "Eccentric Shaft & Flywheel" },
		description = "Converts combustion force into rotation. Stroke, strength and rotating inertia live here.",
		prerequisites = { "Block" },
		requirement = "Always",
		group = "Bottom End",
	},
	{
		index = 3,
		key = "MainBearings",
		name = "Main Bearings & Caps",
		names = { Rotary = "Main Bearings & Stationary Gears" },
		description = "Supports the crank on a film of oil. Load capacity and clearance decide oil pressure needs.",
		prerequisites = { "Crankshaft" },
		requirement = "Always",
		group = "Bottom End",
	},
	{
		index = 4,
		key = "ConnectingRods",
		name = "Connecting Rods",
		names = { Rotary = "Rotor Bearings" },
		description = "Links pistons to the crank. Rod strength and mass set the safe RPM ceiling.",
		prerequisites = { "MainBearings" },
		requirement = "Always",
		group = "Bottom End",
	},
	{
		index = 5,
		key = "Pistons",
		name = "Pistons, Rings & Wrist Pins",
		names = { Rotary = "Rotors" },
		description = "Forms the moving wall of the combustion chamber. Sets compression and knock tolerance.",
		prerequisites = { "ConnectingRods" },
		requirement = "Always",
		group = "Bottom End",
	},
	{
		index = 6,
		key = "CylinderHead",
		name = "Cylinder Head",
		names = { Rotary = "Rotor Housings (Trochoid)" },
		description = "Ports, valves and combustion chambers. Airflow capacity defines where power is made.",
		prerequisites = { "Pistons", "HeadGasket" },
		requirement = "Always",
		group = "Top End",
		paintZone = "Head",
	},
	{
		index = 7,
		key = "HeadGasket",
		name = "Head Gasket & Head Fasteners",
		names = { Rotary = "Housing Seals & Tension Bolts" },
		description = "Seals combustion pressure between block and head. Clamping force limits boost and timing.",
		prerequisites = { "Pistons" },
		requirement = "Always",
		group = "Top End",
	},
	{
		index = 8,
		key = "Camshaft",
		name = "Camshafts",
		names = { Rotary = "Port Timing (Porting)" },
		description = "Valve lift and duration shape the torque curve. Aggressive profiles trade idle quality for top-end.",
		prerequisites = { "CylinderHead" },
		requirement = "Always",
		group = "Top End",
	},
	{
		index = 9,
		key = "Valvetrain",
		name = "Valves, Springs & Retainers",
		names = { Rotary = "Apex, Side & Corner Seals" },
		description = "Keeps the valves following the cam. Weak springs float at high RPM.",
		prerequisites = { "CylinderHead" },
		requirement = "Always",
		group = "Top End",
	},
	{
		index = 10,
		key = "Timing",
		name = "Timing Drive & Covers",
		names = { Rotary = "Oil Metering Pump & Front Cover" },
		description = "Synchronises cams to the crank, then seals the top end with the front and valve covers.",
		prerequisites = { "Camshaft", "Valvetrain" },
		requirement = "Always",
		group = "Top End",
		paintZone = "ValveCover",
	},
	{
		index = 11,
		key = "Lubrication",
		name = "Oil Pump, Sump & Filter",
		names = {},
		description = "Pressure-feeds the bearings. Capacity, cooling and windage control matter at high load.",
		prerequisites = { "Pistons" },
		requirement = "Always",
		group = "Bottom End",
	},
	{
		index = 12,
		key = "IntakeManifold",
		name = "Intake Manifold & Throttle Body",
		names = { Diesel = "Intake Manifold (Unthrottled)" },
		description = "Distributes air to each cylinder. Runner length tunes where torque peaks.",
		prerequisites = { "CylinderHead" },
		requirement = "Always",
		group = "Induction",
		paintZone = "Intake",
	},
	{
		index = 13,
		key = "AirIntake",
		name = "Air Filter & Intake Piping",
		names = {},
		description = "Feeds clean air to the engine. Restriction costs power; open filters are louder.",
		prerequisites = { "IntakeManifold" },
		requirement = "Optional",
		group = "Induction",
	},
	{
		index = 14,
		key = "FuelSystem",
		name = "Fuel Pump, Rails & Injectors",
		names = { Diesel = "High-Pressure Pump, Common Rail & Injectors" },
		description = "Delivers fuel. Too little capacity and the engine runs lean at high load.",
		prerequisites = { "IntakeManifold" },
		dieselPrerequisites = { "CylinderHead" },
		requirement = "Always",
		group = "Fuel & Spark",
	},
	{
		index = 15,
		key = "Ignition",
		name = "Ignition Coils & Spark Plugs",
		names = { Diesel = "Glow Plugs & Cold-Start System", Rotary = "Leading/Trailing Ignition" },
		description = "Lights the mixture. Weak sparks blow out under high cylinder pressure.",
		prerequisites = { "Timing" },
		dieselPrerequisites = { "CylinderHead" },
		requirement = "Always",
		group = "Fuel & Spark",
	},
	{
		index = 16,
		key = "ECU",
		name = "ECU & Engine Management",
		names = {},
		description = "Controls fuel, spark and boost. Determines which tuning features are available.",
		prerequisites = { "FuelSystem", "Ignition" },
		requirement = "Always",
		group = "Management",
	},
	{
		index = 17,
		key = "Cooling",
		name = "Cooling System",
		names = {},
		description = "Water pump, radiator and fans. Must reject the heat produced at full load.",
		prerequisites = { "Timing" },
		requirement = "Always",
		group = "Cooling",
	},
	{
		index = 18,
		key = "ExhaustManifold",
		name = "Exhaust Manifold / Headers",
		names = {},
		description = "Collects exhaust pulses. Design sets scavenging, backpressure and turbo mounting.",
		prerequisites = { "CylinderHead" },
		requirement = "Always",
		group = "Exhaust",
	},
	{
		index = 19,
		key = "Turbo",
		name = "Turbocharger Arrangement",
		names = {},
		description = "Naturally aspirated, single, twin or compound. Sizing trades spool speed for top-end flow.",
		prerequisites = { "ExhaustManifold" },
		requirement = "Always",
		group = "Forced Induction",
		paintZone = "Turbo",
	},
	{
		index = 20,
		key = "Intercooler",
		name = "Intercooler & Charge Piping",
		names = {},
		description = "Carries compressed air to the throttle and cools it. Cooler air resists knock.",
		prerequisites = { "Turbo", "IntakeManifold" },
		requirement = "TurboRequired",
		group = "Forced Induction",
	},
	{
		index = 21,
		key = "Wastegate",
		name = "Wastegate & Boost Control",
		names = {},
		description = "Bypasses exhaust around the turbine to regulate boost pressure.",
		prerequisites = { "Turbo" },
		requirement = "TurboRequired",
		group = "Forced Induction",
	},
	{
		index = 22,
		key = "BlowOff",
		name = "Blow-Off / Bypass Valve",
		names = {},
		description = "Releases trapped boost when the throttle snaps shut, protecting the compressor from surge.",
		prerequisites = { "Intercooler" },
		requirement = "TurboGasOptional",
		group = "Forced Induction",
	},
	{
		index = 23,
		key = "ExhaustPiping",
		name = "Exhaust Piping & Resonator",
		names = {},
		description = "Pipe diameter, catalyst and resonator shape backpressure and tone.",
		prerequisites = { "Turbo" },
		requirement = "Optional",
		group = "Exhaust",
	},
	{
		index = 24,
		key = "Muffler",
		name = "Muffler & Exhaust Tips",
		names = {},
		description = "The final silencer. Removing it makes the exhaust dramatically louder and rawer.",
		prerequisites = { "ExhaustPiping" },
		requirement = "Optional",
		group = "Exhaust",
	},
}

local PartSlots = {}

PartSlots.list = SLOTS
PartSlots.count = #SLOTS
PartSlots.byKey = {} :: { [string]: SlotDef }
PartSlots.byIndex = {} :: { [number]: SlotDef }

for _, slot in SLOTS do
	PartSlots.byKey[slot.key] = slot
	PartSlots.byIndex[slot.index] = slot
end

-- Display name of a slot for a given engine definition.
function PartSlots.displayName(slot: SlotDef, engine: any?): string
	if engine then
		if engine.architecture == "Rotary" and slot.names.Rotary then
			return slot.names.Rotary
		end
		if engine.fuel == "Diesel" and slot.names.Diesel then
			return slot.names.Diesel
		end
	end
	return slot.name
end

function PartSlots.prerequisitesFor(slot: SlotDef, engine: any?): { string }
	if engine and engine.fuel == "Diesel" and slot.dieselPrerequisites then
		return slot.dieselPrerequisites
	end
	return slot.prerequisites
end

return PartSlots
