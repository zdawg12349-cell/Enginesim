--!nocheck
-- Golden procedural models from the original Luau ModelBuilder, used by the
-- web port's tests to prove the TypeScript builders produce the same parts.
-- Usage: lune run tests/tools/export_web_models.luau <outfile.json.gz>
-- Scenarios:
--   full     every slot of a whole build (stock engines, every turbo option
--            with a matching manifold, and mixed "kit" builds)
--   variant  one slot of the stock build with one part swapped in, for every
--            part every engine accepts
local serde = require("@lune/serde")
local fs = require("@lune/fs")
local process = require("@lune/process")
local Harness = require("../Harness")
local game = Harness.loadPlace()
local load = Harness.sharedLoader(game)
local req = Harness.newRequire(game)
local function client(path: string): any
	return req(Harness.find(game, "StarterPlayer/StarterPlayerScripts/Client/" .. path))
end

local outFile = process.args[1] or "web/tests/golden/models.json.gz"

local EngineDefinitions = load("Data/EngineDefinitions")
local PartCatalog = load("Data/PartCatalog")
local PartSlots = load("Data/PartSlots")
local BuildModel = load("Engine/BuildModel")
local Compatibility = load("Engine/Compatibility")
local EngineGeometry = load("Engine/EngineGeometry")
local Plan = client("EngineView/Plan")
local ModelBuilder = client("EngineView/ModelBuilder")

local function r(x: number): number
	return math.round(x * 1e6) / 1e6
end

local function vec(v): { number }
	return { r(v.X), r(v.Y), r(v.Z) }
end

local function cframe(cf): { number }
	local c = { cf:GetComponents() }
	for i, x in c do
		c[i] = r(x)
	end
	return c
end

local function color(c): { number }
	return { math.round(c.R * 255), math.round(c.G * 255), math.round(c.B * 255) }
end

local function encodeValue(v)
	local t = typeof(v)
	if t == "Vector3" then
		return { v = vec(v) }
	elseif t == "CFrame" then
		return { cf = cframe(v) }
	elseif t == "number" then
		return r(v)
	end
	return v
end

local function partFlags(p): string
	local flags = ""
	if p:GetAttribute("Cut") then
		flags ..= "c"
	end
	if p:GetAttribute("Glow") then
		flags ..= "g"
	end
	if p:GetAttribute("Cover") then
		flags ..= "v"
	end
	if p.CastShadow then
		flags ..= "s"
	end
	return flags
end

local function shapeOf(p): string
	return if p.ClassName == "WedgePart" then "Wedge" else p.Shape.Name
end

local function labelOf(p)
	local gui = p:FindFirstChild("Label")
	if gui then
		local text = gui:FindFirstChildWhichIsA("TextLabel")
		return { gui.Face.Name, text.Text, color(text.TextColor3) }
	end
	return nil
end

-- Every part, mover and fastener in detail (full scenarios).
local function encodeSlot(sb)
	local index = {}
	local parts = {}
	for i, p in sb.parts do
		index[p] = i - 1
		local entry = {
			n = p.Name,
			s = shapeOf(p),
			z = vec(p.Size),
			f = cframe(p.CFrame),
			k = color(p.Color),
			m = p.Material.Name,
			r = r(p.Reflectance),
			t = r(p.Transparency),
			x = partFlags(p),
		}
		if sb.home[p] ~= p.CFrame then
			entry.h = cframe(sb.home[p])
		end
		local zone = p:GetAttribute("PaintZone")
		if zone then
			entry.p = zone
		end
		entry.l = labelOf(p)
		table.insert(parts, entry)
	end
	local movers = {}
	for _, m in sb.movers do
		local entry = { part = index[m.part] }
		for k, v in m do
			if k ~= "part" then
				entry[k] = encodeValue(v)
			end
		end
		table.insert(movers, entry)
	end
	local fasteners = {}
	for _, f in sb.fasteners do
		local ids = {}
		for _, p in f.parts do
			table.insert(ids, index[p])
		end
		table.insert(fasteners, { parts = ids, seat = vec(f.seat), axis = vec(f.axis), length = r(f.length) })
	end
	return { parts = parts, movers = movers, fasteners = fasteners }
end

-- Order-independent summary of a slot build: counts, name multisets and sums
-- of every coordinate and look value. The web test computes the same digest
-- from its own builders.
local function digestSlot(sb)
	local counts = {}
	local sums = {}
	local function count(key: string)
		counts[key] = (counts[key] or 0) + 1
	end
	local function add(key: string, values: { number })
		local cur = sums[key]
		if not cur then
			cur = table.create(#values, 0)
			sums[key] = cur
		end
		for i, x in values do
			cur[i] += x
		end
	end
	local function addValue(key: string, v)
		local t = typeof(v)
		if t == "number" then
			add(key, { v })
		elseif t == "Vector3" then
			add(key, { v.X, v.Y, v.Z })
		elseif t == "CFrame" then
			add(key, { v:GetComponents() })
		elseif t == "string" or t == "boolean" then
			count(key .. "=" .. tostring(v))
		end
	end
	for _, p in sb.parts do
		count("name:" .. p.Name)
		count("shape:" .. shapeOf(p))
		count("material:" .. p.Material.Name)
		for _, flag in string.split(partFlags(p), "") do
			if flag ~= "" then
				count("flag:" .. flag)
			end
		end
		local zone = p:GetAttribute("PaintZone")
		if zone then
			count("zone:" .. zone)
		end
		local label = labelOf(p)
		if label then
			count("label:" .. label[1] .. ":" .. label[2])
			add("labelColor", label[3])
		end
		local pos, size = p.CFrame.Position, p.Size
		add("cf", { p.CFrame:GetComponents() })
		add("home", { sb.home[p]:GetComponents() })
		add("size", { size.X, size.Y, size.Z })
		add("mix", {
			pos:Dot(pos),
			pos.X * size.X + pos.Y * size.Y + pos.Z * size.Z,
			(pos.X + 0.37) * (pos.Y + 0.71) * (pos.Z + 1.13),
		})
		add("look", { p.Color.R * 255, p.Color.G * 255, p.Color.B * 255, p.Reflectance, p.Transparency })
	end
	for _, m in sb.movers do
		count("mover:" .. m.kind)
		addValue("moverPart", m.part.CFrame.Position)
		for k, v in m do
			if k ~= "part" and k ~= "kind" then
				addValue("m." .. k, v)
			end
		end
	end
	for _, f in sb.fasteners do
		count("fastener")
		add("f.parts", { #f.parts })
		addValue("f.seat", f.seat)
		addValue("f.axis", f.axis)
		addValue("f.length", f.length)
		for _, p in f.parts do
			addValue("f.partPos", p.CFrame.Position)
		end
	end
	for key, values in sums do
		for i, x in values do
			values[i] = r(x)
		end
	end
	local anchors = {}
	for name, cf in sb.anchors do
		anchors[name] = cframe(cf)
	end
	return {
		slot = sb.slot,
		partId = sb.partId,
		internal = sb.internal,
		approach = vec(sb.approach),
		explode = vec(sb.explode),
		n = #sb.parts,
		counts = counts,
		sums = sums,
		anchors = anchors,
	}
end

local function encodePlan(plan)
	local turbos = {}
	for _, t in plan.turbos do
		table.insert(turbos, { index = t.index, role = t.role, size = r(t.size), center = vec(t.center) })
	end
	return {
		config = plan.config,
		scale = r(plan.scale),
		itb = plan.itb,
		intercoolerKind = plan.intercoolerKind,
		turbos = turbos,
		mergePoint = vec(plan.mergePoint),
		mufflerIn = vec(plan.mufflerIn),
		pipeDiameter = r(plan.pipeDiameter),
		throttle = cframe(plan.throttle),
		yTop = r(plan.yTop),
		xMin = r(plan.xMin),
		xMax = r(plan.xMax),
	}
end

local scenarios = {}

local function context(engine, installed)
	local spec = BuildModel.derive(engine.id, installed)
	local layout = EngineGeometry.layout(engine, spec)
	local plan = Plan.compute(layout, installed)
	return layout, plan
end

local stockDigest = {}

local function full(kind: string, name: string, engine, installed)
	local layout, plan = context(engine, installed)
	local slots = {}
	local unchanged = {}
	for _, slot in PartSlots.list do
		local partId = installed[slot.key]
		if partId then
			local sb = ModelBuilder.buildSlot(engine, layout, plan, installed, slot.key, partId)
			local digest = digestSlot(sb)
			local key = engine.id .. "/" .. slot.key
			if kind == "stock" then
				stockDigest[key] = serde.encode("json", digest)
			end
			if kind == "turbo" and stockDigest[key] == serde.encode("json", digest) then
				table.insert(unchanged, slot.key)
			else
				if kind == "stock" or kind == "kit" then
					digest.detail = encodeSlot(sb)
				end
				table.insert(slots, digest)
			end
		end
	end
	table.insert(scenarios, {
		kind = kind,
		name = name,
		engine = engine.id,
		installed = installed,
		plan = encodePlan(plan),
		geometryKey = ModelBuilder.geometryKey(layout),
		slots = slots,
		unchanged = unchanged,
	})
end

-- Installed parts with a turbo option and a manifold to suit.
local function withTurbo(engine, turboId)
	local installed = table.clone(engine.stock)
	installed.Turbo = turboId
	local config = PartCatalog.byId[turboId].mods.config
	for _, part in PartCatalog.list do
		if part.slot == "ExhaustManifold" and part.mods.mount == config and Compatibility.fitsEngine(part, engine) then
			installed.ExhaustManifold = part.id
			break
		end
	end
	return installed
end

local function kit(name: string, engineId: string, parts: { [string]: string })
	local engine = EngineDefinitions.byId[engineId]
	local installed = table.clone(engine.stock)
	for slot, partId in parts do
		assert(PartCatalog.byId[partId], partId)
		assert(Compatibility.fitsEngine(PartCatalog.byId[partId], engine), partId .. " fits " .. engineId)
		installed[slot] = partId
	end
	full("kit", name, engine, installed)
end

for _, engine in EngineDefinitions.list do
	full("stock", engine.id .. " stock", engine, table.clone(engine.stock))
	for _, turboId in ModelBuilder.slotOptions(engine, "Turbo") do
		full("turbo", engine.id .. " " .. turboId, engine, withTurbo(engine, turboId))
	end
end

kit("inline race single", "i4_na_20", {
	Turbo = "turbo_bb_race",
	ExhaustManifold = "exman_turbo_tubular",
	Intercooler = "ic_fmic_large",
	Wastegate = "wg_ext_screamer",
	BlowOff = "bov_race",
	ExhaustPiping = "pipe_35_race",
	Muffler = "muffler_titanium",
	IntakeManifold = "intake_itb",
	AirIntake = "air_stacks",
	Lubrication = "oil_drysump",
	Cooling = "cool_race",
	ECU = "ecu_race",
	FuelSystem = "fuel_1650",
	Ignition = "ign_race",
	HeadGasket = "gasket_copper",
	CylinderHead = "head_race",
	Camshaft = "cam_race",
	Valvetrain = "valves_race",
	Timing = "timing_gear",
	Pistons = "pistons_race",
	ConnectingRods = "rods_titanium",
	Crankshaft = "crank_billet",
	MainBearings = "bearings_girdle",
	Block = "block_billet",
})
kit("inline twin topmount", "i6_na_30", {
	Turbo = "twin_medium_bb",
	ExhaustManifold = "exman_twin",
	Intercooler = "ic_topmount",
	Wastegate = "wg_ext44",
	BlowOff = "bov_hybrid",
	ExhaustPiping = "pipe_3",
	Muffler = "muffler_straight",
	AirIntake = "air_cone",
})
kit("inline single water", "i4_t_20", {
	Intercooler = "ic_a2w",
	Wastegate = "wg_ported_ebc",
	BlowOff = "bov_vented",
	ExhaustPiping = "pipe_3_nores",
	Muffler = "muffler_delete",
	AirIntake = "air_cai",
})
kit("inline single pipes", "i4_na_24", {
	Turbo = "turbo_medium",
	ExhaustManifold = "exman_turbo_cast",
	Intercooler = "ic_pipes",
	Wastegate = "wg_stock",
	BlowOff = "bov_recirc",
	Muffler = "muffler_touring",
	AirIntake = "air_panel",
})
kit("v twin fmic", "v10_na_52", {
	Turbo = "twin_small",
	ExhaustManifold = "exman_twin",
	Intercooler = "ic_fmic",
	Wastegate = "wg_ext_screamer",
	BlowOff = "bov_race",
	ExhaustPiping = "pipe_4_race",
	Muffler = "muffler_perf",
	IntakeManifold = "intake_itb",
})
kit("boxer twin", "b4_25", {
	Turbo = "twin_small",
	ExhaustManifold = "exman_twin",
	Intercooler = "ic_fmic_large",
	Wastegate = "wg_ext44",
	BlowOff = "bov_hybrid",
	Muffler = "muffler_titanium",
})
kit("rotary turbo", "r2_13", {
	Turbo = "turbo_bb_perf",
	ExhaustManifold = "exman_turbo_tubular",
	Intercooler = "ic_fmic",
	Wastegate = "wg_ext_screamer",
	BlowOff = "bov_race",
	ExhaustPiping = "pipe_3",
	Muffler = "muffler_straight",
	Lubrication = "oil_drysump",
	Timing = "omp_electronic",
})
kit("diesel compound", "d6_30_tt", {
	Turbo = "compound_two_stage",
	ExhaustManifold = "dexman_compound",
	Intercooler = "ic_a2w",
	Wastegate = "wg_ext44",
	ExhaustPiping = "pipe_dpf",
	Muffler = "muffler_delete",
	FuelSystem = "dfuel_race",
	Ignition = "glow_grid",
})
kit("v diesel twin", "dv8_67", {
	Turbo = "dtwin_vgt",
	ExhaustManifold = "dexman_twin",
	Intercooler = "ic_topmount",
	Wastegate = "wg_ported_ebc",
	Muffler = "muffler_perf",
	Lubrication = "oil_drysump",
})

for _, engine in EngineDefinitions.list do
	for _, slot in PartSlots.list do
		for _, partId in ModelBuilder.slotOptions(engine, slot.key) do
			if engine.stock[slot.key] ~= partId then
				local installed = table.clone(engine.stock)
				installed[slot.key] = partId
				local layout, plan = context(engine, installed)
				table.insert(scenarios, {
					kind = "variant",
					name = engine.id .. " " .. partId,
					engine = engine.id,
					installed = installed,
					plan = encodePlan(plan),
					geometryKey = ModelBuilder.geometryKey(layout),
					slots = { digestSlot(ModelBuilder.buildSlot(engine, layout, plan, installed, slot.key, partId)) },
				})
			end
		end
	end
end

-- Slot options per engine (shop previews) and the rebuild rules.
local options = {}
for _, engine in EngineDefinitions.list do
	local perSlot = {}
	for _, slot in PartSlots.list do
		perSlot[slot.key] = ModelBuilder.slotOptions(engine, slot.key)
	end
	options[engine.id] = perSlot
end

local json = serde.encode("json", { scenarios = scenarios, options = options })
fs.writeFile(outFile, serde.compress("gzip", json))
print(string.format("wrote %d scenarios, %d bytes json to %s", #scenarios, #json, outFile))
