--!nocheck
-- Client engine view: model lifecycle and partial rebuilds, world posing on
-- the stand, telemetry-driven animation, exploded/cutaway/ghost/paint/glow
-- views, the install timeline and the assembly animator's job handoff.

local roblox = require("@lune/roblox")
local Vector3 = roblox.Vector3
local CFrame = roblox.CFrame
local Instance = roblox.Instance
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

local WorkshopLayout = shared("Data/WorkshopLayout")
local Progression = shared("Data/Progression")
local EngineView = client("EngineView/EngineView")
local ModelBuilder = client("EngineView/ModelBuilder")
local InstallTimeline = client("EngineView/InstallTimeline")
local AssemblyAnimator = client("EngineView/AssemblyAnimator")
local EngineDefinitions = M.EngineDefinitions
local PartCatalog = M.PartCatalog

local TAU = 2 * math.pi
local workspace = F.game:GetService("Workspace")
local container = Instance.new("Folder")
container.Name = "TestEngines"
container.Parent = workspace

local function near(a, b, tol)
	return (a - b).Magnitude <= (tol or 1e-3)
end

local function newView(bay: number?)
	local index = bay or 1
	return EngineView.new({
		parent = container,
		mount = WorkshopLayout.standCFrame(index),
		mountFaceZ = WorkshopLayout.MOUNT_FACE_Z,
		bench = WorkshopLayout.BAYS[index] * CFrame.new(-12, 3.65, 16),
		name = "Bay" .. index,
	})
end

local function stock(engineId: string, overrides: { [string]: any }?)
	return F.installed(engineId, overrides)
end

local function running(rpm: number, extra: { [string]: any }?)
	local t = {
		rpm = rpm,
		throttle = 0.3,
		torque = 120,
		egt = 600,
		fan = 0.5,
		turbos = nil,
		wastegate = 0,
		bov = 0,
		running = true,
		cranking = false,
	}
	for k, v in extra or {} do
		t[k] = v
	end
	return t
end

local function moverNamed(entry, name: string)
	for _, m in entry.build.movers do
		if m.part.Name == name then
			return m
		end
	end
	return nil
end

T.suite("Engine view")

T.it("works out exactly which slots to rebuild", function()
	local base = stock("i4_t_20")
	-- A muffler swap rebuilds the plumbing group only.
	local muffler = table.clone(base)
	muffler.Muffler = "muffler_perf"
	local rebuild = ModelBuilder.slotsToRebuild(base, muffler)
	expect.truthy(rebuild.Muffler and rebuild.Turbo and rebuild.ExhaustPiping, "plumbing rebuilt")
	expect.truthy(not rebuild.Block and not rebuild.Pistons and not rebuild.CylinderHead, "bottom end kept")
	-- A gasket change rebuilds the head (its fasteners follow the gasket).
	local gasket = table.clone(base)
	gasket.HeadGasket = "gasket_mls"
	rebuild = ModelBuilder.slotsToRebuild(base, gasket)
	expect.truthy(rebuild.HeadGasket and rebuild.CylinderHead, "head follows gasket")
	expect.truthy(not rebuild.Muffler, "plumbing kept")
	-- Removing a slot rebuilds (removes) it.
	local removed = table.clone(base)
	removed.ECU = nil
	rebuild = ModelBuilder.slotsToRebuild(base, removed)
	expect.truthy(rebuild.ECU, "removed slot listed")
	expect.equal(next(ModelBuilder.slotsToRebuild(base, base)), nil, "no change, no rebuild")
end)

T.it("builds a station and rebuilds only what changed", function()
	local view = newView(1)
	view:setBuild("i4_t_20", stock("i4_t_20"), {}, false)
	local before = {}
	local count = 0
	for slot, entry in view.entries do
		before[slot] = entry
		count += 1
	end
	expect.equal(count, 24 - 0 - (if stock("i4_t_20").BlowOff then 0 else 1), "one entry per installed slot")
	local installed = stock("i4_t_20")
	installed.Muffler = "muffler_perf"
	view:setBuild("i4_t_20", installed, {}, false)
	expect.truthy(view.entries.Block == before.Block, "block kept")
	expect.truthy(view.entries.Pistons == before.Pistons, "pistons kept")
	expect.truthy(view.entries.Muffler ~= before.Muffler, "muffler rebuilt")
	expect.equal(view.entries.Muffler.build.partId, "muffler_perf", "new muffler")
	expect.truthy(before.Muffler.build.folder.Parent == nil, "old muffler destroyed")
	-- A stroker crank changes the geometry: everything is rebuilt.
	local stroker = table.clone(installed)
	expect.truthy(PartCatalog.byId.crank_stroker ~= nil, "stroker crank exists")
	stroker.Crankshaft = "crank_stroker"
	local blockBefore = view.entries.Block
	view:setBuild("i4_t_20", stroker, {}, false)
	expect.truthy(view.entries.Block ~= blockBefore, "geometry change rebuilds everything")
	expect.truthy(blockBefore.build.folder.Parent == nil, "old block destroyed")
	installed = stroker
	-- Unknown or misplaced part ids are ignored rather than breaking the model.
	local bogus = table.clone(installed)
	bogus.Muffler = "not_a_part"
	bogus.ECU = "muffler_stock"
	view:setBuild("i4_t_20", bogus, {}, false)
	expect.equal(view.entries.Muffler, nil, "unknown part ignored")
	expect.equal(view.entries.ECU, nil, "part in the wrong slot ignored")
	-- Clearing the build removes the model.
	view:setBuild(nil, nil, nil, false)
	expect.equal(next(view.entries), nil, "cleared")
	view:destroy()
	expect.truthy(view.model.Parent == nil, "destroyed")
end)

T.it("poses the engine on its stand with the rear face at the mount head", function()
	local view = newView(3)
	view:setBuild("i6_na_30", stock("i6_na_30"), {}, false)
	view:step(1 / 60, view.mount.Position)
	local mount = WorkshopLayout.standCFrame(3)
	for _, part in view.entries.Block.statics do
		expect.truthy(near(part.CFrame.Position, (mount * view.entries.Block.build.home[part]).Position), "block posed")
	end
	-- The adapter reaches the stand's mount head: model +Z maps to the bay's
	-- +X where the post stands.
	local bay = WorkshopLayout.BAYS[3]
	local hub = nil
	for _, child in view.adapter:GetChildren() do
		if child.Name == "AdapterHub" then
			hub = child
		end
	end
	expect.truthy(hub ~= nil, "adapter hub")
	local local_ = bay:PointToObjectSpace(hub.CFrame.Position)
	expect.near(local_.X, WorkshopLayout.STAND_POST_X - 0.6 - 0.05, 0.02, "hub at the mount face")
	expect.near(local_.Y, WorkshopLayout.STAND_HEIGHT, 0.02, "hub at crank height")
	-- The exhaust tip points toward the aisle (the bay's look direction).
	local tip = view:anchorWorld("ExhaustTip1")
	expect.truthy(tip ~= nil, "exhaust tip anchor")
	local towardAisle = bay.LookVector
	expect.truthy(tip.LookVector:Dot(towardAisle) > 0.9, "exhaust exits toward the aisle")
	view:destroy()
end)

T.it("animates pistons, valves and turbos from telemetry without aliasing", function()
	local view = newView(2)
	view:setBuild("i4_t_20", stock("i4_t_20"), {}, false)
	view:setTelemetry(running(7000, { turbos = { 0.8 }, throttle = 1 }))
	local dt = 1 / 60
	local focus = view.mount.Position
	view:step(dt, focus)
	-- Covered pistons are not drawn; the cutaway shows them.
	view:setCutaway(true)
	local pistons = view.entries.Pistons
	local crown = moverNamed(pistons, "Crown")
	expect.truthy(crown ~= nil, "piston crown mover")
	local positions = {}
	local lastCrank = view.state.angles.crank
	for _ = 1, 90 do
		view:step(dt, focus)
		local advance = (view.state.angles.crank - lastCrank) % (12 * math.pi)
		expect.truthy(advance <= EngineView.MAX_REVS_PER_FRAME * TAU + 1e-6, "visual crank speed capped")
		lastCrank = view.state.angles.crank
		table.insert(positions, crown.part.CFrame.Position)
	end
	local moved = 0
	for i = 2, #positions do
		moved = math.max(moved, (positions[i] - positions[i - 1]).Magnitude)
	end
	expect.truthy(moved > 0.01, "pistons move")
	local pulley = moverNamed(view.entries.Cooling, "CrankPulley")
	local before = pulley.part.CFrame
	view:step(1 / 60, focus)
	-- A cylinder's X axis is its length (the crank axis); it turns about it.
	expect.truthy(pulley.part.CFrame.UpVector:Dot(before.UpVector) < 0.9999, "crank pulley turns")
	expect.truthy(view.state.angles.turbo1 ~= nil and view.state.angles.turbo1 ~= 0, "turbo wheel spins")
	expect.near(view.state.channels.throttle, 1, 0.01, "throttle plate follows the throttle")
	-- Low RPM is shown at true speed: 600 RPM = 10 rev/s.
	expect.near(EngineView.visualRate(10, EngineView.MAX_REVS_PER_FRAME * 60), 10 * 0.6, 4, "slow speeds stay close")
	expect.truthy(EngineView.visualRate(5, 24) < EngineView.visualRate(50, 24), "monotonic")
	view:destroy()
end)

T.it("skips hidden internals and distant detail", function()
	local view = newView(4)
	view:setBuild("i4_na_20", stock("i4_na_20"), {}, false)
	view:setTelemetry(running(2000))
	view:step(1 / 60, view.mount.Position)
	-- Fully assembled: pistons are covered by the head and the oil pan.
	expect.truthy(not view.entries.Pistons.shown, "covered pistons are not drawn")
	view:setCutaway(true)
	view:step(1 / 60, view.mount.Position)
	expect.truthy(view.entries.Pistons.shown, "cutaway shows pistons")
	local cutParts = 0
	for _, entry in view.entries do
		for _, part in entry.build.parts do
			if part:GetAttribute("Cut") then
				cutParts += 1
				expect.equal(part.LocalTransparencyModifier, 1, "cut part hidden")
			end
		end
	end
	expect.truthy(cutParts > 0, "cut parts exist")
	view:setCutaway(false)
	-- Far away nothing moves.
	local far = view.mount.Position + Vector3.new(500, 0, 0)
	view:step(1 / 60, far)
	local fan = moverNamed(view.entries.Cooling, "FanBlade")
	local before = fan.part.CFrame
	for _ = 1, 10 do
		view:step(1 / 60, far)
	end
	expect.truthy(near(fan.part.CFrame.Position, before.Position, 1e-6), "distant engine not animated")
	expect.equal(view.lod, "far", "far LOD")
	view:destroy()
end)

T.it("explodes the engine into its parts and puts it back together", function()
	local view = newView(5)
	view:setBuild("v6_tt_35", stock("v6_tt_35"), {}, false)
	view:step(1 / 60, view.mount.Position)
	local entry = view.entries.Muffler
	local part = entry.statics[1]
	local home = view.mount * entry.build.home[part]
	view:setExploded(true)
	for _ = 1, 180 do
		view:step(1 / 60, view.mount.Position)
	end
	local exploded = view.mount * CFrame.new(entry.build.explode) * entry.build.home[part]
	expect.truthy(near(part.CFrame.Position, exploded.Position), "exploded by the slot's offset")
	expect.truthy(entry.build.explode.Magnitude > 0.5, "muffler has an exploded offset")
	expect.truthy(view.entries.Pistons.shown, "exploded view shows internals")
	view:setExploded(false)
	for _ = 1, 180 do
		view:step(1 / 60, view.mount.Position)
	end
	expect.truthy(near(part.CFrame.Position, home.Position), "reassembled")
	view:destroy()
end)

T.it("private builds show only a covered engine", function()
	local view = newView(6)
	view:setBuild("v12_shogun", nil, nil, true)
	local slots = {}
	for slot in view.entries do
		table.insert(slots, slot)
	end
	expect.equal(#slots, 1, "only the cover")
	expect.equal(slots[1], "Cover", "cover entry")
	expect.equal(next(view.anchors), nil, "no anchors leak the build")
	local tarp = view.entries.Cover.build.parts[1]
	expect.truthy(tarp.Size.X > 1 and tarp.Size.Y > 1 and tarp.Size.Z > 1, "tarp sized to the engine")
	view:destroy()
end)

T.it("paints zones with a finish and restores natural metal", function()
	local view = newView(7)
	view:setBuild("i4_na_20", stock("i4_na_20"), { Block = { color = "Red", finish = "Matte" } }, false)
	local red = Progression.paintColor("Red")
	local painted = 0
	for _, part in view.entries.Block.build.parts do
		if part:GetAttribute("PaintZone") == "Block" then
			painted += 1
			expect.truthy(
				near(Vector3.new(part.Color.R, part.Color.G, part.Color.B), Vector3.new(red.R, red.G, red.B)),
				"red"
			)
			expect.equal(part.Material, roblox.Enum.Material.Plastic, "matte finish")
		end
	end
	expect.truthy(painted > 0, "block parts painted")
	view:setPaint({ Block = { color = "Natural", finish = "Gloss" } })
	for _, part in view.entries.Block.build.parts do
		if part:GetAttribute("PaintZone") == "Block" then
			local base = part:GetAttribute("BaseColor")
			expect.truthy(
				near(Vector3.new(part.Color.R, part.Color.G, part.Color.B), Vector3.new(base.R, base.G, base.B)),
				"restored"
			)
		end
	end
	view:destroy()
end)

T.it("exhaust parts glow with exhaust temperature", function()
	local view = newView(8)
	view:setBuild("i4_t_20", stock("i4_t_20"), {}, false)
	view:setTelemetry(running(6000, { egt = 980 }))
	for _ = 1, 240 do
		view:step(1 / 60, view.mount.Position)
	end
	local glowing, neon = 0, 0
	for _, entry in view.entries do
		for _, part in entry.build.parts do
			if part:GetAttribute("Glow") then
				glowing += 1
				if part.Material == roblox.Enum.Material.Neon then
					neon += 1
				end
			end
		end
	end
	expect.truthy(glowing > 0 and neon == glowing, "hot manifold and turbine glow")
	expect.truthy(view.light and view.light.Brightness > 1, "glow light")
	view:setTelemetry(running(800, { egt = 300 }))
	for _ = 1, 600 do
		view:step(1 / 60, view.mount.Position)
	end
	for _, entry in view.entries do
		for _, part in entry.build.parts do
			if part:GetAttribute("Glow") then
				expect.truthy(part.Material ~= roblox.Enum.Material.Neon, "cooled down")
			end
		end
	end
	expect.near(EngineView.glowAmount(400), 0, 1e-9, "no glow below 520 C")
	expect.near(EngineView.glowAmount(1050), 1, 1e-9, "full glow at 1050 C")
	view:destroy()
end)

T.it("previews a part as a ghost off its seat and anchors move with the build", function()
	local view = newView(1)
	view:setBuild("i4_na_20", stock("i4_na_20"), {}, false)
	expect.truthy(view:attachment("ExhaustTip1") ~= nil, "exhaust tip attachment")
	expect.truthy(view:attachment("Turbo1") == nil, "no turbo yet")
	view:showGhost("Turbo", "turbo_small", true)
	expect.truthy(view.ghost ~= nil, "ghost shown")
	view:step(0.5, view.mount.Position)
	for _, part in view.ghost.build.parts do
		expect.equal(part.Material, roblox.Enum.Material.ForceField, "ghost material")
	end
	local offset = view.ghost.transform.Position
	expect.truthy(offset.Magnitude > 0.2, "hovers off its seat")
	view:showGhost("Turbo", "turbo_small", false)
	local first = view.ghost.build.parts[1]
	expect.truthy(first.Color.R > first.Color.G, "red when it cannot be installed")
	view:clearGhost()
	expect.equal(view.ghost, nil, "ghost cleared")
	expect.equal(#view.temporaries, 0, "no temporaries left")
	-- Installing a turbo adds its anchors.
	local installed = stock("i4_na_20")
	installed.Turbo = "turbo_small"
	installed.ExhaustManifold = "exman_turbo_cast"
	view:setBuild("i4_na_20", installed, {}, false)
	expect.truthy(view:attachment("Turbo1") ~= nil, "turbo anchor")
	expect.truthy(view:attachment("Collector1") ~= nil, "collector anchor")
	view:destroy()
end)

T.it("shows a dyno absorber driven off the crank during a pull", function()
	local view = newView(2)
	view:setBuild("d4_20", stock("d4_20"), {}, false)
	view:setDyno(true)
	expect.truthy(view.dyno ~= nil, "absorber shown")
	expect.truthy(moverNamed(view.dyno, "DriveShaft") ~= nil, "shaft turns with the crank")
	-- Survives a rebuild while the pull runs.
	local installed = stock("d4_20")
	installed.Muffler = "muffler_perf"
	view:setBuild("d4_20", installed, {}, false)
	expect.truthy(view.dyno ~= nil, "still shown")
	view:setDyno(false)
	expect.equal(view.dyno, nil, "removed")
	view:destroy()
end)

--------------------------------------------------------------------------------
-- Install timeline
--------------------------------------------------------------------------------

local function infoFor(engineId: string, slot: string, partId: string?)
	local view = newView(1)
	view:setBuild(engineId, stock(engineId), {}, false)
	local entry = view.entries[slot]
	local sb = entry.build
	if partId then
		sb = view:_buildProjected(slot, partId)
	end
	local info = InstallTimeline.partInfo(sb, view.plan.scale)
	local bench = view:benchCFrame()
	view:destroy()
	return info, bench
end

T.it("an install runs from the bench to seated with every bolt torqued", function()
	local info, bench = infoFor("i4_na_20", "CylinderHead")
	expect.truthy(#info.fasteners >= 8, "head bolts")
	local tl = InstallTimeline.new("Install", 3.4, bench, info, nil)
	local start = InstallTimeline.sampleNew(tl, 0)
	local pickup = bench:PointToWorldSpace(InstallTimeline.PICKUP)
	expect.truthy(near(start.transform.Position + info.center, pickup, 1e-3), "starts on the bench")
	local finish = InstallTimeline.sampleNew(tl, 3.4)
	expect.truthy(near(finish.transform.Position, Vector3.zero, 1e-6), "ends seated")
	for i, cf in finish.fasteners do
		expect.truthy(near(cf.Position, Vector3.zero, 1e-5), "bolt " .. i .. " seated")
	end
	-- Slides straight in along its approach.
	local slideStart = InstallTimeline.CARRY_END * 3.4
	local slideEnd = InstallTimeline.SLIDE_END * 3.4
	local last = math.huge
	for k = 0, 10 do
		local t = slideStart + (slideEnd - slideStart) * k / 10
		local p = InstallTimeline.sampleNew(tl, t).transform.Position
		expect.truthy(p:Cross(info.approach).Magnitude < 1e-4, "on the approach line")
		expect.truthy(p.Magnitude <= last + 1e-6, "closing in")
		last = p.Magnitude
	end
	-- Carried over the engine, not through it.
	local peak = -math.huge
	for k = 0, 20 do
		local p = InstallTimeline.sampleNew(tl, InstallTimeline.CARRY_END * 3.4 * k / 20).transform.Position
		peak = math.max(peak, p.Y + info.center.Y)
	end
	expect.truthy(peak > math.max(pickup.Y, info.center.Y + info.approach.Y * info.clearance) + 0.5, "lift arc")
end)

T.it("bolts run down in torque order with ratchet clicks and a torque click each", function()
	local info, bench = infoFor("v6_tt_35", "CylinderHead")
	local n = #info.fasteners
	for _, duration in { 3.4, 3.4 * Progression.FAST_INSTALL_FACTOR } do
		local tl = InstallTimeline.new("Install", duration, bench, info, nil)
		local placeAt, seatAt = nil, nil
		local lastTorque = -1
		local torques, ratchets = 0, {}
		for _, e in tl.events do
			expect.truthy(e.time >= 0 and e.time <= duration + 1e-9, "inside the job")
			if e.kind == "place" then
				placeAt = e.time
			elseif e.kind == "seat" then
				seatAt = e.time
			elseif e.kind == "ratchet" then
				expect.truthy(placeAt ~= nil and e.time >= placeAt, "after placing")
				expect.truthy(e.fastener > lastTorque or lastTorque == -1, "in order")
				ratchets[e.fastener] = (ratchets[e.fastener] or 0) + 1
			elseif e.kind == "torque" then
				torques += 1
				expect.truthy(e.fastener == torques, "torque order")
				lastTorque = e.fastener
			end
		end
		expect.equal(torques, n, "every bolt torqued")
		for i = 1, n do
			expect.truthy((ratchets[i] or 0) >= 1, "ratchet clicks for bolt " .. i)
		end
		expect.truthy(seatAt and seatAt > placeAt, "seated after the bolts")
		-- A bolt still out before its turn, spinning as it runs down.
		local tl2 = tl
		local a = InstallTimeline.sampleNew(tl2, placeAt + 1e-3).fasteners[n]
		expect.truthy(a.Position.Magnitude > 1e-3, "last bolt still finger-tight early")
	end
end)

T.it("events are delivered exactly once across frames", function()
	local info, bench = infoFor("i4_na_20", "ExhaustManifold")
	local oldInfo = info
	local tl = InstallTimeline.new("Install", 4.1, bench, info, oldInfo)
	local seen = 0
	local t0 = 0
	for frame = 1, 400 do
		local t1 = math.min(frame / 90, 4.1)
		seen += #InstallTimeline.eventsBetween(tl, t0, t1)
		t0 = t1
	end
	-- Events at exactly t = 0 belong to the moment the job is noticed.
	local atZero = 0
	for _, e in tl.events do
		if e.time <= 0 then
			atZero += 1
		end
	end
	expect.equal(seen + atZero, #tl.events, "every event exactly once")
end)

T.it("a removal loosens bolts in reverse order and carries the part away", function()
	local info, bench = infoFor("i4_na_20", "IntakeManifold")
	local tl = InstallTimeline.new("Remove", 1.4, bench, nil, info)
	local order = {}
	for _, e in tl.events do
		if e.kind == "loosen" then
			table.insert(order, e.fastener)
		end
	end
	expect.equal(#order, #info.fasteners, "every bolt loosened")
	for i = 2, #order do
		expect.truthy(order[i] < order[i - 1], "reverse torque order")
	end
	expect.truthy(near(InstallTimeline.sampleOld(tl, 0).transform.Position, Vector3.zero, 1e-6), "starts installed")
	expect.truthy(not InstallTimeline.sampleOld(tl, 1.4).visible, "gone at the end")
	local last = tl.events[#tl.events]
	expect.equal(last.kind, "remove", "ends with the removal")
end)

T.it("a swap takes the old part off before the new one goes on", function()
	local oldInfo, bench = infoFor("i4_na_20", "Muffler")
	local newInfo = infoFor("i4_na_20", "Muffler", "muffler_perf")
	local d = Progression.installTime("Muffler", false) + Progression.installTime("Muffler", false, true)
	local tl = InstallTimeline.new("Install", d, bench, newInfo, oldInfo)
	expect.near(tl.removeTime, Progression.installTime("Muffler", false, true), 1e-6, "removal share")
	local mid = tl.removeTime * 0.5
	local waiting = InstallTimeline.sampleNew(tl, mid)
	expect.truthy(
		near(waiting.transform.Position + newInfo.center, bench:PointToWorldSpace(InstallTimeline.PICKUP)),
		"new part waits"
	)
	expect.truthy(InstallTimeline.sampleOld(tl, mid).visible, "old part still coming off")
	expect.truthy(not InstallTimeline.sampleOld(tl, tl.removeTime + 0.01).visible, "old part gone")
end)

--------------------------------------------------------------------------------
-- Assembly animator
--------------------------------------------------------------------------------

local function job(action, slot, partId, replacing, startedAt, duration)
	return {
		action = action,
		slot = slot,
		partId = partId,
		replacing = replacing,
		startedAt = startedAt,
		endsAt = startedAt + duration,
		duration = duration,
	}
end

T.it("animates an install and hands over to the rebuilt slot", function()
	local view = newView(2)
	local installed = stock("i4_na_20", { Muffler = false })
	view:setBuild("i4_na_20", installed, {}, false)
	local animator = AssemblyAnimator.new(view)
	local kinds = {}
	animator.Event:Connect(function(kind)
		kinds[kind] = (kinds[kind] or 0) + 1
	end)
	local j = job("Install", "Muffler", "muffler_stock", nil, 100, 1.8)
	animator:setJob(j)
	expect.equal(#view.temporaries, 1, "temporary model")
	for k = 0, 120 do
		local now = 100 + k / 60
		animator:step(now)
		view:step(1 / 60, view.mount.Position)
	end
	expect.truthy(kinds.place and kinds.ratchet and kinds.torque and kinds.flash, "tool events")
	-- Job over but the server's build has not arrived yet: keep showing it.
	expect.equal(#view.temporaries, 1, "held until the build arrives")
	local temp = view.temporaries[1]
	expect.truthy(near(temp.transform.Position, Vector3.zero, 1e-6), "seated")
	installed.Muffler = "muffler_stock"
	view:setBuild("i4_na_20", installed, {}, false)
	animator:buildChanged()
	expect.equal(#view.temporaries, 0, "handed over")
	expect.equal(animator.job, nil, "idle")
	animator:destroy()
	view:destroy()
end)

T.it("a cancelled swap puts the old part back", function()
	local view = newView(3)
	view:setBuild("i4_na_20", stock("i4_na_20"), {}, false)
	local animator = AssemblyAnimator.new(view)
	local j = job("Install", "Muffler", "muffler_perf", "muffler_stock", 50, 2.8)
	animator:setJob(j)
	for k = 0, 80 do
		animator:step(50 + k / 60)
		view:step(1 / 60, view.mount.Position)
	end
	local old = view.entries.Muffler
	expect.truthy(not old.visible, "old muffler off the engine")
	animator:setJob(nil)
	expect.truthy(old.visible, "restored")
	expect.truthy(near(old.transform.Position, Vector3.zero, 1e-9), "back in place")
	expect.equal(#view.temporaries, 0, "temporary dropped")
	animator:destroy()
	view:destroy()
end)

T.it("a removal job takes the part off and the rebuilt view drops it", function()
	local view = newView(4)
	local installed = stock("i4_na_20")
	view:setBuild("i4_na_20", installed, {}, false)
	local animator = AssemblyAnimator.new(view)
	local j = job("Remove", "ECU", "ecu_stock", nil, 10, 0.9)
	animator:setJob(j)
	for k = 0, 70 do
		animator:step(10 + k / 60)
	end
	expect.truthy(not view.entries.ECU.visible, "removed")
	installed.ECU = nil
	view:setBuild("i4_na_20", installed, {}, false)
	animator:step(11.2)
	expect.equal(animator.job, nil, "finished")
	expect.equal(view.entries.ECU, nil, "gone from the model")
	animator:destroy()
	view:destroy()
end)

T.it("joining mid-job skips the sounds of what already happened", function()
	local view = newView(5)
	view:setBuild("i4_na_20", stock("i4_na_20", { Muffler = false }), {}, false)
	local animator = AssemblyAnimator.new(view)
	local fired = 0
	animator.Event:Connect(function()
		fired += 1
	end)
	animator:setJob(job("Install", "Muffler", "muffler_stock", nil, 0, 1.8))
	animator:step(1.7)
	expect.equal(fired, 0, "no burst of old events")
	animator:step(1.8)
	expect.truthy(fired >= 1, "later events still play")
	animator:destroy()
	view:destroy()
end)

local _ = EngineDefinitions
