--!nocheck
-- Builds the procedural model of each engine's stock build and prints part
-- and fastener counts per slot, the overall bounds and the anchors
-- (calibration aid).
-- Usage: lune run tests/tools/model_report.luau [engineId] [--slots]
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local Vector3 = roblox.Vector3
local Harness = require("../Harness")
local game = Harness.loadPlace()
local load = Harness.sharedLoader(game)
local req = Harness.newRequire(game)
local function client(path: string): any
	return req(Harness.find(game, "StarterPlayer/StarterPlayerScripts/Client/" .. path))
end

local E = load("Data/EngineDefinitions")
local B = load("Engine/BuildModel")
local PartSlots = load("Data/PartSlots")
local EngineGeometry = load("Engine/EngineGeometry")
local Plan = client("EngineView/Plan")
local ModelBuilder = client("EngineView/ModelBuilder")

local only, showSlots = nil, false
for _, arg in process.args do
	if arg == "--slots" then
		showSlots = true
	else
		only = arg
	end
end

for _, engine in E.list do
	if only == nil or only == engine.id then
		local installed = engine.stock
		local spec = B.derive(engine.id, installed)
		local layout = EngineGeometry.layout(engine, spec)
		local plan = Plan.compute(layout, installed)
		local total = 0
		local lo, hi = Vector3.one * math.huge, -Vector3.one * math.huge
		local counts = {}
		local anchors = {}
		for _, slot in PartSlots.list do
			local partId = installed[slot.key]
			if partId then
				local sb = ModelBuilder.buildSlot(engine, layout, plan, installed, slot.key, partId)
				total += #sb.parts
				table.insert(counts, string.format("%s %d/%d", slot.key, #sb.parts, #sb.fasteners))
				for _, p in sb.parts do
					lo = lo:Min(p.CFrame.Position)
					hi = hi:Max(p.CFrame.Position)
				end
				for name in sb.anchors do
					table.insert(anchors, name)
				end
			end
		end
		table.sort(anchors)
		local size = hi - lo
		print(
			string.format(
				"%-11s %-8s parts %4d  bounds %.2f x %.2f x %.2f studs (%.2f x %.2f x %.2f m)",
				engine.id,
				plan.config,
				total,
				size.X,
				size.Y,
				size.Z,
				size.X * 0.2,
				size.Y * 0.2,
				size.Z * 0.2
			)
		)
		if showSlots then
			print("   " .. table.concat(counts, ", "))
			print("   anchors: " .. table.concat(anchors, " "))
		end
	end
end
