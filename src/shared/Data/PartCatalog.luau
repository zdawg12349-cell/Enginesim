--!strict
-- Every installable component option, grouped by slot.
--
-- fits        which engines the part physically fits:
--               "All" | "Gas" (gasoline piston + rotary) | "PistonGas" | "Piston"
--               (gasoline + diesel piston engines) | "Diesel" | "Rotary"
-- engines     optional whitelist of engine ids (engine-specific parts)
-- minCylinders optional minimum cylinder count (piston engines)
-- fitment     "Engine": sized to one engine (ownership is per engine)
--             "Universal": bolt-on that can be reused across engines
-- pricing     "PerCylinder" (scaled by cylinder/rotor count), "PerEngine"
--             (scaled by the engine's partPriceMultiplier) or "Flat"
-- mods        simulation modifiers, interpreted per slot in Engine/BuildModel
-- tags        capabilities other parts can require (e.g. ITBReady)
-- requires    hard requirements checked by Engine/Compatibility

export type PartDef = {
	id: string,
	slot: string,
	name: string,
	description: string,
	price: number,
	pricing: string,
	fits: string,
	fitment: string,
	tier: number,
	engines: { string }?,
	minCylinders: number?,
	pros: { string },
	cons: { string },
	mods: { [string]: any },
	tags: { [string]: boolean }?,
	requires: { [string]: any }?,
	visual: { [string]: any }?,
}

local PARTS: { PartDef } = {}
local function add(slot: string, id: string, def: { [string]: any })
	def.slot = slot
	def.id = id
	def.pricing = def.pricing or "PerEngine"
	def.fitment = def.fitment or "Engine"
	def.fits = def.fits or "All"
	def.tier = def.tier or 1
	def.pros = def.pros or {}
	def.cons = def.cons or {}
	def.mods = def.mods or {}
	def.visual = def.visual or {}
	table.insert(PARTS, def :: any)
end

--------------------------------------------------------------------------------
-- 1. Block
--------------------------------------------------------------------------------
add("Block", "block_stock", {
	name = "Factory Block",
	description = "The engine's original crankcase, honed and decked.",
	price = 0,
	fits = "Piston",
	tier = 1,
	pros = { "Qualifies for Stock Block leaderboard" },
	cons = { "Limited cylinder pressure capacity" },
	mods = { strength = 1.0, heatRejection = 1.0, boreDelta = 0, massMult = 1.0 },
	tags = { StockBlock = true },
})
add("Block", "block_reinforced", {
	name = "Reinforced Closed-Deck Block",
	description = "Closed deck and a bolted girdle stop the cylinders walking under boost.",
	price = 4800,
	fits = "Piston",
	tier = 2,
	pros = { "+35% cylinder pressure capacity" },
	cons = { "Slightly worse heat transfer to coolant" },
	mods = { strength = 1.35, heatRejection = 0.97, boreDelta = 0, massMult = 1.05 },
	visual = { finish = "Machined" },
})
add("Block", "block_sleeved", {
	name = "Ductile-Iron Sleeved Block (+1.0 mm)",
	description = "Thick iron sleeves allow a 1 mm overbore and much higher pressures.",
	price = 9800,
	fits = "Piston",
	tier = 3,
	pros = { "+1.0 mm bore (more displacement)", "+60% cylinder pressure capacity" },
	cons = { "Iron sleeves hold heat (-5% heat rejection)", "Expensive" },
	mods = { strength = 1.6, heatRejection = 0.95, boreDelta = 1.0, massMult = 1.08 },
	visual = { finish = "Machined" },
})
add("Block", "block_alloy_light", {
	name = "Lightweight Alloy Block",
	description = "Thin-wall high-silicon alloy casting. Sheds heat superbly, but less forgiving under boost.",
	price = 7200,
	fits = "PistonGas",
	tier = 2,
	pros = { "-25% block mass", "+15% heat rejection" },
	cons = { "-10% cylinder pressure capacity" },
	mods = { strength = 0.9, heatRejection = 1.15, boreDelta = 0, massMult = 0.75 },
	visual = { finish = "Alloy" },
})
add("Block", "block_billet", {
	name = "Billet Race Block",
	description = "Machined from a solid forging. Built for four-digit horsepower.",
	price = 26000,
	fits = "Piston",
	tier = 4,
	pros = { "+110% cylinder pressure capacity", "+0.5 mm bore" },
	cons = { "Very expensive" },
	mods = { strength = 2.1, heatRejection = 1.05, boreDelta = 0.5, massMult = 0.95 },
	visual = { finish = "Billet" },
})
add("Block", "rblock_stock", {
	name = "Factory Iron Housing Stack",
	description = "Front, intermediate and rear iron plates sandwiching the rotor housings.",
	price = 0,
	fits = "Rotary",
	tier = 1,
	pros = { "Qualifies for Stock Block leaderboard" },
	cons = { "Housings can shift under high boost" },
	mods = { strength = 1.0, heatRejection = 1.0, boreDelta = 0, massMult = 1.0 },
	tags = { StockBlock = true },
})
add("Block", "rblock_dowelled", {
	name = "Dowelled Housing Stack",
	description = "Extra hollow dowels lock the irons and housings together.",
	price = 5200,
	fits = "Rotary",
	tier = 2,
	pros = { "+40% pressure capacity", "Housings stay aligned under boost" },
	cons = { "Machining cost" },
	mods = { strength = 1.4, heatRejection = 1.0, boreDelta = 0, massMult = 1.02 },
})
add("Block", "rblock_billet", {
	name = "Billet Irons & Housings",
	description = "Billet steel plates for extreme boost on a rotary.",
	price = 24000,
	fits = "Rotary",
	tier = 4,
	pros = { "+100% pressure capacity" },
	cons = { "Very expensive" },
	mods = { strength = 2.0, heatRejection = 1.04, boreDelta = 0, massMult = 0.95 },
	visual = { finish = "Billet" },
})

--------------------------------------------------------------------------------
-- 2. Crankshaft
--------------------------------------------------------------------------------
add("Crankshaft", "crank_stock", {
	name = "Factory Cast Crank & Flywheel",
	description = "Nodular cast crankshaft with the factory dual-mass flywheel.",
	price = 0,
	fits = "Piston",
	pros = { "Smooth idle from heavy flywheel" },
	cons = { "Heavy: slower to rev", "Moderate strength" },
	mods = { strokeMult = 1.0, inertiaMult = 1.0, strength = 1.0, rpmRating = 1.0, balance = 1.0 },
})
add("Crankshaft", "crank_forged", {
	name = "Forged 4340 Crank",
	description = "Forged chromoly steel, nitrided journals, balanced.",
	price = 3600,
	fits = "Piston",
	tier = 2,
	pros = { "+50% strength", "Better balance reduces bearing load" },
	cons = { "No change to inertia" },
	mods = { strokeMult = 1.0, inertiaMult = 1.0, strength = 1.5, rpmRating = 1.04, balance = 0.8 },
	visual = { finish = "Forged" },
})
add("Crankshaft", "crank_lightweight", {
	name = "Lightweight Knife-Edged Crank + Flywheel",
	description = "Knife-edged counterweights and a single-mass lightweight flywheel.",
	price = 5400,
	fits = "Piston",
	tier = 3,
	pros = { "-28% rotating inertia: much faster revving", "+25% strength" },
	cons = { "Lumpier idle", "Slightly more vibration" },
	mods = {
		strokeMult = 1.0,
		inertiaMult = 0.72,
		strength = 1.25,
		rpmRating = 1.06,
		balance = 0.95,
		idlePenalty = 0.1,
	},
	visual = { finish = "Machined" },
})
add("Crankshaft", "crank_stroker", {
	name = "Forged Stroker Crank (+7% stroke)",
	description = "Longer throws add displacement and midrange torque.",
	price = 6400,
	fits = "Piston",
	tier = 3,
	pros = { "+7% displacement", "More torque everywhere", "+35% strength" },
	cons = { "Higher piston speed lowers safe RPM", "+8% inertia" },
	mods = { strokeMult = 1.07, inertiaMult = 1.08, strength = 1.35, rpmRating = 0.95, balance = 0.85 },
	visual = { finish = "Forged" },
})
add("Crankshaft", "crank_billet", {
	name = "Billet Race Crank",
	description = "Machined from billet with gun-drilled pins. The strongest option available.",
	price = 14500,
	fits = "Piston",
	tier = 4,
	pros = { "+100% strength", "-18% inertia", "Best balance" },
	cons = { "Very expensive" },
	mods = { strokeMult = 1.0, inertiaMult = 0.82, strength = 2.0, rpmRating = 1.1, balance = 0.6 },
	visual = { finish = "Billet" },
})
add("Crankshaft", "eshaft_stock", {
	name = "Factory Eccentric Shaft",
	description = "Hardened steel e-shaft with one lobe per rotor and a stock flywheel.",
	price = 0,
	fits = "Rotary",
	pros = { "Smooth idle" },
	cons = { "Flexes at very high RPM" },
	mods = { strokeMult = 1.0, inertiaMult = 1.0, strength = 1.0, rpmRating = 1.0, balance = 1.0 },
})
add("Crankshaft", "eshaft_lightweight", {
	name = "Lightweight E-Shaft & Flywheel",
	description = "Lightened counterweights and a chromoly flywheel.",
	price = 4200,
	fits = "Rotary",
	tier = 3,
	pros = { "-22% inertia", "+20% strength" },
	cons = { "Lumpier idle" },
	mods = {
		strokeMult = 1.0,
		inertiaMult = 0.78,
		strength = 1.2,
		rpmRating = 1.04,
		balance = 0.95,
		idlePenalty = 0.08,
	},
})
add("Crankshaft", "eshaft_billet", {
	name = "Billet E-Shaft with Front Support",
	description = "Billet shaft plus a front support bearing to stop flex above 10,000 RPM.",
	price = 11500,
	fits = "Rotary",
	tier = 4,
	pros = { "+90% strength", "+8% RPM capability" },
	cons = { "Expensive" },
	mods = { strokeMult = 1.0, inertiaMult = 0.85, strength = 1.9, rpmRating = 1.08, balance = 0.7 },
	visual = { finish = "Billet" },
})

--------------------------------------------------------------------------------
-- 3. Main bearings & caps
--------------------------------------------------------------------------------
add("MainBearings", "bearings_stock", {
	name = "Factory Bi-Metal Bearings",
	description = "OEM shells with cast main caps.",
	price = 0,
	fits = "Piston",
	pros = { "Quiet and reliable at stock power" },
	cons = { "Modest load capacity" },
	mods = { loadCapacity = 1.0, frictionMult = 1.0, oilDemand = 1.0, capStrength = 1.0 },
})
add("MainBearings", "bearings_trimetal", {
	name = "Tri-Metal Performance Bearings",
	description = "Copper-lead intermediate layer for higher load tolerance.",
	price = 900,
	fits = "Piston",
	tier = 2,
	pros = { "+30% load capacity" },
	cons = { "None significant" },
	mods = { loadCapacity = 1.3, frictionMult = 0.99, oilDemand = 1.0, capStrength = 1.0 },
})
add("MainBearings", "bearings_coated", {
	name = "Coated Race Bearings",
	description = "Dry-film coated shells with extra clearance for high RPM.",
	price = 1600,
	fits = "Piston",
	tier = 3,
	pros = { "-5% bearing friction", "+20% load capacity" },
	cons = { "Wider clearance needs more oil pressure" },
	mods = { loadCapacity = 1.2, frictionMult = 0.95, oilDemand = 1.08, capStrength = 1.0 },
})
add("MainBearings", "bearings_girdle", {
	name = "Billet Main Caps & Girdle",
	description = "Billet steel caps tied together with a main girdle and race bearings.",
	price = 3900,
	fits = "Piston",
	tier = 4,
	pros = { "+60% load capacity", "Stiffens the block (+15% strength)" },
	cons = { "Expensive" },
	mods = { loadCapacity = 1.6, frictionMult = 0.98, oilDemand = 1.02, capStrength = 1.15 },
	visual = { finish = "Billet" },
})
add("MainBearings", "rbearings_stock", {
	name = "Factory Main Bearings & Stationary Gears",
	description = "OEM main bearings pressed into the stationary gears.",
	price = 0,
	fits = "Rotary",
	pros = { "Reliable at stock power" },
	cons = { "Stock gears dislike big power" },
	mods = { loadCapacity = 1.0, frictionMult = 1.0, oilDemand = 1.0, capStrength = 1.0 },
})
add("MainBearings", "rbearings_race", {
	name = "Race Bearings & Steel Stationary Gears",
	description = "Hardened steel stationary gears with race bearings.",
	price = 2100,
	fits = "Rotary",
	tier = 3,
	pros = { "+40% load capacity" },
	cons = { "Costly" },
	mods = { loadCapacity = 1.4, frictionMult = 0.99, oilDemand = 1.0, capStrength = 1.05 },
})
add("MainBearings", "rbearings_coated", {
	name = "Coated Low-Friction Mains",
	description = "Friction-reducing coating for high-RPM rotaries.",
	price = 1500,
	fits = "Rotary",
	tier = 2,
	pros = { "-5% friction", "+20% load capacity" },
	cons = { "Needs more oil pressure" },
	mods = { loadCapacity = 1.2, frictionMult = 0.95, oilDemand = 1.06, capStrength = 1.0 },
})

--------------------------------------------------------------------------------
-- 4. Connecting rods / rotor bearings
--------------------------------------------------------------------------------
add("ConnectingRods", "rods_stock", {
	name = "Factory Powdered-Metal Rods",
	description = "Cracked-cap sintered rods. Fine for stock power.",
	price = 0,
	pricing = "PerCylinder",
	fits = "Piston",
	pros = { "Inexpensive" },
	cons = { "Weakest option: the usual failure point when over-revved" },
	mods = { massMult = 1.0, strength = 1.0, rpmMult = 1.0 },
})
add("ConnectingRods", "rods_forged", {
	name = "Forged I-Beam Rods",
	description = "Forged 4340 I-beam rods with upgraded bolts.",
	price = 520,
	pricing = "PerCylinder",
	fits = "Piston",
	tier = 2,
	pros = { "+45% strength" },
	cons = { "Same mass as stock" },
	mods = { massMult = 0.98, strength = 1.45, rpmMult = 1.03 },
	visual = { finish = "Forged" },
})
add("ConnectingRods", "rods_hbeam_light", {
	name = "Lightweight H-Beam Rods",
	description = "Lightened H-beam design for high-RPM naturally aspirated builds.",
	price = 780,
	pricing = "PerCylinder",
	fits = "Piston",
	tier = 3,
	pros = { "-15% reciprocating mass", "+30% strength", "Higher safe RPM" },
	cons = { "Less boost-tolerant than heavy-duty rods" },
	mods = { massMult = 0.85, strength = 1.3, rpmMult = 1.07 },
	visual = { finish = "Machined" },
})
add("ConnectingRods", "rods_hbeam_hd", {
	name = "Heavy-Duty H-Beam Rods",
	description = "Thick-section H-beams with 7/16in bolts for big boost and diesel torque.",
	price = 820,
	pricing = "PerCylinder",
	fits = "Piston",
	tier = 3,
	pros = { "+100% strength" },
	cons = { "+10% reciprocating mass: lower RPM ceiling" },
	mods = { massMult = 1.1, strength = 2.0, rpmMult = 0.97 },
	visual = { finish = "Forged" },
})
add("ConnectingRods", "rods_titanium", {
	name = "Titanium Race Rods",
	description = "Titanium alloy rods: the lightest and among the strongest.",
	price = 1900,
	pricing = "PerCylinder",
	fits = "PistonGas",
	tier = 4,
	pros = { "-30% reciprocating mass", "+50% strength", "Highest RPM ceiling" },
	cons = { "Very expensive" },
	mods = { massMult = 0.7, strength = 1.5, rpmMult = 1.12 },
	visual = { finish = "Titanium" },
})
add("ConnectingRods", "rotorbrg_stock", {
	name = "Factory Rotor Bearings",
	description = "Bearings pressed into each rotor, riding on the e-shaft lobes.",
	price = 0,
	pricing = "PerCylinder",
	fits = "Rotary",
	pros = { "Inexpensive" },
	cons = { "Limited load capacity" },
	mods = { massMult = 1.0, strength = 1.0, rpmMult = 1.0 },
})
add("ConnectingRods", "rotorbrg_race", {
	name = "Race Rotor Bearings",
	description = "Higher load rating rotor bearings for boosted rotaries.",
	price = 650,
	pricing = "PerCylinder",
	fits = "Rotary",
	tier = 3,
	pros = { "+40% strength" },
	cons = { "Costly" },
	mods = { massMult = 1.0, strength = 1.4, rpmMult = 1.04 },
})
add("ConnectingRods", "rotorbrg_coated", {
	name = "Coated Rotor Bearings",
	description = "Low-friction coating for sustained high RPM.",
	price = 480,
	pricing = "PerCylinder",
	fits = "Rotary",
	tier = 2,
	pros = { "+20% strength", "+3% RPM capability" },
	cons = { "Modest gains" },
	mods = { massMult = 1.0, strength = 1.2, rpmMult = 1.03 },
})

--------------------------------------------------------------------------------
-- 5. Pistons / rotors
--------------------------------------------------------------------------------
add("Pistons", "pistons_stock", {
	name = "Factory Cast Pistons",
	description = "Hypereutectic cast pistons with standard rings.",
	price = 0,
	pricing = "PerCylinder",
	fits = "PistonGas",
	pros = { "Quiet, low friction" },
	cons = { "Crack under sustained knock or high EGT" },
	mods = { crDelta = 0, strength = 1.0, knockResist = 0, massMult = 1.0, egtLimit = 940, ringFriction = 1.0 },
})
add("Pistons", "pistons_forged", {
	name = "Forged Low-Compression Pistons",
	description = "2618 forged pistons with a dished crown: built for boost.",
	price = 460,
	pricing = "PerCylinder",
	fits = "PistonGas",
	tier = 2,
	pros = { "+60% strength", "+1.5 deg knock margin", "Tolerates higher EGT" },
	cons = { "-1.0 compression ratio (less NA power)", "+5% mass" },
	mods = { crDelta = -1.0, strength = 1.6, knockResist = 1.5, massMult = 1.05, egtLimit = 1000, ringFriction = 1.02 },
	visual = { finish = "Forged", crown = "Dish" },
})
add("Pistons", "pistons_highcomp", {
	name = "Lightweight High-Compression Pistons",
	description = "Short-skirt domed pistons for naturally aspirated power.",
	price = 520,
	pricing = "PerCylinder",
	fits = "PistonGas",
	tier = 3,
	pros = { "+1.2 compression ratio", "-12% mass" },
	cons = { "-1.0 deg knock margin", "Poor choice for boost" },
	mods = { crDelta = 1.2, strength = 1.2, knockResist = -1.0, massMult = 0.88, egtLimit = 950, ringFriction = 0.96 },
	visual = { finish = "Machined", crown = "Dome" },
})
add("Pistons", "pistons_race", {
	name = "Coated Race Pistons",
	description = "Forged, thermal-barrier coated crowns and low-tension rings.",
	price = 980,
	pricing = "PerCylinder",
	fits = "PistonGas",
	tier = 4,
	pros = { "+90% strength", "+1.0 deg knock margin", "Low ring friction", "+0.5 compression" },
	cons = { "Expensive" },
	mods = { crDelta = 0.5, strength = 1.9, knockResist = 1.0, massMult = 0.92, egtLimit = 1050, ringFriction = 0.92 },
	visual = { finish = "Coated", crown = "Flat" },
})
add("Pistons", "dpistons_stock", {
	name = "Factory Diesel Pistons",
	description = "Cast pistons with a re-entrant combustion bowl and cooling gallery.",
	price = 0,
	pricing = "PerCylinder",
	fits = "Diesel",
	pros = { "Designed for compression ignition" },
	cons = { "Moderate peak pressure capacity" },
	mods = { crDelta = 0, strength = 1.0, knockResist = 0, massMult = 1.0, egtLimit = 780, ringFriction = 1.0 },
	visual = { crown = "Bowl" },
})
add("Pistons", "dpistons_forged", {
	name = "Forged Diesel Pistons",
	description = "Forged aluminium with a larger bowl and lowered compression.",
	price = 620,
	pricing = "PerCylinder",
	fits = "Diesel",
	tier = 2,
	pros = { "+50% strength", "Higher EGT tolerance" },
	cons = { "-0.5 compression (harder cold starts)" },
	mods = { crDelta = -0.5, strength = 1.5, knockResist = 0.5, massMult = 1.04, egtLimit = 830, ringFriction = 1.0 },
	visual = { finish = "Forged", crown = "Bowl" },
})
add("Pistons", "dpistons_steel", {
	name = "Steel Monotherm Pistons",
	description = "One-piece forged steel pistons as used in heavy-duty racing diesels.",
	price = 1100,
	pricing = "PerCylinder",
	fits = "Diesel",
	tier = 4,
	pros = { "+120% strength", "+80 C EGT tolerance" },
	cons = { "+25% mass (lower RPM ceiling)" },
	mods = { crDelta = 0, strength = 2.2, knockResist = 1.0, massMult = 1.25, egtLimit = 860, ringFriction = 1.03 },
	visual = { finish = "Steel", crown = "Bowl" },
})
add("Pistons", "dpistons_coated", {
	name = "Ceramic-Coated Diesel Pistons",
	description = "Thermal barrier coated crowns keep heat in the gas, not the piston.",
	price = 760,
	pricing = "PerCylinder",
	fits = "Diesel",
	tier = 3,
	pros = { "+30% strength", "+50 C EGT tolerance", "Slightly more efficient" },
	cons = { "Hotter exhaust" },
	mods = {
		crDelta = 0,
		strength = 1.3,
		knockResist = 0.5,
		massMult = 1.0,
		egtLimit = 830,
		ringFriction = 0.98,
		efficiency = 1.01,
	},
	visual = { finish = "Coated", crown = "Bowl" },
})
add("Pistons", "rotors_stock", {
	name = "Factory Rotors",
	description = "Cast rotors with stock recesses.",
	price = 0,
	pricing = "PerCylinder",
	fits = "Rotary",
	pros = { "Balanced from factory" },
	cons = { "Moderate detonation tolerance" },
	mods = { crDelta = 0, strength = 1.0, knockResist = 0, massMult = 1.0, egtLimit = 980, ringFriction = 1.0 },
})
add("Pistons", "rotors_light", {
	name = "Lightweight Rotors",
	description = "Lightened, rebalanced rotors.",
	price = 1400,
	pricing = "PerCylinder",
	fits = "Rotary",
	tier = 3,
	pros = { "-15% rotating mass", "Faster response" },
	cons = { "Slightly weaker" },
	mods = { crDelta = 0, strength = 0.95, knockResist = 0, massMult = 0.85, egtLimit = 980, ringFriction = 0.98 },
})
add("Pistons", "rotors_highcomp", {
	name = "High-Compression Rotors",
	description = "Shallow recesses raise compression for NA builds.",
	price = 1200,
	pricing = "PerCylinder",
	fits = "Rotary",
	tier = 2,
	pros = { "+0.7 compression" },
	cons = { "-1 deg knock margin" },
	mods = { crDelta = 0.7, strength = 1.0, knockResist = -1.0, massMult = 1.0, egtLimit = 980, ringFriction = 1.0 },
})
add("Pistons", "rotors_race", {
	name = "Race-Balanced Rotors",
	description = "Clearanced, hardened and race-balanced for boost.",
	price = 2200,
	pricing = "PerCylinder",
	fits = "Rotary",
	tier = 4,
	pros = { "+60% strength", "+1 deg knock margin" },
	cons = { "Expensive" },
	mods = { crDelta = -0.3, strength = 1.6, knockResist = 1.0, massMult = 0.95, egtLimit = 1040, ringFriction = 0.97 },
})

--------------------------------------------------------------------------------
-- 6. Cylinder head / rotor housings
--------------------------------------------------------------------------------
add("CylinderHead", "head_stock", {
	name = "Factory Cylinder Head",
	description = "As-cast ports and stock valves.",
	price = 0,
	fits = "PistonGas",
	pros = { "Good low-RPM port velocity" },
	cons = { "Runs out of flow at high RPM", "Supports up to street cams" },
	mods = { flowMult = 1.0, rpmShift = 0, crDelta = 0, knockResist = 0, maxRpmMult = 1.0, camTier = 2 },
})
add("CylinderHead", "head_ported", {
	name = "Ported & Polished Head",
	description = "Hand-blended ports and a three-angle valve job.",
	price = 3200,
	fits = "PistonGas",
	tier = 2,
	pros = { "+6% airflow", "Power peak +250 RPM", "Supports high-lift cams" },
	cons = { "Slight loss of low-RPM velocity" },
	mods = { flowMult = 1.06, rpmShift = 250, crDelta = 0, knockResist = 0, maxRpmMult = 1.0, camTier = 3 },
	visual = { finish = "Polished" },
})
add("CylinderHead", "head_bigvalve", {
	name = "Big-Valve Head",
	description = "Oversize valves, CNC ports, ready for individual throttle bodies.",
	price = 6800,
	fits = "PistonGas",
	tier = 3,
	pros = { "+12% airflow", "Power peak +500 RPM", "Supports all cams", "ITB-ready" },
	cons = { "Weaker low-RPM torque" },
	mods = {
		flowMult = 1.12,
		rpmShift = 500,
		crDelta = 0,
		knockResist = 0,
		maxRpmMult = 1.03,
		camTier = 4,
		lowEndLoss = 0.03,
	},
	tags = { ITBReady = true },
	visual = { finish = "CNC" },
})
add("CylinderHead", "head_race", {
	name = "CNC Race Head",
	description = "Fully CNC-machined ports and chambers with improved quench.",
	price = 12500,
	fits = "PistonGas",
	tier = 4,
	pros = { "+17% airflow", "Power peak +700 RPM", "+0.5 deg knock margin (better chamber)", "ITB-ready" },
	cons = { "Very expensive", "Weaker low-RPM torque" },
	mods = {
		flowMult = 1.17,
		rpmShift = 700,
		crDelta = 0.2,
		knockResist = 0.5,
		maxRpmMult = 1.05,
		camTier = 4,
		lowEndLoss = 0.04,
	},
	tags = { ITBReady = true },
	visual = { finish = "CNC" },
})
add("CylinderHead", "dhead_stock", {
	name = "Factory Diesel Head",
	description = "Four-valve head with central injector bores and glow-plug ports.",
	price = 0,
	fits = "Diesel",
	pros = { "Strong swirl for clean combustion" },
	cons = { "Restrictive above 3,500 RPM" },
	mods = { flowMult = 1.0, rpmShift = 0, crDelta = 0, knockResist = 0, maxRpmMult = 1.0, camTier = 2 },
})
add("CylinderHead", "dhead_ported", {
	name = "Ported Diesel Head",
	description = "Ports reshaped for flow while keeping swirl.",
	price = 3400,
	fits = "Diesel",
	tier = 2,
	pros = { "+7% airflow", "Cooler EGT" },
	cons = { "Slightly less swirl at idle" },
	mods = { flowMult = 1.07, rpmShift = 150, crDelta = 0, knockResist = 0, maxRpmMult = 1.0, camTier = 3 },
})
add("CylinderHead", "dhead_race", {
	name = "Race Diesel Head (O-ringed)",
	description = "Big ports, fire-ringed for big boost and timing.",
	price = 8200,
	fits = "Diesel",
	tier = 4,
	pros = { "+14% airflow", "+0.5 deg timing margin" },
	cons = { "Expensive" },
	mods = { flowMult = 1.14, rpmShift = 300, crDelta = 0, knockResist = 0.5, maxRpmMult = 1.03, camTier = 4 },
	visual = { finish = "CNC" },
})
add("CylinderHead", "rhousing_stock", {
	name = "Factory Rotor Housings",
	description = "Chrome-lined trochoid housings with peripheral spark plug holes.",
	price = 0,
	fits = "Rotary",
	pros = { "Factory sealing" },
	cons = { "Lining wears with heat and RPM" },
	mods = { flowMult = 1.0, rpmShift = 0, crDelta = 0, knockResist = 0, maxRpmMult = 1.0, camTier = 4 },
})
add("CylinderHead", "rhousing_rechromed", {
	name = "Re-Chromed Housings",
	description = "Fresh hard-chrome lining for perfect apex seal contact.",
	price = 2600,
	fits = "Rotary",
	tier = 2,
	pros = { "+3% compression retention", "Slower seal wear" },
	cons = { "No airflow gain" },
	mods = {
		flowMult = 1.02,
		rpmShift = 0,
		crDelta = 0.2,
		knockResist = 0,
		maxRpmMult = 1.02,
		camTier = 4,
		sealWear = 0.8,
	},
})
add("CylinderHead", "rhousing_ceramic", {
	name = "Ceramic-Coated Housings",
	description = "Ceramic coating resists heat and detonation damage.",
	price = 6400,
	fits = "Rotary",
	tier = 4,
	pros = { "+1 deg knock margin", "Slow seal wear", "Higher EGT tolerance" },
	cons = { "Expensive" },
	mods = {
		flowMult = 1.02,
		rpmShift = 0,
		crDelta = 0.2,
		knockResist = 1.0,
		maxRpmMult = 1.04,
		camTier = 4,
		sealWear = 0.6,
	},
})

--------------------------------------------------------------------------------
-- 7. Head gasket & fasteners / housing seals
--------------------------------------------------------------------------------
add("HeadGasket", "gasket_stock", {
	name = "Factory Gasket & Torque-to-Yield Bolts",
	description = "Composite gasket with single-use stretch bolts.",
	price = 0,
	fits = "Piston",
	pros = { "Seals well at stock pressure" },
	cons = { "First thing to fail with big boost or overheating" },
	mods = { clamp = 1.0, crDelta = 0 },
	visual = { fasteners = "Bolts" },
})
add("HeadGasket", "gasket_mls", {
	name = "MLS Steel Gasket",
	description = "Multi-layer steel gasket.",
	price = 450,
	fits = "Piston",
	tier = 2,
	pros = { "+30% clamping capacity" },
	cons = { "Needs a perfect deck finish" },
	mods = { clamp = 1.3, crDelta = 0 },
	visual = { fasteners = "Bolts" },
})
add("HeadGasket", "gasket_mls_studs", {
	name = "MLS Gasket + Chromoly Head Studs",
	description = "MLS gasket clamped with high-tensile studs and nuts.",
	price = 1400,
	fits = "Piston",
	tier = 3,
	pros = { "+70% clamping capacity", "Studs install before the head" },
	cons = { "Costly" },
	mods = { clamp = 1.7, crDelta = 0 },
	visual = { fasteners = "Studs" },
})
add("HeadGasket", "gasket_mls_thick", {
	name = "Thick MLS Gasket + Studs (1.6 mm)",
	description = "Thicker gasket lowers compression for big-boost builds.",
	price = 1500,
	fits = "Piston",
	tier = 3,
	pros = { "+75% clamping capacity", "-0.6 compression for more boost headroom" },
	cons = { "Lower NA efficiency" },
	mods = { clamp = 1.75, crDelta = -0.6 },
	visual = { fasteners = "Studs" },
})
add("HeadGasket", "gasket_copper", {
	name = "O-Ringed Copper Gasket + Race Studs",
	description = "Receiver-grooved block with copper gasket and wire rings.",
	price = 3200,
	fits = "Piston",
	tier = 4,
	pros = { "+130% clamping capacity" },
	cons = { "Slight coolant seep: -3% cooling", "Expensive" },
	mods = { clamp = 2.3, crDelta = 0, coolingPenalty = 0.03 },
	visual = { fasteners = "Studs" },
})
add("HeadGasket", "seals_stock", {
	name = "Factory Housing Seals & Tension Bolts",
	description = "Rubber coolant O-rings and stock tension bolts.",
	price = 0,
	fits = "Rotary",
	pros = { "Inexpensive" },
	cons = { "Coolant seals fail when overheated or over-boosted" },
	mods = { clamp = 1.0, crDelta = 0 },
	visual = { fasteners = "Bolts" },
})
add("HeadGasket", "seals_viton", {
	name = "Viton Seals & Uprated Tension Bolts",
	description = "High-temperature Viton coolant seals.",
	price = 900,
	fits = "Rotary",
	tier = 2,
	pros = { "+40% clamping capacity", "Tolerates higher coolant temps" },
	cons = { "None significant" },
	mods = { clamp = 1.4, crDelta = 0, heatTolerance = 6 },
	visual = { fasteners = "Bolts" },
})
add("HeadGasket", "seals_race", {
	name = "Race Tension Studs & Seals",
	description = "Studded housings with race seals for big boost.",
	price = 2400,
	fits = "Rotary",
	tier = 4,
	pros = { "+90% clamping capacity" },
	cons = { "Expensive" },
	mods = { clamp = 1.9, crDelta = 0, heatTolerance = 8 },
	visual = { fasteners = "Studs" },
})

--------------------------------------------------------------------------------
-- 8. Camshafts / port timing
--------------------------------------------------------------------------------
add("Camshaft", "cam_stock", {
	name = "Factory Camshafts",
	description = "Mild lift and duration for a smooth idle and broad torque.",
	price = 0,
	fits = "PistonGas",
	pros = { "Glass-smooth idle", "Broad torque curve" },
	cons = { "Runs out of breath at high RPM" },
	mods = { rpmShift = 0, widthMult = 1.0, lift = 1.0, idleQuality = 1.0, springReq = 1, headTier = 1 },
})
add("Camshaft", "cam_street", {
	name = "Street Performance Cams",
	description = "A little more lift and duration. Still daily-driver friendly.",
	price = 1300,
	fits = "PistonGas",
	tier = 2,
	pros = { "+4% airflow", "Power peak +400 RPM" },
	cons = { "Slightly lumpier idle" },
	mods = { rpmShift = 400, widthMult = 1.0, lift = 1.04, idleQuality = 0.88, springReq = 1, headTier = 1 },
})
add("Camshaft", "cam_highlift", {
	name = "High-Lift Performance Cams",
	description = "Big lift and long duration. Needs uprated springs and a ported head.",
	price = 2600,
	fits = "PistonGas",
	tier = 3,
	pros = { "+9% airflow", "Power peak +800 RPM" },
	cons = { "Noticeably lumpy idle", "Needs uprated valve springs", "Narrower powerband" },
	mods = { rpmShift = 800, widthMult = 0.95, lift = 1.09, idleQuality = 0.68, springReq = 2, headTier = 3 },
	requires = { headTier = 3 },
})
add("Camshaft", "cam_race", {
	name = "Aggressive Race Cams",
	description = "Wild overlap and lift. Idles like a race car and comes alive high in the rev range.",
	price = 4200,
	fits = "PistonGas",
	tier = 4,
	pros = { "+13% airflow", "Power peak +1,300 RPM", "Aggressive lumpy idle sound" },
	cons = { "Poor low-RPM torque", "Needs race valve springs and a big-valve head", "Lots of overrun pops" },
	mods = {
		rpmShift = 1300,
		widthMult = 0.88,
		lift = 1.13,
		idleQuality = 0.42,
		springReq = 3,
		headTier = 4,
		popBias = 0.25,
	},
	requires = { headTier = 4 },
})
add("Camshaft", "cam_dual_stock", {
	name = "Factory Dual-Profile Cams",
	description = "A mild low-RPM lobe and a wild high-RPM lobe, switched by oil pressure at the crossover RPM.",
	price = 0,
	fits = "PistonGas",
	engines = { "i4_hr_20" },
	pros = { "Docile below crossover", "Screams above it" },
	cons = { "Specific to the Kestrel R head" },
	mods = {
		rpmShift = 0,
		widthMult = 1.0,
		lift = 1.0,
		idleQuality = 0.95,
		springReq = 1,
		headTier = 1,
		variable = {
			crossover = 5800,
			low = { rpmShift = -900, lift = 0.97, widthMult = 1.1 },
			high = { rpmShift = 600, lift = 1.08, widthMult = 0.95 },
		},
	},
})
add("Camshaft", "cam_dual_race", {
	name = "Race Dual-Profile Cams",
	description = "Aggressive high lobe with a retuned low lobe.",
	price = 3400,
	fits = "PistonGas",
	engines = { "i4_hr_20" },
	tier = 4,
	pros = { "+6% high-cam airflow", "Crossover can run higher" },
	cons = { "Needs uprated springs", "Lumpier idle" },
	mods = {
		rpmShift = 0,
		widthMult = 1.0,
		lift = 1.0,
		idleQuality = 0.8,
		springReq = 3,
		headTier = 1,
		popBias = 0.15,
		variable = {
			crossover = 6200,
			low = { rpmShift = -700, lift = 0.99, widthMult = 1.05 },
			high = { rpmShift = 1200, lift = 1.14, widthMult = 0.9 },
		},
	},
})
add("Camshaft", "dcam_stock", {
	name = "Factory Diesel Cams",
	description = "Low overlap for strong swirl and cold starting.",
	price = 0,
	fits = "Diesel",
	pros = { "Clean, smooth idle" },
	cons = { "Restrictive at the top end" },
	mods = { rpmShift = 0, widthMult = 1.0, lift = 1.0, idleQuality = 1.0, springReq = 1, headTier = 1 },
})
add("Camshaft", "dcam_perf", {
	name = "Performance Diesel Cams",
	description = "More duration for better high-RPM breathing.",
	price = 1500,
	fits = "Diesel",
	tier = 2,
	pros = { "+4% airflow", "Power peak +250 RPM" },
	cons = { "Slightly more smoke at idle" },
	mods = { rpmShift = 250, widthMult = 1.0, lift = 1.04, idleQuality = 0.92, springReq = 1, headTier = 1 },
})
add("Camshaft", "dcam_race", {
	name = "Race Diesel Cams",
	description = "Built for compound-turbo pulling engines.",
	price = 2900,
	fits = "Diesel",
	tier = 4,
	pros = { "+8% airflow", "Power peak +500 RPM" },
	cons = { "Lumpy idle", "Needs uprated springs", "Needs a ported head" },
	mods = { rpmShift = 500, widthMult = 0.95, lift = 1.08, idleQuality = 0.75, springReq = 2, headTier = 3 },
	requires = { headTier = 3 },
})
add("Camshaft", "port_stock", {
	name = "Factory Side Ports",
	description = "Stock side intake port timing.",
	price = 0,
	fits = "Rotary",
	pros = { "Smooth idle", "Good low-end" },
	cons = { "Limits top-end airflow" },
	mods = { rpmShift = 0, widthMult = 1.0, lift = 1.0, idleQuality = 1.0, springReq = 0, headTier = 1 },
})
add("Camshaft", "port_street", {
	name = "Street Port",
	description = "Enlarged side ports with mild timing changes.",
	price = 1800,
	fits = "Rotary",
	tier = 2,
	pros = { "+5% airflow", "Power peak +500 RPM" },
	cons = { "Slightly choppier idle" },
	mods = { rpmShift = 500, widthMult = 1.0, lift = 1.05, idleQuality = 0.82, springReq = 0, headTier = 1 },
})
add("Camshaft", "port_bridge", {
	name = "Bridge Port",
	description = "A second port opening bridged across the side housing: the famous 'brap brap' idle.",
	price = 3600,
	fits = "Rotary",
	tier = 3,
	pros = { "+12% airflow", "Power peak +1,200 RPM", "Iconic choppy idle" },
	cons = { "Weak below 4,000 RPM", "Unstable idle" },
	mods = {
		rpmShift = 1200,
		widthMult = 0.9,
		lift = 1.12,
		idleQuality = 0.4,
		springReq = 0,
		headTier = 1,
		popBias = 0.3,
	},
})
add("Camshaft", "port_peripheral", {
	name = "Peripheral Port",
	description = "Intake ports through the rotor housing itself. Pure race engine.",
	price = 5800,
	fits = "Rotary",
	tier = 4,
	pros = { "+18% airflow", "Power peak +2,000 RPM" },
	cons = { "Almost no low-end torque", "Barely idles" },
	mods = {
		rpmShift = 2000,
		widthMult = 0.8,
		lift = 1.18,
		idleQuality = 0.25,
		springReq = 0,
		headTier = 1,
		popBias = 0.4,
	},
})

--------------------------------------------------------------------------------
-- 9. Valvetrain / apex seals
--------------------------------------------------------------------------------
add("Valvetrain", "valves_stock", {
	name = "Factory Valves & Springs",
	description = "Single springs with steel retainers.",
	price = 0,
	fits = "Piston",
	pros = { "Low friction" },
	cons = { "Float near the stock redline with aggressive cams" },
	mods = { floatMult = 1.0, springRate = 1, frictionMult = 1.0 },
})
add("Valvetrain", "valves_uprated", {
	name = "Uprated Valve Springs",
	description = "Higher seat pressure springs.",
	price = 700,
	fits = "Piston",
	tier = 2,
	pros = { "+6% valve float RPM", "Supports high-lift cams" },
	cons = { "+2% valvetrain friction" },
	mods = { floatMult = 1.06, springRate = 2, frictionMult = 1.02 },
})
add("Valvetrain", "valves_dual_ti", {
	name = "Dual Springs & Titanium Retainers",
	description = "Dual springs, titanium retainers and hardened keepers.",
	price = 1600,
	fits = "Piston",
	tier = 3,
	pros = { "+12% valve float RPM", "Supports race cams" },
	cons = { "+3% valvetrain friction", "Louder valvetrain" },
	mods = { floatMult = 1.12, springRate = 3, frictionMult = 1.03, noise = 0.15 },
})
add("Valvetrain", "valves_race", {
	name = "Titanium Valves & Beehive Springs",
	description = "Lightweight titanium valves let lighter springs control them at very high RPM.",
	price = 3900,
	fits = "PistonGas",
	tier = 4,
	pros = { "+18% valve float RPM", "Supports race cams", "Low friction" },
	cons = { "Expensive" },
	mods = { floatMult = 1.18, springRate = 3, frictionMult = 1.0 },
})
add("Valvetrain", "apex_stock", {
	name = "Factory 2-Piece Apex Seals",
	description = "Cast iron apex seals with stock side and corner seals.",
	price = 0,
	fits = "Rotary",
	pros = { "Inexpensive" },
	cons = { "Brittle under detonation" },
	mods = { floatMult = 1.0, springRate = 1, frictionMult = 1.0, sealStrength = 1.0 },
})
add("Valvetrain", "apex_3piece", {
	name = "3-Piece Apex Seals",
	description = "Three-piece design keeps better housing contact.",
	price = 1300,
	fits = "Rotary",
	tier = 2,
	pros = { "+30% seal strength", "+2% compression" },
	cons = { "Slightly more friction" },
	mods = { floatMult = 1.0, springRate = 1, frictionMult = 1.02, sealStrength = 1.3, compressionBonus = 0.02 },
})
add("Valvetrain", "apex_ceramic", {
	name = "Ceramic Apex Seals",
	description = "Silicon-nitride seals that shrug off detonation.",
	price = 3200,
	fits = "Rotary",
	tier = 4,
	pros = { "+60% seal strength", "+8% RPM capability" },
	cons = { "Expensive" },
	mods = { floatMult = 1.08, springRate = 1, frictionMult = 0.98, sealStrength = 1.6 },
})
add("Valvetrain", "apex_race", {
	name = "Race Apex & Side Seals",
	description = "Low-friction race seals for sustained 10,000 RPM.",
	price = 2700,
	fits = "Rotary",
	tier = 3,
	pros = { "+40% seal strength", "+12% RPM capability", "-3% friction" },
	cons = { "Wear faster on the street" },
	mods = { floatMult = 1.12, springRate = 1, frictionMult = 0.97, sealStrength = 1.4 },
})

--------------------------------------------------------------------------------
-- 10. Timing drive & covers
--------------------------------------------------------------------------------
add("Timing", "timing_stock", {
	name = "Factory Timing Drive & Covers",
	description = "Factory chain or belt, guides, front cover and valve covers.",
	price = 0,
	fits = "Piston",
	pros = { "Quiet" },
	cons = { "Stretches if repeatedly over-revved" },
	mods = { rpmLimitMult = 1.0, frictionMult = 1.0, gearWhine = 0 },
})
add("Timing", "timing_hd", {
	name = "Heavy-Duty Chain & Tensioner",
	description = "Duplex chain, billet guides and a hydraulic tensioner.",
	price = 950,
	fits = "Piston",
	tier = 2,
	pros = { "+5% timing drive RPM limit" },
	cons = { "+1% friction" },
	mods = { rpmLimitMult = 1.05, frictionMult = 1.01, gearWhine = 0 },
})
add("Timing", "timing_gear", {
	name = "Gear-Drive Timing Set",
	description = "Straight-cut gear train in place of the chain. Unbreakable and wonderfully whiny.",
	price = 3800,
	fits = "Piston",
	tier = 4,
	pros = { "+15% timing drive RPM limit", "Exact cam timing", "Racing gear whine" },
	cons = { "+2% friction", "Loud" },
	mods = { rpmLimitMult = 1.15, frictionMult = 1.02, gearWhine = 1 },
	visual = { finish = "Billet" },
})
add("Timing", "timing_race_belt", {
	name = "Race Belt & Adjustable Cam Gears",
	description = "Kevlar belt with billet vernier pulleys.",
	price = 1700,
	fits = "PistonGas",
	tier = 3,
	pros = { "+8% timing drive RPM limit", "-2% friction", "Lighter" },
	cons = { "Belt needs inspection" },
	mods = { rpmLimitMult = 1.08, frictionMult = 0.98, gearWhine = 0 },
})
add("Timing", "omp_stock", {
	name = "Factory Oil Metering Pump & Front Cover",
	description = "Mechanical metering pump feeds oil to the apex seals.",
	price = 0,
	fits = "Rotary",
	pros = { "Reliable" },
	cons = { "Under-lubricates seals at sustained high RPM" },
	mods = { rpmLimitMult = 1.0, frictionMult = 1.0, gearWhine = 0, sealWear = 1.0 },
})
add("Timing", "omp_premix", {
	name = "Premix Conversion & Front Cover",
	description = "Two-stroke oil mixed into the fuel lubricates the seals directly.",
	price = 600,
	fits = "Rotary",
	tier = 2,
	pros = { "Better seal lubrication", "-2% friction" },
	cons = { "Smokier exhaust" },
	mods = { rpmLimitMult = 1.03, frictionMult = 0.98, gearWhine = 0, sealWear = 0.75 },
})
add("Timing", "omp_electronic", {
	name = "Electronic OMP & Billet Front Cover",
	description = "ECU-controlled metering pump.",
	price = 2100,
	fits = "Rotary",
	tier = 3,
	pros = { "Optimal seal lubrication", "+5% RPM capability" },
	cons = { "Costly" },
	mods = { rpmLimitMult = 1.05, frictionMult = 0.99, gearWhine = 0, sealWear = 0.6 },
	visual = { finish = "Billet" },
})

--------------------------------------------------------------------------------
-- 11. Lubrication
--------------------------------------------------------------------------------
add("Lubrication", "oil_stock", {
	name = "Factory Wet Sump & Pump",
	description = "Gerotor pump, pressed-steel sump and spin-on filter.",
	price = 0,
	fits = "All",
	pros = { "Simple" },
	cons = { "No oil cooler" },
	mods = { pumpCapacity = 1.0, oilCooler = 0, windage = 1.0 },
})
add("Lubrication", "oil_highvolume", {
	name = "High-Volume Pump & Baffled Sump",
	description = "More flow and baffles to keep the pickup submerged.",
	price = 850,
	fits = "All",
	tier = 2,
	pros = { "+25% oil pressure" },
	cons = { "+1% parasitic loss" },
	mods = { pumpCapacity = 1.25, oilCooler = 0, windage = 1.01 },
})
add("Lubrication", "oil_cooler", {
	name = "Baffled Sump + Oil Cooler",
	description = "Thermostatic oil cooler plumbed off the filter housing.",
	price = 1450,
	fits = "All",
	tier = 2,
	pros = { "Much lower oil temperatures", "+10% oil pressure" },
	cons = { "Slower oil warm-up" },
	mods = { pumpCapacity = 1.1, oilCooler = 0.35, windage = 1.0 },
})
add("Lubrication", "oil_drysump", {
	name = "Dry Sump System",
	description = "External multi-stage pump, tank and cooler. Removes crankcase windage.",
	price = 6800,
	fits = "All",
	tier = 4,
	pros = { "-4% friction (no windage)", "+40% oil pressure", "Oil cooler included" },
	cons = { "Expensive" },
	mods = { pumpCapacity = 1.4, oilCooler = 0.45, windage = 0.96 },
	visual = { finish = "Billet" },
})

--------------------------------------------------------------------------------
-- 12. Intake manifold & throttle body
--------------------------------------------------------------------------------
add("IntakeManifold", "intake_stock", {
	name = "Factory Intake Manifold",
	description = "Long runners for a strong midrange, single throttle body.",
	price = 0,
	fits = "Gas",
	pros = { "Strong low and mid-range torque" },
	cons = { "Restricts high-RPM flow" },
	mods = { flowMult = 1.0, runnerShift = 0, throttleArea = 1.0, plenum = 1.0, widthMult = 1.0 },
})
add("IntakeManifold", "intake_perf", {
	name = "Performance Plenum & 70 mm Throttle",
	description = "Larger plenum and throttle body.",
	price = 1300,
	fits = "Gas",
	tier = 2,
	pros = { "+4% airflow", "Bigger throttle" },
	cons = { "Slightly softer throttle response" },
	mods = { flowMult = 1.04, runnerShift = 150, throttleArea = 1.18, plenum = 1.25, widthMult = 1.0 },
})
add("IntakeManifold", "intake_shortrunner", {
	name = "Short-Runner Race Manifold",
	description = "Short runners tuned for top-end power.",
	price = 2400,
	fits = "Gas",
	tier = 3,
	pros = { "+7% airflow", "Torque peak +600 RPM" },
	cons = { "Narrower powerband" },
	mods = { flowMult = 1.07, runnerShift = 600, throttleArea = 1.3, plenum = 1.1, widthMult = 0.93 },
})
add("IntakeManifold", "intake_itb", {
	name = "Individual Throttle Bodies",
	description = "One throttle per cylinder. Razor-sharp response and a spine-tingling induction howl.",
	price = 5200,
	pricing = "PerCylinder",
	fits = "PistonGas",
	tier = 4,
	pros = { "+10% airflow", "Instant throttle response", "Loud, raw intake sound" },
	cons = { "Naturally aspirated only", "Needs an ITB-ready head" },
	mods = { flowMult = 1.1, runnerShift = 400, throttleArea = 1.6, plenum = 0.25, widthMult = 0.97, itb = true },
	requires = { tag = "ITBReady", naturallyAspirated = true },
	tags = { ITB = true },
})
add("IntakeManifold", "dintake_stock", {
	name = "Factory Diesel Intake",
	description = "Swirl-flap manifold. Diesels have no throttle: load is set by fuel quantity.",
	price = 0,
	fits = "Diesel",
	pros = { "Good low-RPM swirl" },
	cons = { "Restrictive" },
	mods = { flowMult = 1.0, runnerShift = 0, throttleArea = 1.0, plenum = 1.0, widthMult = 1.0 },
})
add("IntakeManifold", "dintake_perf", {
	name = "Performance Diesel Intake",
	description = "Swirl flaps deleted, larger runners.",
	price = 1500,
	fits = "Diesel",
	tier = 2,
	pros = { "+5% airflow" },
	cons = { "Slightly worse idle smoke" },
	mods = { flowMult = 1.05, runnerShift = 150, throttleArea = 1.0, plenum = 1.2, widthMult = 1.0 },
})
add("IntakeManifold", "dintake_race", {
	name = "Race Diesel Intake & Plenum",
	description = "Fabricated plenum for compound-turbo builds.",
	price = 2900,
	fits = "Diesel",
	tier = 3,
	pros = { "+9% airflow" },
	cons = { "Expensive" },
	mods = { flowMult = 1.09, runnerShift = 300, throttleArea = 1.0, plenum = 1.4, widthMult = 0.98 },
})

--------------------------------------------------------------------------------
-- 13. Air filter & intake piping
--------------------------------------------------------------------------------
add("AirIntake", "air_stock", {
	name = "Factory Airbox & Paper Filter",
	description = "Resonator-silenced airbox.",
	price = 0,
	fits = "All",
	fitment = "Universal",
	pros = { "Quiet", "Excellent filtration" },
	cons = { "Most restrictive" },
	mods = { restriction = 1.0, iatDelta = 4, sound = -6, filtration = 1.0 },
})
add("AirIntake", "air_panel", {
	name = "Performance Panel Filter",
	description = "Oiled cotton panel in the stock box.",
	price = 120,
	pricing = "Flat",
	fits = "All",
	fitment = "Universal",
	tier = 2,
	pros = { "-20% intake restriction" },
	cons = { "Small gain" },
	mods = { restriction = 0.8, iatDelta = 4, sound = -3, filtration = 1.05 },
})
add("AirIntake", "air_cai", {
	name = "Cold Air Intake",
	description = "Smooth mandrel-bent pipe to a cone filter in cool air.",
	price = 480,
	pricing = "Flat",
	fits = "All",
	fitment = "Universal",
	tier = 2,
	pros = { "-45% restriction", "Cooler intake air", "Louder induction" },
	cons = { "None significant" },
	mods = { restriction = 0.55, iatDelta = 0, sound = 2, filtration = 1.05 },
})
add("AirIntake", "air_cone", {
	name = "Open Cone Filter",
	description = "Huge open filter. Maximum flow and maximum induction noise.",
	price = 260,
	pricing = "Flat",
	fits = "All",
	fitment = "Universal",
	tier = 2,
	pros = { "-55% restriction", "Very loud induction" },
	cons = { "Draws warm engine air (+6 C)", "Slightly worse filtration" },
	mods = { restriction = 0.45, iatDelta = 6, sound = 5, filtration = 1.15 },
})
add("AirIntake", "air_stacks", {
	name = "Velocity Stacks & Filter Socks",
	description = "Trumpets on each throttle body, breathing straight from the airbox.",
	price = 900,
	pricing = "Flat",
	fits = "PistonGas",
	fitment = "Universal",
	tier = 3,
	pros = { "-65% restriction", "Spectacular induction howl" },
	cons = { "Requires individual throttle bodies" },
	mods = { restriction = 0.35, iatDelta = 2, sound = 8, filtration = 1.2 },
	requires = { tag = "ITB" },
})

--------------------------------------------------------------------------------
-- 14. Fuel system
--------------------------------------------------------------------------------
add("FuelSystem", "fuel_stock", {
	name = "Factory Fuel System",
	description = "Stock pump, rail and injectors sized for factory power plus a small margin.",
	price = 0,
	fits = "Gas",
	pros = { "Precise idle" },
	cons = { "Runs out of fuel with big power" },
	mods = { injectorCc = "stock", pumpLph = "stock", e85 = false },
})
add("FuelSystem", "fuel_550", {
	name = "550 cc Injectors & 255 L/h Pump",
	description = "First step for bolt-on and mild boost builds.",
	price = 900,
	fits = "Gas",
	fitment = "Universal",
	tier = 2,
	pros = { "More fuel headroom" },
	cons = { "Not E85 rated" },
	mods = { injectorCc = 550, pumpLph = 255, e85 = false },
})
add("FuelSystem", "fuel_1000", {
	name = "1000 cc Injectors & 340 L/h Pump",
	description = "Flex-fuel rated injectors and a big in-tank pump.",
	price = 1800,
	fits = "Gas",
	fitment = "Universal",
	tier = 3,
	pros = { "Supports E85", "Lots of headroom" },
	cons = { "Slightly coarser idle" },
	mods = { injectorCc = 1000, pumpLph = 340, e85 = true, idlePenalty = 0.03 },
})
add("FuelSystem", "fuel_1650", {
	name = "1650 cc Injectors & Dual 450 L/h Pumps",
	description = "Race fuel system with a surge tank.",
	price = 3600,
	fits = "Gas",
	fitment = "Universal",
	tier = 4,
	pros = { "Supports E85", "Enough fuel for almost anything" },
	cons = { "Coarse idle", "Expensive" },
	mods = { injectorCc = 1650, pumpLph = 900, e85 = true, idlePenalty = 0.06 },
})
add("FuelSystem", "dfuel_stock", {
	name = "Factory Common Rail",
	description = "1,800 bar common rail with piezo injectors.",
	price = 0,
	fits = "Diesel",
	pros = { "Quiet multi-pulse injection" },
	cons = { "Limited injected quantity" },
	mods = { injectorMg = "stock", railBar = 1800, pumpLph = "stock" },
})
add("FuelSystem", "dfuel_uprated", {
	name = "Uprated Injectors (+30%)",
	description = "Larger nozzles and a 2,000 bar rail setting.",
	price = 1600,
	fits = "Diesel",
	tier = 2,
	pros = { "+30% fuel quantity", "Better atomisation" },
	cons = { "Louder combustion" },
	mods = { injectorMg = 1.3, railBar = 2000, pumpLph = 1.2 },
})
add("FuelSystem", "dfuel_large", {
	name = "Large Nozzles & Uprated CP Pump (+60%)",
	description = "Stroker high-pressure pump with large nozzles.",
	price = 3400,
	fits = "Diesel",
	tier = 3,
	pros = { "+60% fuel quantity", "2,200 bar rail" },
	cons = { "Smoky if under-boosted", "Louder" },
	mods = { injectorMg = 1.6, railBar = 2200, pumpLph = 1.6 },
})
add("FuelSystem", "dfuel_race", {
	name = "Dual CP Pumps & Race Injectors (+110%)",
	description = "Two high-pressure pumps feeding 2,500 bar race injectors.",
	price = 6800,
	fits = "Diesel",
	tier = 4,
	pros = { "+110% fuel quantity", "2,500 bar atomisation" },
	cons = { "Needs a big turbo to stay clean", "Expensive" },
	mods = { injectorMg = 2.1, railBar = 2500, pumpLph = 2.2 },
})

--------------------------------------------------------------------------------
-- 15. Ignition / glow plugs
--------------------------------------------------------------------------------
add("Ignition", "ign_stock", {
	name = "Factory Coils & Plugs",
	description = "Coil-on-plug ignition with stock heat-range plugs.",
	price = 0,
	fits = "Gas",
	fitment = "Universal",
	pros = { "Clean idle" },
	cons = { "Spark blows out under high cylinder pressure" },
	mods = { coilEnergy = 1.0, knockResist = 0, idleBonus = 0 },
})
add("Ignition", "ign_perf", {
	name = "Performance Coils & Iridium Plugs",
	description = "Higher-output coils.",
	price = 650,
	fits = "Gas",
	fitment = "Universal",
	tier = 2,
	pros = { "+25% spark energy", "+0.3 deg knock margin" },
	cons = { "None significant" },
	mods = { coilEnergy = 1.25, knockResist = 0.3, idleBonus = 0.02 },
})
add("Ignition", "ign_cold", {
	name = "Colder Plugs & Performance Coils",
	description = "One step colder heat range to prevent pre-ignition under boost.",
	price = 720,
	fits = "Gas",
	fitment = "Universal",
	tier = 2,
	pros = { "+25% spark energy", "+1.0 deg knock margin" },
	cons = { "Slightly rough cold idle" },
	mods = { coilEnergy = 1.25, knockResist = 1.0, idleBonus = -0.03 },
})
add("Ignition", "ign_race", {
	name = "CDI Race Ignition",
	description = "Capacitive-discharge ignition with race plugs.",
	price = 2400,
	fits = "Gas",
	fitment = "Universal",
	tier = 4,
	pros = { "+70% spark energy", "+1.0 deg knock margin" },
	cons = { "Expensive" },
	mods = { coilEnergy = 1.7, knockResist = 1.0, idleBonus = 0.02 },
})
add("Ignition", "glow_stock", {
	name = "Factory Glow Plugs",
	description = "Metal-sheathed glow plugs, three-second pre-heat.",
	price = 0,
	fits = "Diesel",
	fitment = "Universal",
	pros = { "Reliable" },
	cons = { "Slow pre-heat", "Smoky, clattery cold idle" },
	mods = { preheat = 3.0, coldIdle = 0.0 },
})
add("Ignition", "glow_ceramic", {
	name = "Ceramic Fast-Heat Glow Plugs",
	description = "Reach temperature in about a second and stay on after start.",
	price = 520,
	fits = "Diesel",
	fitment = "Universal",
	tier = 2,
	pros = { "Quick starts", "Smoother cold idle" },
	cons = { "Costly to replace" },
	mods = { preheat = 1.0, coldIdle = 0.5 },
})
add("Ignition", "glow_grid", {
	name = "Ceramic Plugs + Intake Grid Heater",
	description = "Adds an intake air heater for clean cold starts.",
	price = 980,
	fits = "Diesel",
	fitment = "Universal",
	tier = 3,
	pros = { "Instant starts", "Cleanest cold idle" },
	cons = { "Draws heavy current" },
	mods = { preheat = 0.6, coldIdle = 0.8 },
})

--------------------------------------------------------------------------------
-- 16. ECU
--------------------------------------------------------------------------------
add("ECU", "ecu_stock", {
	name = "Factory ECU (Locked)",
	description = "OEM calibration. Safe and smooth, but not user-tunable.",
	price = 0,
	fits = "All",
	fitment = "Universal",
	pros = { "Factory knock control" },
	cons = { "No tuning access", "Fuel-cut rev limiter only" },
	mods = { tier = 0, knockControl = 0.7 },
})
add("ECU", "ecu_piggyback", {
	name = "Piggyback Controller",
	description = "Intercepts sensor signals: global timing, fuel and boost offsets.",
	price = 1800,
	fits = "All",
	fitment = "Universal",
	tier = 2,
	pros = { "Global timing/fuel/boost offsets", "Raise the rev limit", "Basic launch control" },
	cons = { "No individual map cells" },
	mods = { tier = 1, knockControl = 0.7 },
})
add("ECU", "ecu_standalone", {
	name = "Standalone ECU",
	description = "Full control: ignition and fuel maps, boost by RPM, launch, overrun and limiter strategy.",
	price = 4500,
	fits = "All",
	fitment = "Universal",
	tier = 3,
	pros = { "Full map editing", "Two-step launch control", "Pop & bang overrun", "Ignition-cut limiter" },
	cons = { "Bad tunes can destroy engines" },
	mods = { tier = 2, knockControl = 0.85 },
})
add("ECU", "ecu_race", {
	name = "Race ECU with Per-Cylinder Knock",
	description = "Motorsport ECU with per-cylinder knock control and anti-lag.",
	price = 9800,
	fits = "All",
	fitment = "Universal",
	tier = 4,
	pros = { "Everything in Standalone", "Per-cylinder knock retard (keeps more power)", "Anti-lag" },
	cons = { "Expensive" },
	mods = { tier = 3, knockControl = 1.0 },
})

--------------------------------------------------------------------------------
-- 17. Cooling
--------------------------------------------------------------------------------
add("Cooling", "cool_stock", {
	name = "Factory Radiator & Fan",
	description = "Single-row radiator, mechanical water pump and one electric fan.",
	price = 0,
	fits = "All",
	pros = { "Adequate for stock power" },
	cons = { "Overheats with large power increases" },
	mods = { radiator = 1.0, fan = 1.0, thermostat = 88 },
})
add("Cooling", "cool_2row", {
	name = "Aluminium 2-Row Radiator",
	description = "Two-row core with a high-flow water pump.",
	price = 950,
	fits = "All",
	tier = 2,
	pros = { "+30% heat rejection" },
	cons = { "None significant" },
	mods = { radiator = 1.3, fan = 1.1, thermostat = 88 },
})
add("Cooling", "cool_3row", {
	name = "3-Row Radiator & Twin Fans",
	description = "Big core, shrouded twin fans.",
	price = 1900,
	fits = "All",
	tier = 3,
	pros = { "+60% heat rejection", "Strong fan airflow" },
	cons = { "Fans add accessory noise" },
	mods = { radiator = 1.6, fan = 1.4, thermostat = 86 },
})
add("Cooling", "cool_race", {
	name = "Race Cooling Package",
	description = "Dual-pass race radiator, electric water pump and low-temp thermostat.",
	price = 3800,
	fits = "All",
	tier = 4,
	pros = { "+100% heat rejection", "Low-temp thermostat (78 C)" },
	cons = { "Expensive" },
	mods = { radiator = 2.0, fan = 1.6, thermostat = 78 },
})

--------------------------------------------------------------------------------
-- 18. Exhaust manifold / headers
--------------------------------------------------------------------------------
add("ExhaustManifold", "exman_log", {
	name = "Factory Cast Manifold",
	description = "Compact cast-iron log manifold.",
	price = 0,
	fits = "Gas",
	pros = { "Quick warm-up" },
	cons = { "Restrictive at high RPM" },
	mods = {
		flowMult = 1.0,
		backpressure = 1.0,
		scavengeShift = 0,
		mount = "None",
		equalLength = false,
		heatRetention = 1.0,
	},
})
add("ExhaustManifold", "exman_tubular", {
	name = "Tubular 4-2-1 Headers",
	description = "Stainless tri-Y headers tuned for midrange.",
	price = 1300,
	fits = "Gas",
	tier = 2,
	pros = { "+4% airflow", "Less backpressure" },
	cons = { "Louder" },
	mods = {
		flowMult = 1.04,
		backpressure = 0.8,
		scavengeShift = 100,
		mount = "None",
		equalLength = false,
		heatRetention = 0.95,
	},
})
add("ExhaustManifold", "exman_longtube", {
	name = "Equal-Length Long-Tube Headers",
	description = "Equal-length primaries for maximum scavenging. On a boxer they remove the off-beat rumble.",
	price = 2600,
	fits = "Gas",
	tier = 3,
	pros = { "+8% airflow", "Power peak +300 RPM", "Smoother, crisper note" },
	cons = { "Boxer loses its rumble" },
	mods = {
		flowMult = 1.08,
		backpressure = 0.65,
		scavengeShift = 300,
		mount = "None",
		equalLength = true,
		heatRetention = 0.9,
	},
})
add("ExhaustManifold", "exman_turbo_cast", {
	name = "Cast Turbo Manifold",
	description = "Cast manifold with a single turbo flange. On boxers it uses unequal-length runners.",
	price = 900,
	fits = "Gas",
	tier = 1,
	pros = { "Retains heat for quick spool" },
	cons = { "Restrictive" },
	mods = {
		flowMult = 1.0,
		backpressure = 1.0,
		scavengeShift = 0,
		mount = "Single",
		equalLength = false,
		heatRetention = 1.05,
	},
})
add("ExhaustManifold", "exman_turbo_tubular", {
	name = "Tubular Twin-Scroll Turbo Manifold",
	description = "Equal-length divided manifold keeps pulses separated for better spool.",
	price = 2400,
	fits = "Gas",
	tier = 3,
	pros = { "Faster spool", "+5% airflow" },
	cons = { "Boxer loses its rumble" },
	mods = {
		flowMult = 1.05,
		backpressure = 0.85,
		scavengeShift = 100,
		mount = "Single",
		equalLength = true,
		heatRetention = 1.1,
		twinScroll = true,
	},
})
add("ExhaustManifold", "exman_twin", {
	name = "Twin-Turbo Manifolds",
	description = "A turbo flange per bank (or front/rear cylinder group).",
	price = 2800,
	fits = "Gas",
	tier = 3,
	pros = { "Mounts two parallel turbos" },
	cons = { "Not available on inline-fours" },
	mods = {
		flowMult = 1.03,
		backpressure = 0.9,
		scavengeShift = 0,
		mount = "Twin",
		equalLength = false,
		heatRetention = 1.05,
	},
	requires = { twinCapable = true },
})
add("ExhaustManifold", "exman_compound", {
	name = "Compound Turbo Manifold",
	description = "High-pressure turbine flange with an interstage bypass to the low-pressure turbo.",
	price = 3600,
	fits = "Gas",
	minCylinders = 6,
	tier = 4,
	pros = { "Mounts a two-stage compound system" },
	cons = { "Complex plumbing" },
	mods = {
		flowMult = 1.02,
		backpressure = 0.95,
		scavengeShift = 0,
		mount = "Compound",
		equalLength = false,
		heatRetention = 1.08,
	},
})
add("ExhaustManifold", "dexman_stock", {
	name = "Factory Diesel Turbo Manifold",
	description = "Cast manifold with a single turbo flange.",
	price = 0,
	fits = "Diesel",
	pros = { "Durable" },
	cons = { "Restrictive" },
	mods = {
		flowMult = 1.0,
		backpressure = 1.0,
		scavengeShift = 0,
		mount = "Single",
		equalLength = false,
		heatRetention = 1.05,
	},
})
add("ExhaustManifold", "dexman_tubular", {
	name = "Tubular Diesel Manifold",
	description = "Fabricated manifold with better flow.",
	price = 1900,
	fits = "Diesel",
	tier = 2,
	pros = { "+5% airflow", "Lower EGT" },
	cons = { "None significant" },
	mods = {
		flowMult = 1.05,
		backpressure = 0.85,
		scavengeShift = 0,
		mount = "Single",
		equalLength = false,
		heatRetention = 1.0,
	},
})
add("ExhaustManifold", "dexman_twin", {
	name = "Twin-Turbo Diesel Manifolds",
	description = "One turbo per bank or cylinder group.",
	price = 2900,
	fits = "Diesel",
	minCylinders = 6,
	tier = 3,
	pros = { "Mounts two parallel turbos" },
	cons = { "Six cylinders or more" },
	mods = {
		flowMult = 1.03,
		backpressure = 0.9,
		scavengeShift = 0,
		mount = "Twin",
		equalLength = false,
		heatRetention = 1.05,
	},
})
add("ExhaustManifold", "dexman_compound", {
	name = "Compound Turbo Diesel Manifold",
	description = "Two-stage manifold with interstage bypass valve.",
	price = 3400,
	fits = "Diesel",
	tier = 4,
	pros = { "Mounts a two-stage compound system" },
	cons = { "Complex" },
	mods = {
		flowMult = 1.02,
		backpressure = 0.95,
		scavengeShift = 0,
		mount = "Compound",
		equalLength = false,
		heatRetention = 1.08,
	},
})

--------------------------------------------------------------------------------
-- 19. Turbocharger arrangement
--
-- Turbo parameters:
--   flowMax     corrected compressor mass flow at choke, full speed (kg/s)
--   prMax       pressure ratio the compressor can make at full speed
--   effPeak     peak compressor efficiency
--   turbineCap  turbine flow capacity at expansion ratio 2 (kg/s): A/R proxy
--   inertia     relative rotor inertia (1 = small journal-bearing turbo)
--   bearing     "Journal" | "Ball"
--   maxRpm      shaft speed limit (rpm)
--   whine       "Small" | "Medium" | "Large" audio voice
--   vgt         variable-geometry turbine (diesel)
--------------------------------------------------------------------------------
local function turboUnit(t: { [string]: any }): { [string]: any }
	return t
end

add("Turbo", "turbo_none", {
	name = "Naturally Aspirated",
	description = "No turbocharger. Crisp, linear throttle response and an unfiltered exhaust note.",
	price = 0,
	pricing = "Flat",
	fits = "All",
	fitment = "Universal",
	pros = { "Instant response", "Purest exhaust sound", "Eligible for NA leaderboard" },
	cons = { "No boost" },
	mods = { config = "NA", turbos = {} },
})
add("Turbo", "turbo_small", {
	name = "Small Journal-Bearing Turbo",
	description = "Compact single turbo: boost arrives early and the response is lively.",
	price = 2200,
	pricing = "Flat",
	fits = "Gas",
	fitment = "Universal",
	tier = 2,
	pros = { "Fast spool", "Strong low-RPM boost" },
	cons = { "Chokes at high RPM", "Hot charge air when pushed" },
	mods = {
		config = "Single",
		turbos = {
			turboUnit({
				flowMax = 0.21,
				prMax = 2.5,
				effPeak = 0.72,
				turbineCap = 0.16,
				inertia = 1.0,
				bearing = "Journal",
				maxRpm = 220000,
				whine = "Small",
			}),
		},
	},
})
add("Turbo", "turbo_medium", {
	name = "Medium Journal-Bearing Turbo",
	description = "The all-rounder: solid midrange and decent top-end.",
	price = 3100,
	pricing = "Flat",
	fits = "Gas",
	fitment = "Universal",
	tier = 2,
	pros = { "Balanced spool and flow" },
	cons = { "Some lag below 3,000 RPM" },
	mods = {
		config = "Single",
		turbos = {
			turboUnit({
				flowMax = 0.31,
				prMax = 2.9,
				effPeak = 0.74,
				turbineCap = 0.24,
				inertia = 1.5,
				bearing = "Journal",
				maxRpm = 190000,
				whine = "Medium",
			}),
		},
	},
})
add("Turbo", "turbo_large", {
	name = "Large Journal-Bearing Turbo",
	description = "Big compressor wheel for big power - once it wakes up.",
	price = 4400,
	pricing = "Flat",
	fits = "Gas",
	fitment = "Universal",
	tier = 3,
	pros = { "Huge top-end airflow", "Low backpressure" },
	cons = { "Significant turbo lag" },
	mods = {
		config = "Single",
		turbos = {
			turboUnit({
				flowMax = 0.46,
				prMax = 3.3,
				effPeak = 0.76,
				turbineCap = 0.36,
				inertia = 2.4,
				bearing = "Journal",
				maxRpm = 160000,
				whine = "Large",
			}),
		},
	},
})
add("Turbo", "turbo_bb_perf", {
	name = "Ball-Bearing Performance Turbo",
	description = "Dual ball-bearing cartridge: medium-large flow with sharp response.",
	price = 5600,
	pricing = "Flat",
	fits = "Gas",
	fitment = "Universal",
	tier = 3,
	pros = { "Ball bearings: ~25% quicker spool", "Strong top-end" },
	cons = { "Expensive" },
	mods = {
		config = "Single",
		turbos = {
			turboUnit({
				flowMax = 0.38,
				prMax = 3.1,
				effPeak = 0.77,
				turbineCap = 0.29,
				inertia = 1.5,
				bearing = "Ball",
				maxRpm = 180000,
				whine = "Medium",
			}),
		},
	},
})
add("Turbo", "turbo_bb_race", {
	name = "Ball-Bearing Race Turbo",
	description = "A huge billet-wheel turbo for drag-strip power.",
	price = 8900,
	pricing = "Flat",
	fits = "Gas",
	fitment = "Universal",
	tier = 4,
	pros = { "Massive airflow", "Ball-bearing response" },
	cons = { "Lag below 4,500 RPM on small engines", "Very expensive" },
	mods = {
		config = "Single",
		turbos = {
			turboUnit({
				flowMax = 0.62,
				prMax = 3.7,
				effPeak = 0.78,
				turbineCap = 0.48,
				inertia = 2.8,
				bearing = "Ball",
				maxRpm = 150000,
				whine = "Large",
			}),
		},
	},
})
add("Turbo", "twin_small", {
	name = "Parallel Twin Small Turbos",
	description = "Two small turbos sharing the exhaust flow: each spools fast.",
	price = 4600,
	pricing = "Flat",
	fits = "Gas",
	fitment = "Universal",
	tier = 3,
	pros = { "Very fast spool", "Two turbos = combined airflow", "Distinct twin whistle" },
	cons = { "Needs twin-turbo manifolds" },
	mods = {
		config = "Twin",
		turbos = {
			turboUnit({
				flowMax = 0.19,
				prMax = 2.6,
				effPeak = 0.73,
				turbineCap = 0.15,
				inertia = 0.9,
				bearing = "Journal",
				maxRpm = 230000,
				whine = "Small",
			}),
			turboUnit({
				flowMax = 0.19,
				prMax = 2.6,
				effPeak = 0.72,
				turbineCap = 0.15,
				inertia = 0.92,
				bearing = "Journal",
				maxRpm = 230000,
				whine = "Small",
			}),
		},
	},
})
add("Turbo", "twin_medium_bb", {
	name = "Parallel Twin Ball-Bearing Turbos",
	description = "Two medium ball-bearing turbos for serious power.",
	price = 9400,
	pricing = "Flat",
	fits = "Gas",
	fitment = "Universal",
	tier = 4,
	pros = { "Huge combined airflow", "Ball-bearing response" },
	cons = { "Expensive", "Needs twin-turbo manifolds" },
	mods = {
		config = "Twin",
		turbos = {
			turboUnit({
				flowMax = 0.29,
				prMax = 3.1,
				effPeak = 0.77,
				turbineCap = 0.23,
				inertia = 1.4,
				bearing = "Ball",
				maxRpm = 190000,
				whine = "Medium",
			}),
			turboUnit({
				flowMax = 0.29,
				prMax = 3.1,
				effPeak = 0.76,
				turbineCap = 0.23,
				inertia = 1.42,
				bearing = "Ball",
				maxRpm = 190000,
				whine = "Medium",
			}),
		},
	},
})
add("Turbo", "compound_two_stage", {
	name = "Compound Two-Stage Turbos",
	description = "A small high-pressure turbo feeds into a large low-pressure turbo. Pressure ratios multiply.",
	price = 11800,
	pricing = "Flat",
	fits = "All",
	fitment = "Universal",
	tier = 4,
	pros = {
		"Instant low-RPM boost from the small stage",
		"Huge high-RPM airflow from the large stage",
		"Very high total pressure ratio",
	},
	cons = { "Needs a compound manifold", "Complex, heavy, expensive" },
	mods = {
		config = "Compound",
		turbos = {
			turboUnit({
				stage = "HP",
				flowMax = 0.20,
				prMax = 2.2,
				effPeak = 0.74,
				turbineCap = 0.14,
				inertia = 0.8,
				bearing = "Ball",
				maxRpm = 230000,
				whine = "Small",
			}),
			turboUnit({
				stage = "LP",
				flowMax = 0.58,
				prMax = 2.6,
				effPeak = 0.77,
				turbineCap = 0.30,
				inertia = 2.6,
				bearing = "Journal",
				maxRpm = 140000,
				whine = "Large",
			}),
		},
	},
})
add("Turbo", "dturbo_vgt", {
	name = "Variable-Geometry Turbo",
	description = "Movable turbine vanes act like a small turbo at low RPM and a large one at high RPM.",
	price = 2600,
	pricing = "Flat",
	fits = "Diesel",
	fitment = "Universal",
	pros = { "Little lag", "Broad boost curve" },
	cons = { "Limited peak airflow" },
	mods = {
		config = "Single",
		turbos = {
			turboUnit({
				flowMax = 0.26,
				prMax = 2.8,
				effPeak = 0.75,
				turbineCap = 0.20,
				inertia = 1.2,
				bearing = "Journal",
				maxRpm = 210000,
				whine = "Small",
				vgt = true,
			}),
		},
	},
})
add("Turbo", "dturbo_vgt_large", {
	name = "Large Variable-Geometry Turbo",
	description = "Heavy-duty VGT for big displacement diesels.",
	price = 4800,
	pricing = "Flat",
	fits = "Diesel",
	fitment = "Universal",
	tier = 3,
	pros = { "Big airflow with good response" },
	cons = { "Laggy on small engines" },
	mods = {
		config = "Single",
		turbos = {
			turboUnit({
				flowMax = 0.52,
				prMax = 3.0,
				effPeak = 0.76,
				turbineCap = 0.40,
				inertia = 2.4,
				bearing = "Journal",
				maxRpm = 150000,
				whine = "Large",
				vgt = true,
			}),
		},
	},
})
add("Turbo", "dturbo_fixed_large", {
	name = "Large Fixed-Geometry Race Turbo",
	description = "Huge fixed turbine for maximum airflow. Smoky and laggy until it lights.",
	price = 5200,
	pricing = "Flat",
	fits = "Diesel",
	fitment = "Universal",
	tier = 3,
	pros = { "Maximum single-turbo airflow" },
	cons = { "Heavy lag", "Black smoke while spooling" },
	mods = {
		config = "Single",
		turbos = {
			turboUnit({
				flowMax = 0.66,
				prMax = 3.4,
				effPeak = 0.77,
				turbineCap = 0.54,
				inertia = 3.0,
				bearing = "Journal",
				maxRpm = 140000,
				whine = "Large",
			}),
		},
	},
})
add("Turbo", "dtwin_vgt", {
	name = "Parallel Twin VGTs",
	description = "One variable-geometry turbo per bank.",
	price = 6200,
	pricing = "Flat",
	fits = "Diesel",
	fitment = "Universal",
	tier = 4,
	pros = { "Fast response", "Large combined airflow" },
	cons = { "Needs twin-turbo manifolds" },
	mods = {
		config = "Twin",
		turbos = {
			turboUnit({
				flowMax = 0.27,
				prMax = 2.9,
				effPeak = 0.75,
				turbineCap = 0.21,
				inertia = 1.2,
				bearing = "Journal",
				maxRpm = 210000,
				whine = "Small",
				vgt = true,
			}),
			turboUnit({
				flowMax = 0.27,
				prMax = 2.9,
				effPeak = 0.74,
				turbineCap = 0.21,
				inertia = 1.22,
				bearing = "Journal",
				maxRpm = 210000,
				whine = "Small",
				vgt = true,
			}),
		},
	},
})

--------------------------------------------------------------------------------
-- 20. Intercooler & charge piping
--------------------------------------------------------------------------------
add("Intercooler", "ic_pipes", {
	name = "Charge Pipes Only (No Intercooler)",
	description = "Direct pipe from compressor to throttle. Light and quick, but the charge air stays hot.",
	price = 350,
	pricing = "Flat",
	fits = "All",
	fitment = "Universal",
	pros = { "Fastest boost response", "Cheap" },
	cons = { "Very hot intake air: knock and power loss" },
	mods = { effectiveness = 0.0, pressureDrop = 0.3, volume = 0.35, airToWater = false },
})
add("Intercooler", "ic_topmount", {
	name = "Top-Mount Intercooler",
	description = "Compact core sitting on top of the engine.",
	price = 700,
	pricing = "Flat",
	fits = "All",
	fitment = "Universal",
	pros = { "Short piping: good response" },
	cons = { "Heat-soaks from the engine" },
	mods = { effectiveness = 0.55, pressureDrop = 1.0, volume = 0.7, airToWater = false },
})
add("Intercooler", "ic_fmic", {
	name = "Front-Mount Intercooler",
	description = "Bar-and-plate core in front of the radiator.",
	price = 1100,
	pricing = "Flat",
	fits = "All",
	fitment = "Universal",
	tier = 2,
	pros = { "Good cooling (75% effective)" },
	cons = { "Long piping adds a little lag" },
	mods = { effectiveness = 0.75, pressureDrop = 0.9, volume = 1.3, airToWater = false },
})
add("Intercooler", "ic_fmic_large", {
	name = "Large Front-Mount Intercooler",
	description = "Huge core and 3in piping for big flow.",
	price = 1700,
	pricing = "Flat",
	fits = "All",
	fitment = "Universal",
	tier = 3,
	pros = { "Excellent cooling (86% effective)", "Low pressure drop" },
	cons = { "Most piping volume: noticeable lag" },
	mods = { effectiveness = 0.86, pressureDrop = 0.65, volume = 2.0, airToWater = false },
})
add("Intercooler", "ic_a2w", {
	name = "Air-to-Water Charge Cooler",
	description = "Water-cooled core in the intake plenum. Tiny volume, but its heat goes into the cooling system.",
	price = 2600,
	pricing = "Flat",
	fits = "All",
	fitment = "Universal",
	tier = 4,
	pros = { "Very effective (82%)", "Smallest volume: sharpest response" },
	cons = { "Adds heat to the engine coolant", "Expensive" },
	mods = { effectiveness = 0.82, pressureDrop = 0.6, volume = 0.45, airToWater = true },
})

--------------------------------------------------------------------------------
-- 21. Wastegate & boost control
--------------------------------------------------------------------------------
add("Wastegate", "wg_stock", {
	name = "Internal Wastegate (0.55 bar spring)",
	description = "Integrated flapper with a factory actuator.",
	price = 0,
	pricing = "Flat",
	fits = "All",
	fitment = "Universal",
	pros = { "Simple" },
	cons = { "Small flapper: boost creep on big power", "No solenoid: boost fixed at spring pressure" },
	mods = { capacity = 0.35, spring = 55, solenoid = false, external = false, vented = false },
})
add("Wastegate", "wg_ported_ebc", {
	name = "Ported Internal Wastegate + Boost Solenoid",
	description = "Enlarged wastegate port, 0.7 bar actuator and an electronic boost control solenoid.",
	price = 650,
	pricing = "Flat",
	fits = "All",
	fitment = "Universal",
	tier = 2,
	pros = { "ECU boost control", "Less creep" },
	cons = { "Still limited at very high flow" },
	mods = { capacity = 0.5, spring = 70, solenoid = true, external = false, vented = false },
})
add("Wastegate", "wg_ext44", {
	name = "44 mm External Wastegate (Recirculated)",
	description = "Separate wastegate plumbed back into the downpipe.",
	price = 1250,
	pricing = "Flat",
	fits = "All",
	fitment = "Universal",
	tier = 3,
	pros = { "Precise boost control", "No boost creep" },
	cons = { "More plumbing" },
	mods = { capacity = 0.72, spring = 50, solenoid = true, external = true, vented = false },
})
add("Wastegate", "wg_ext_screamer", {
	name = "50 mm External Wastegate + Screamer Pipe",
	description = "Big wastegate venting straight to atmosphere. Loud, fluttering and gloriously antisocial.",
	price = 1550,
	pricing = "Flat",
	fits = "All",
	fitment = "Universal",
	tier = 3,
	pros = { "Highest bypass capacity", "Loud wastegate flutter" },
	cons = { "Very loud" },
	mods = { capacity = 0.82, spring = 50, solenoid = true, external = true, vented = true },
})

--------------------------------------------------------------------------------
-- 22. Blow-off / bypass valve
--------------------------------------------------------------------------------
add("BlowOff", "bov_none", {
	name = "No Valve (Compressor Surge)",
	description = "Trapped boost reverses through the compressor on lift-off: the classic flutter.",
	price = 0,
	pricing = "Flat",
	fits = "Gas",
	fitment = "Universal",
	pros = { "Turbo flutter sound" },
	cons = { "Compressor surge stresses the turbo", "Turbo slows on every lift" },
	mods = { kind = "None", capacity = 0 },
})
add("BlowOff", "bov_recirc", {
	name = "Factory Recirculating Valve",
	description = "Returns pressure to the intake before the compressor: a soft, quiet whoosh.",
	price = 0,
	pricing = "Flat",
	fits = "Gas",
	fitment = "Universal",
	pros = { "Quiet", "Keeps metered air in the system" },
	cons = { "Subtle sound" },
	mods = { kind = "Recirculating", capacity = 0.8 },
})
add("BlowOff", "bov_vented", {
	name = "Atmospheric Blow-Off Valve",
	description = "Vents to the air with a sharp 'pssh'.",
	price = 380,
	pricing = "Flat",
	fits = "Gas",
	fitment = "Universal",
	tier = 2,
	pros = { "Loud blow-off sound", "Fast pressure release" },
	cons = { "Brief rich stumble on lift-off (metered air lost)" },
	mods = { kind = "Vented", capacity = 1.0 },
})
add("BlowOff", "bov_hybrid", {
	name = "Dual-Port Hybrid Valve",
	description = "Recirculates at low boost, vents at high boost.",
	price = 520,
	pricing = "Flat",
	fits = "Gas",
	fitment = "Universal",
	tier = 3,
	pros = { "Good drivability", "Audible at high boost" },
	cons = { "Middle-ground sound" },
	mods = { kind = "Hybrid", capacity = 1.0 },
})
add("BlowOff", "bov_race", {
	name = "Large-Bore Race BOV",
	description = "Huge piston valve with a stiff spring: a loud, sharp chirp.",
	price = 690,
	pricing = "Flat",
	fits = "Gas",
	fitment = "Universal",
	tier = 3,
	pros = { "Highest venting capacity", "Very loud" },
	cons = { "Rich stumble on lift-off" },
	mods = { kind = "Race", capacity = 1.4 },
})

--------------------------------------------------------------------------------
-- 23. Exhaust piping & resonator
--------------------------------------------------------------------------------
add("ExhaustPiping", "pipe_stock", {
	name = "Factory 2.25in Pipe, Cat & Resonator",
	description = "Catalytic converter and chambered resonator.",
	price = 0,
	fits = "Gas",
	fitment = "Universal",
	pros = { "Quiet, drone-free" },
	cons = { "Most backpressure" },
	mods = { diameter = 2.25, resonator = "Chambered", catalyst = "Stock", backpressure = 1.0 },
})
add("ExhaustPiping", "pipe_25", {
	name = "2.5in Pipe, High-Flow Cat & Resonator",
	description = "Mandrel-bent 2.5in with a straight-through resonator.",
	price = 900,
	fits = "All",
	fitment = "Universal",
	tier = 2,
	pros = { "-25% backpressure", "Fuller tone" },
	cons = { "A little louder" },
	mods = { diameter = 2.5, resonator = "StraightThrough", catalyst = "HighFlow", backpressure = 0.75 },
})
add("ExhaustPiping", "pipe_3", {
	name = "3in Pipe, High-Flow Cat & Resonator",
	description = "Large-bore system with a resonator to kill drone.",
	price = 1400,
	fits = "All",
	fitment = "Universal",
	tier = 3,
	pros = { "-50% backpressure", "Deep tone without drone" },
	cons = { "Louder" },
	mods = { diameter = 3.0, resonator = "Helmholtz", catalyst = "HighFlow", backpressure = 0.5 },
})
add("ExhaustPiping", "pipe_3_nores", {
	name = "3in Pipe, Resonator Delete",
	description = "No resonator: raspier, with cabin drone at cruise.",
	price = 1100,
	fits = "All",
	fitment = "Universal",
	tier = 3,
	pros = { "-55% backpressure", "Raspy, aggressive tone" },
	cons = { "Drone", "Raspy" },
	mods = { diameter = 3.0, resonator = "None", catalyst = "HighFlow", backpressure = 0.45 },
})
add("ExhaustPiping", "pipe_35_race", {
	name = "3.5in Race Pipe (Test Pipe)",
	description = "Catalyst-free competition pipe for track use.",
	price = 1700,
	fits = "All",
	fitment = "Universal",
	tier = 4,
	pros = { "-70% backpressure", "Raw sound", "More overrun crackle" },
	cons = { "Very loud" },
	mods = { diameter = 3.5, resonator = "None", catalyst = "None", backpressure = 0.3 },
})
add("ExhaustPiping", "pipe_4_race", {
	name = "4in Race Pipe",
	description = "For big turbos, big diesels and the V12.",
	price = 2200,
	fits = "All",
	fitment = "Universal",
	tier = 4,
	pros = { "-75% backpressure", "Deepest tone" },
	cons = { "Very loud", "Overkill for small engines" },
	mods = { diameter = 4.0, resonator = "None", catalyst = "None", backpressure = 0.25 },
})
add("ExhaustPiping", "pipe_dpf", {
	name = "Factory Diesel Pipe with DPF",
	description = "Oxidation catalyst and diesel particulate filter. Very quiet, quite restrictive.",
	price = 0,
	fits = "Diesel",
	fitment = "Universal",
	pros = { "Very quiet", "No smoke" },
	cons = { "High backpressure" },
	mods = { diameter = 2.5, resonator = "Chambered", catalyst = "DPF", backpressure = 1.25 },
})

--------------------------------------------------------------------------------
-- 24. Muffler & tips
--   attenuation  dB of exhaust noise reduction (drives the audio chain)
--   highCut      lowpass corner frequency of the muffler (Hz)
--------------------------------------------------------------------------------
add("Muffler", "muffler_stock", {
	name = "Factory Chambered Muffler",
	description = "Reflective chambers cancel pulses. Quiet and smooth.",
	price = 0,
	fits = "All",
	fitment = "Universal",
	pros = { "Quiet, refined" },
	cons = { "Restrictive" },
	mods = { kind = "Stock", attenuation = 15, highCut = 1600, backpressure = 1.0 },
	visual = { tips = "SingleRound" },
})
add("Muffler", "muffler_touring", {
	name = "Large-Case Touring Muffler",
	description = "A bigger chambered case: the quietest option.",
	price = 450,
	fits = "All",
	fitment = "Universal",
	tier = 1,
	pros = { "Quietest", "Less restrictive than stock" },
	cons = { "Heavy", "Muted pops" },
	mods = { kind = "Touring", attenuation = 19, highCut = 1200, backpressure = 0.9 },
	visual = { tips = "DualRound", caseScale = 1.3 },
})
add("Muffler", "muffler_perf", {
	name = "Performance Absorptive Muffler",
	description = "Perforated core wrapped in packing: louder and freer-flowing.",
	price = 650,
	fits = "All",
	fitment = "Universal",
	tier = 2,
	pros = { "-40% backpressure", "Sporty tone" },
	cons = { "Louder" },
	mods = { kind = "Performance", attenuation = 9, highCut = 3400, backpressure = 0.6 },
	visual = { tips = "DualRound" },
})
add("Muffler", "muffler_straight", {
	name = "Straight-Through Muffler",
	description = "Open perforated core with minimal packing.",
	price = 780,
	fits = "All",
	fitment = "Universal",
	tier = 3,
	pros = { "-65% backpressure", "Aggressive tone", "Pronounced crackles" },
	cons = { "Loud" },
	mods = { kind = "StraightThrough", attenuation = 5, highCut = 6500, backpressure = 0.35 },
	visual = { tips = "QuadRound" },
})
add("Muffler", "muffler_titanium", {
	name = "Titanium Race Muffler",
	description = "Thin-wall titanium race can with burnt tips.",
	price = 2400,
	fits = "All",
	fitment = "Universal",
	tier = 4,
	pros = { "-70% backpressure", "Sharp metallic rasp", "Light" },
	cons = { "Very loud", "Expensive" },
	mods = { kind = "Titanium", attenuation = 6, highCut = 5200, backpressure = 0.3 },
	visual = { tips = "TitaniumBurnt" },
})
add("Muffler", "muffler_delete", {
	name = "Muffler Delete (Straight Pipe)",
	description = "No muffler at all. Substantially louder and rawer, with fully exposed combustion.",
	price = 150,
	fits = "All",
	fitment = "Universal",
	tier = 2,
	pros = { "Least backpressure", "Maximum volume and crackle" },
	cons = { "Extremely loud", "Harsh" },
	mods = { kind = "Delete", attenuation = 0, highCut = 16000, backpressure = 0.1 },
	visual = { tips = "Straight" },
})

--------------------------------------------------------------------------------
local PartCatalog = {}
PartCatalog.list = PARTS
PartCatalog.byId = {} :: { [string]: PartDef }
PartCatalog.bySlot = {} :: { [string]: { PartDef } }

for _, part in PARTS do
	assert(PartCatalog.byId[part.id] == nil, "duplicate part id " .. part.id)
	PartCatalog.byId[part.id] = part
	local list = PartCatalog.bySlot[part.slot]
	if not list then
		list = {}
		PartCatalog.bySlot[part.slot] = list
	end
	table.insert(list, part)
end

function PartCatalog.get(id: string): PartDef?
	return PartCatalog.byId[id]
end

-- Price of a part for a specific engine (server-authoritative; the client only
-- displays this value).
function PartCatalog.priceFor(part: PartDef, engine: any): number
	local price = part.price
	if part.pricing == "PerCylinder" then
		local count = engine.architecture == "Rotary" and engine.rotors * 2 or engine.cylinders
		price = price * count / 4
	elseif part.pricing == "PerEngine" then
		price = price * (engine.partPriceMultiplier or 1)
	end
	return math.floor(price / 10 + 0.5) * 10
end

-- Ownership key: engine-specific parts are owned per engine; universal bolt-ons
-- are owned once and usable on every compatible engine.
function PartCatalog.ownershipKey(part: PartDef, engineId: string): string
	if part.fitment == "Universal" then
		return part.id .. "|*"
	end
	return part.id .. "|" .. engineId
end

return PartCatalog
