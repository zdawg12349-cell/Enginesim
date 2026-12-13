--!nocheck
-- Procedural engine models: every slot of every engine builds with every
-- part it accepts, the parts are sane, the moving parts follow the same
-- kinematics as the simulation, cam lobes meet their valves at peak lift,
-- turbo arrangements produce the right hardware and the engine clears its
-- stand.

local roblox = require("@lune/roblox")
local Vector3 = roblox.Vector3
local CFrame = roblox.CFrame
local T = require("../TestLib")
local F = require("../Fixtures")
local expect = T.expect
local M = F.M
local Harness = F.Harness

local req = Harness.newRequire(F.game)
local function client(path: string): any
	return req(Harness.find(F.game, "StarterPlayer/StarterPlayerScripts/Client/" .. path))
end
local function shared(path: string): any
	return req(Harness.find(F.game, "ReplicatedStorage/Shared/" .. path))
end

local EngineGeometry = shared("Engine/EngineGeometry")
local WorkshopLayout = shared("Data/WorkshopLayout")
local Plan = client("EngineView/Plan")
local Pose = client("EngineView/Pose")
local ModelBuilder = client("EngineView/ModelBuilder")
local Parts = client("EngineView/Parts")
local EngineDefinitions = M.EngineDefinitions
local PartCatalog = M.PartCatalog
local PartSlots = M.PartSlots
local Compatibility = M.Compatibility

local TAU = 2 * math.pi
local MAX_PARTS = 1100 -- per complete engine
local MAX_EXTENT = 12 -- studs from the crank centreline

local function finite(x: number): boolean
	return x == x and x > -math.huge and x < math.huge
end

local function finiteVector(v): boolean
	return finite(v.X) and finite(v.Y) and finite(v.Z)
end

-- Axis-aligned bounds of a part (engine-local CFrame and size).
local function bounds(cf, size)
	local r, u, l = cf.RightVector, cf.UpVector, cf.LookVector
	local half = Vector3.new(
		math.abs(r.X) * size.X + math.abs(u.X) * size.Y + math.abs(l.X) * size.Z,
		math.abs(r.Y) * size.X + math.abs(u.Y) * size.Y + math.abs(l.Y) * size.Z,
		math.abs(r.Z) * size.X + math.abs(u.Z) * size.Y + math.abs(l.Z) * size.Z
	) / 2
	return cf.Position - half, cf.Position + half
end

local function sameCFrame(a, b, tol: number): boolean
	if (a.Position - b.Position).Magnitude > tol then
		return false
	end
	return a.RightVector:Dot(b.RightVector) > 1 - tol
		and a.UpVector:Dot(b.UpVector) > 1 - tol
		and a.LookVector:Dot(b.LookVector) > 1 - tol
end

-- Builds every installed slot. Returns { [slot]: SlotBuild }, layout, plan.
local function buildAll(engine, installed)
	local spec = M.BuildModel.derive(engine.id, installed)
	local layout = EngineGeometry.layout(engine, spec)
	local plan = Plan.compute(layout, installed)
	local builds = {}
	for _, slot in PartSlots.list do
		local partId = installed[slot.key]
		if partId then
			local before = Parts.diagnostics.undersized
			builds[slot.key] = ModelBuilder.buildSlot(engine, layout, plan, installed, slot.key, partId)
			expect.equal(Parts.diagnostics.undersized - before, 0, engine.id .. " " .. partId .. " undersized parts")
		end
	end
	return builds, layout, plan
end

-- Boost hardware has nothing to attach to without a turbo.
local function mayBeEmpty(slot: string, partId: string, plan): boolean
	local mods = PartCatalog.byId[partId].mods or {}
	if mods.config == "NA" or (slot == "BlowOff" and mods.kind == "None") then
		return true
	end
	return #plan.turbos == 0 and (slot == "Intercooler" or slot == "Wastegate" or slot == "BlowOff")
end

local function checkParts(label: string, sb)
	for _, p in sb.parts do
		local size = p.Size
		local name = label .. " " .. sb.slot .. "/" .. p.Name
		expect.truthy(
			finiteVector(size) and size.X > 0 and size.Y > 0 and size.Z > 0,
			name .. " size " .. tostring(size)
		)
		expect.truthy(size.X < MAX_EXTENT and size.Y < MAX_EXTENT and size.Z < MAX_EXTENT, name .. " oversized")
		local pos = p.CFrame.Position
		expect.truthy(finiteVector(pos), name .. " position")
		expect.truthy(pos.Magnitude < MAX_EXTENT, name .. " too far out " .. tostring(pos))
		expect.truthy(p.Anchored and not p.CanCollide and not p.CanTouch, name .. " physics flags")
		expect.equal(p:GetAttribute("Slot"), sb.slot, name .. " slot attribute")
		expect.truthy(sb.home[p] ~= nil, name .. " has a home CFrame")
		expect.truthy(p.Parent ~= nil, name .. " parented")
	end
	expect.equal(sb.folder:GetAttribute("Slot"), sb.slot, label .. " folder slot")
	for anchorName, cf in sb.anchors do
		expect.truthy(finiteVector(cf.Position), label .. " anchor " .. anchorName)
	end
	expect.truthy(finiteVector(sb.explode), label .. " explode offset")
	expect.near(sb.approach.Magnitude, 1, 1e-4, label .. " approach is a unit vector")
end

local function anchorsOf(builds)
	local out = {}
	for _, sb in builds do
		for anchorName in sb.anchors do
			out[anchorName] = true
		end
	end
	return out
end

T.suite("Engine models")

T.it("builds every stock engine with sane, bounded parts", function()
	for _, engine in EngineDefinitions.list do
		local builds, _, plan = buildAll(engine, engine.stock)
		local total = 0
		for slot, sb in builds do
			checkParts(engine.id, sb)
			total += #sb.parts
			if not mayBeEmpty(slot, sb.partId, plan) then
				expect.truthy(#sb.parts > 0, engine.id .. " " .. slot .. " has parts")
			end
		end
		expect.truthy(total <= MAX_PARTS, engine.id .. " part budget " .. total)
	end
end)

T.it("builds every compatible part option in every slot of every engine", function()
	local built = 0
	for _, engine in EngineDefinitions.list do
		for _, slot in PartSlots.list do
			for _, partId in ModelBuilder.slotOptions(engine, slot.key) do
				local installed = table.clone(engine.stock)
				installed[slot.key] = partId
				local spec = M.BuildModel.derive(engine.id, installed)
				local layout = EngineGeometry.layout(engine, spec)
				local plan = Plan.compute(layout, installed)
				local before = Parts.diagnostics.undersized
				local ok, sb = pcall(ModelBuilder.buildSlot, engine, layout, plan, installed, slot.key, partId)
				expect.truthy(ok, engine.id .. " " .. partId .. ": " .. tostring(sb))
				if ok then
					checkParts(engine.id .. " " .. partId, sb)
					expect.equal(Parts.diagnostics.undersized - before, 0, engine.id .. " " .. partId .. " undersized")
					if not mayBeEmpty(slot.key, partId, plan) then
						expect.truthy(#sb.parts > 0, engine.id .. " " .. partId .. " has parts")
					end
					built += 1
				end
			end
		end
	end
	expect.truthy(built > 500, "built " .. built .. " slot variants")
end)

T.it("slot options only list parts the engine accepts", function()
	for _, engine in EngineDefinitions.list do
		for _, slot in PartSlots.list do
			local options = ModelBuilder.slotOptions(engine, slot.key)
			for _, partId in options do
				local part = PartCatalog.byId[partId]
				expect.equal(part.slot, slot.key, partId .. " slot")
				expect.truthy(Compatibility.fitsEngine(part, engine), partId .. " fits " .. engine.id)
			end
			if engine.stock[slot.key] then
				expect.truthy(table.find(options, engine.stock[slot.key]) ~= nil, engine.id .. " stock " .. slot.key)
			end
		end
	end
end)

T.it("every moving part starts at its crank-zero pose", function()
	for _, engine in EngineDefinitions.list do
		local builds, layout = buildAll(engine, engine.stock)
		local movers = 0
		for _, sb in builds do
			for _, m in sb.movers do
				movers += 1
				local home = sb.home[m.part]
				expect.truthy(home ~= nil, engine.id .. " mover has home")
				local rest = Pose.rest(layout, m, home)
				expect.truthy(finiteVector(rest.Position), engine.id .. " finite rest pose")
				expect.truthy(
					sameCFrame(m.part.CFrame, rest, 1e-4),
					engine.id .. " " .. sb.slot .. "/" .. m.part.Name .. " placed at its crank-zero pose"
				)
				if m.kind == "spin" or m.kind == "channel" then
					-- Spinning parts and actuators are modelled at angle 0.
					expect.truthy(sameCFrame(rest, home, 1e-4), engine.id .. " " .. m.part.Name .. " rests at home")
				end
			end
		end
		expect.truthy(movers > 10, engine.id .. " has moving parts (" .. movers .. ")")
	end
end)

T.it("the whole mechanism returns to rest after whole engine cycles", function()
	-- 60 pi of crank: 15 four-stroke cycles, 30 crank and 15 cam turns, and
	-- 10 eccentric-shaft-to-rotor (3:1) periods for the rotaries.
	local state = Pose.newState()
	state.angles.crank = 30 * TAU
	for _, engine in EngineDefinitions.list do
		local builds, layout = buildAll(engine, engine.stock)
		for _, sb in builds do
			for _, m in sb.movers do
				local periodic = m.kind ~= "spin"
					or (m.source == "crank" and (m.ratio == 1 or m.ratio == 0.5))
					or m.source ~= "crank"
				if periodic and m.kind ~= "channel" then
					local home = sb.home[m.part]
					expect.truthy(
						sameCFrame(Pose.of(layout, m, home, state), Pose.rest(layout, m, home), 1e-3),
						engine.id .. " " .. sb.slot .. "/" .. m.part.Name .. " periodic"
					)
				end
			end
		end
	end
end)

T.it("rods ride on the crank pins and pistons on the rods", function()
	local state = Pose.newState()
	for _, engine in EngineDefinitions.list do
		if engine.architecture ~= "Rotary" then
			local builds, layout = buildAll(engine, engine.stock)
			for step = 0, 11 do
				state.angles.crank = step * TAU / 12 + 0.1
				for _, m in builds.ConnectingRods.movers do
					local c = layout.cylinders[m.cyl]
					local p = Pose.of(layout, m, builds.ConnectingRods.home[m.part], state).Position
					if m.part.Name == "BigEnd" then
						local pin = EngineGeometry.pinPosition(layout, c, state.angles.crank)
						expect.truthy((p - pin).Magnitude < 1e-4, engine.id .. " big end on crank pin")
					elseif m.part.Name == "SmallEnd" then
						local wrist = EngineGeometry.wristPin(layout, c, state.angles.crank)
						expect.truthy((p - wrist).Magnitude < 1e-4, engine.id .. " small end on wrist pin")
					end
				end
				for _, m in builds.Pistons.movers do
					local c = layout.cylinders[m.cyl]
					local cf = Pose.of(layout, m, builds.Pistons.home[m.part], state)
					-- Every piston part stays inside its bore, below the deck.
					local lo, hi = bounds(cf, m.part.Size)
					local base = Vector3.new(0, 0, c.z)
					local along = (cf.Position - base):Dot(c.axis)
					expect.truthy(along < layout.deck, engine.id .. " piston part below deck")
					local lateral = (cf.Position - base) - c.axis * along
					expect.truthy(lateral.Magnitude < layout.bore * 0.5, engine.id .. " piston part inside bore")
					expect.truthy(hi.Z - lo.Z < layout.spacing + 1e-3, engine.id .. " piston fits its cylinder pitch")
				end
			end
		end
	end
end)

T.it("cam lobes meet their valve train exactly at peak lift", function()
	local state = Pose.newState()
	local checked = 0
	for _, engine in EngineDefinitions.list do
		if engine.architecture ~= "Rotary" then
			local builds, layout = buildAll(engine, engine.stock)
			local lobes = 0
			for _, m in builds.Camshaft.movers do
				if m.part.Name == "Lobe" then
					lobes += 1
					local c = layout.cylinders[m.cyl]
					local open = if m.exhaust then EngineGeometry.EXHAUST_OPEN else EngineGeometry.INTAKE_OPEN
					local close = if m.exhaust then EngineGeometry.EXHAUST_CLOSE else EngineGeometry.INTAKE_CLOSE
					local peak = c.fire + math.rad((open + close) / 2)
					expect.near(EngineGeometry.valveLift(c, peak, m.exhaust), 1, 1e-9, engine.id .. " valve fully open")
					local home = builds.Camshaft.home[m.part]
					state.angles.crank = peak
					local up = Pose.of(layout, m, home, state).UpVector
					local want = Vector3.new(m.pointAt.X, m.pointAt.Y, 0).Unit
					expect.truthy(up:Dot(want) > 0.999, engine.id .. " lobe points at its valve at peak lift")
					-- One crank turn later (other stroke) the valve is shut and
					-- the lobe faces away.
					state.angles.crank = peak + TAU
					expect.near(EngineGeometry.valveLift(c, peak + TAU, m.exhaust), 0, 1e-9, engine.id .. " closed")
					expect.truthy(
						Pose.of(layout, m, home, state).UpVector:Dot(want) < -0.999,
						engine.id .. " lobe away"
					)
					checked += 1
				end
			end
			-- Two lobes per cylinder and valve row at least.
			expect.truthy(lobes >= 2 * #layout.cylinders, engine.id .. " lobes " .. lobes)
		end
	end
	expect.truthy(checked > 100, "checked " .. checked .. " lobes")
end)

T.it("valves sit on their seats at rest and open along their stems", function()
	local state = Pose.newState()
	for _, engine in EngineDefinitions.list do
		if engine.architecture ~= "Rotary" then
			local builds, layout = buildAll(engine, engine.stock)
			local valves = 0
			for _, m in builds.Valvetrain.movers do
				if m.kind == "valve" and m.part.Name == "ValveHead" then
					valves += 1
					local c = layout.cylinders[m.cyl]
					local home = builds.Valvetrain.home[m.part]
					-- Head is in the chamber just above the deck at rest.
					local along = (home.Position - Vector3.new(0, 0, c.z)):Dot(c.axis)
					expect.truthy(along > layout.deck and along < layout.deck + layout.bore * 0.1, engine.id .. " seat")
					local open = if m.exhaust then EngineGeometry.EXHAUST_OPEN else EngineGeometry.INTAKE_OPEN
					local close = if m.exhaust then EngineGeometry.EXHAUST_CLOSE else EngineGeometry.INTAKE_CLOSE
					state.angles.crank = c.fire + math.rad((open + close) / 2)
					local moved = Pose.of(layout, m, home, state).Position - home.Position
					expect.near(moved.Magnitude, m.lift, 1e-4, engine.id .. " full lift")
					-- Opens into the cylinder (toward the crank).
					expect.truthy(moved:Dot(c.axis) < 0, engine.id .. " valve opens into the cylinder")
				end
			end
			local perCylinder = layout.valvesPerCylinder
			expect.equal(valves, perCylinder * #layout.cylinders, engine.id .. " valve count")
		end
	end
end)

T.it("rotary rotors orbit inside their housings", function()
	local state = Pose.newState()
	for _, engine in EngineDefinitions.list do
		if engine.architecture == "Rotary" then
			local builds, layout = buildAll(engine, engine.stock)
			local plan = Plan.compute(layout, engine.stock)
			for step = 0, 35 do
				state.angles.crank = step * TAU / 12
				for _, m in builds.Pistons.movers do
					local cf = Pose.of(layout, m, builds.Pistons.home[m.part], state)
					local lo, hi = bounds(cf, m.part.Size)
					expect.truthy(
						math.abs(cf.Position.X) < plan.housingHalfX and math.abs(cf.Position.Y) < plan.housingHalfY,
						engine.id .. " rotor part inside the housing"
					)
					expect.truthy(hi.Z - lo.Z <= layout.rotorWidth + 1e-3, engine.id .. " rotor within its width")
				end
				for _, m in builds.Valvetrain.movers do
					-- Apex seal tips stay within the housing's trochoid envelope.
					local p = Pose.of(layout, m, builds.Valvetrain.home[m.part], state).Position
					local r = Vector3.new(p.X, p.Y, 0).Magnitude
					expect.truthy(r <= layout.rotorRadius + layout.eccentricity + 1e-4, engine.id .. " apex seal")
				end
			end
		end
	end
end)

-- Installed parts for an engine with a turbo option and a manifold to suit.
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
	return installed, config
end

T.it("turbo arrangements build the right hardware", function()
	local UNITS = { NA = 0, Single = 1, Twin = 2, Compound = 2 }
	local seen = {}
	for _, engine in EngineDefinitions.list do
		for _, turboId in ModelBuilder.slotOptions(engine, "Turbo") do
			local installed, config = withTurbo(engine, turboId)
			local builds, _, plan = buildAll(engine, installed)
			local label = engine.id .. " " .. turboId
			expect.equal(plan.config, config, label .. " plan config")
			expect.equal(#plan.turbos, UNITS[config], label .. " units")
			local anchors = anchorsOf(builds)
			for i = 1, UNITS[config] do
				expect.truthy(anchors["Turbo" .. i], label .. " Turbo" .. i .. " anchor")
				expect.truthy(anchors["CompIn" .. i], label .. " CompIn" .. i .. " anchor")
				expect.truthy(anchors["TurbineOut" .. i], label .. " TurbineOut" .. i .. " anchor")
				-- Its wheels spin from that unit's own shaft speed.
				local spinning = 0
				for _, m in builds.Turbo.movers do
					if m.source == "turbo" .. i then
						spinning += 1
					end
				end
				expect.truthy(spinning >= 2, label .. " unit " .. i .. " has spinning wheels")
			end
			expect.truthy(anchors["Turbo" .. (UNITS[config] + 1)] == nil, label .. " no extra units")
			if config == "Compound" then
				local roles = {}
				for _, t in plan.turbos do
					roles[t.role] = true
				end
				expect.truthy(roles.HP and roles.LP, label .. " compound has HP and LP stages")
			elseif config == "Twin" then
				expect.truthy(plan.turbos[1].role == "Twin" and plan.turbos[2].role == "Twin", label .. " twin roles")
			end
			for _, slot in { "Wastegate", "BlowOff", "Intercooler" } do
				if builds[slot] and config ~= "NA" then
					checkParts(label, builds[slot])
				end
			end
			seen[config] = true
		end
	end
	expect.truthy(seen.NA and seen.Single and seen.Twin and seen.Compound, "every arrangement covered")
end)

T.it("complete builds expose the anchors audio and effects attach to", function()
	for _, engine in EngineDefinitions.list do
		local builds, _, plan = buildAll(engine, engine.stock)
		local anchors = anchorsOf(builds)
		expect.truthy(anchors.ExhaustTip1, engine.id .. " exhaust tip")
		expect.truthy(anchors.PipeEnd, engine.id .. " pipe end")
		expect.truthy(anchors.Collector1, engine.id .. " collector")
		expect.truthy(anchors.Intake, engine.id .. " intake mouth")
		expect.truthy(anchors.Throttle or anchors.ITB1, engine.id .. " throttle")
		expect.truthy(anchors.Fan, engine.id .. " fan")
		if plan.config ~= "NA" then
			expect.truthy(anchors.WastegateVent, engine.id .. " wastegate vent")
			if not engine.diesel and engine.fuel ~= "Diesel" then
				expect.truthy(anchors.Bov, engine.id .. " blow-off valve")
			end
		end
	end
end)

T.it("every engine clears its stand, the floor and the mount head", function()
	local mountFace = WorkshopLayout.MOUNT_FACE_Z
	local floor = -WorkshopLayout.STAND_HEIGHT
	local post = WorkshopLayout.STAND_POST_X
	for _, engine in EngineDefinitions.list do
		local variants = { engine.stock }
		for _, turboId in ModelBuilder.slotOptions(engine, "Turbo") do
			table.insert(variants, (withTurbo(engine, turboId)))
		end
		for _, installed in variants do
			local builds, layout, plan = buildAll(engine, installed)
			for _, sb in builds do
				for _, p in sb.parts do
					local lo, hi = bounds(p.CFrame, p.Size)
					local label = engine.id .. " " .. sb.slot .. "/" .. p.Name
					expect.truthy(hi.Z < mountFace, label .. " clears the mount face (" .. hi.Z .. ")")
					-- Floor stands may touch the floor but nothing sinks into it.
					expect.truthy(lo.Y > floor - 1e-3, label .. " above the floor (" .. lo.Y .. ")")
					-- The post rises from the base up to the crank centreline
					-- behind the mount head.
					local inPost = hi.Z > post - 0.35 and lo.Y < 0 and math.abs(p.CFrame.Position.X) < 0.35
					expect.truthy(not inPost, label .. " clears the stand post")
				end
			end
			-- The adapter bridges the rear face to the mount head.
			local adapter = ModelBuilder.buildAdapter(layout, plan, mountFace)
			local reach = -math.huge
			for _, p in adapter:GetChildren() do
				if p:IsA("BasePart") then
					local _, hi = bounds(p.CFrame, p.Size)
					reach = math.max(reach, hi.Z)
				end
			end
			expect.near(reach, mountFace, 0.06, engine.id .. " adapter reaches the mount head")
		end
	end
end)

T.it("cutaway parts are on the aisle side and internals are flagged", function()
	for _, engine in EngineDefinitions.list do
		local builds = buildAll(engine, engine.stock)
		local cut = 0
		for _, sb in builds do
			for _, p in sb.parts do
				if p:GetAttribute("Cut") then
					cut += 1
					expect.truthy(
						p.CFrame.Position.X > -1e-3,
						engine.id .. " " .. p.Name .. " cut part on the aisle side"
					)
				end
			end
		end
		expect.truthy(cut > 0, engine.id .. " has cutaway parts")
		for _, slot in { "Crankshaft", "ConnectingRods", "Pistons" } do
			expect.truthy(builds[slot].internal, engine.id .. " " .. slot .. " is internal")
		end
		expect.truthy(not builds.Muffler.internal, engine.id .. " muffler is external")
	end
end)

T.it("bolted slots carry fasteners for the install animation", function()
	local ALWAYS = {
		"Block",
		"MainBearings",
		"Timing",
		"Lubrication",
		"IntakeManifold",
		"AirIntake",
		"FuelSystem",
		"Ignition",
		"ECU",
		"Cooling",
		"ExhaustManifold",
		"ExhaustPiping",
		"Muffler",
	}
	local PISTON = { "CylinderHead", "Camshaft" }
	local BOOSTED = { "Turbo", "Wastegate", "Intercooler" }
	for _, engine in EngineDefinitions.list do
		local builds, _, plan = buildAll(engine, engine.stock)
		local slots = table.clone(ALWAYS)
		if engine.architecture ~= "Rotary" then
			table.move(PISTON, 1, #PISTON, #slots + 1, slots)
		end
		if plan.config ~= "NA" then
			table.move(BOOSTED, 1, #BOOSTED, #slots + 1, slots)
			if builds.BlowOff and #builds.BlowOff.parts > 0 then
				table.insert(slots, "BlowOff")
			end
		end
		for _, slot in slots do
			local sb = builds[slot]
			expect.truthy(sb ~= nil, engine.id .. " has " .. slot)
			expect.truthy(#sb.fasteners >= 1, engine.id .. " " .. slot .. " fasteners " .. #sb.fasteners)
			for _, f in sb.fasteners do
				expect.truthy(#f.parts > 0 and f.length > 0, engine.id .. " fastener parts")
				expect.near(f.axis.Magnitude, 1, 1e-4, engine.id .. " fastener axis")
			end
		end
	end
end)

T.it("paint zones match the slot definitions", function()
	for _, engine in EngineDefinitions.list do
		local builds = buildAll(engine, engine.stock)
		for _, slot in PartSlots.list do
			local sb = builds[slot.key]
			if sb then
				for _, p in sb.parts do
					local zone = p:GetAttribute("PaintZone")
					if zone ~= nil then
						expect.equal(zone, slot.paintZone, engine.id .. " " .. slot.key .. " paint zone")
					end
				end
			end
		end
		local blockZone = 0
		for _, p in builds.Block.parts do
			if p:GetAttribute("PaintZone") == "Block" then
				blockZone += 1
			end
		end
		expect.truthy(blockZone > 0, engine.id .. " block is paintable")
	end
end)

T.it("the kinematics stay consistent with the simulation's crank angle", function()
	-- The rest pose (crank 0) is cylinder 1 at firing TDC: its piston is at
	-- the top of its travel.
	for _, engine in EngineDefinitions.list do
		if engine.architecture ~= "Rotary" then
			local spec = M.BuildModel.derive(engine.id, engine.stock)
			local layout = EngineGeometry.layout(engine, spec)
			local first = layout.cylinders[1]
			expect.near(first.fire, 0, 1e-9, engine.id .. " cylinder 1 fires at 0")
			expect.near(
				EngineGeometry.pistonDistance(layout, first, 0),
				layout.crankRadius + layout.rodLength,
				1e-9,
				engine.id .. " TDC at rest"
			)
		end
	end
	local _ = CFrame
end)
