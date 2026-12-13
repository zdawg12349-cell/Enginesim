--!nocheck
-- Engine layout and kinematics: crank phasing matches the firing order,
-- pistons stay in their bores, valves open at the right strokes and rotary
-- rotors trace their housing.

local roblox = require("@lune/roblox")
local Vector3 = roblox.Vector3
local T = require("../TestLib")
local F = require("../Fixtures")
local expect = T.expect
local M = F.M

local EngineGeometry = F.load("Engine/EngineGeometry")
local EngineDefinitions = M.EngineDefinitions

local TAU = 2 * math.pi

local function layoutOf(engine)
	return EngineGeometry.layout(engine, F.spec(engine.id))
end

T.suite("Engine geometry")

T.it("builds a layout for every engine with sane dimensions", function()
	for _, engine in EngineDefinitions.list do
		local g = layoutOf(engine)
		expect.truthy(g.length > 0.5 and g.length < 10, engine.id .. " length " .. g.length)
		expect.truthy(g.deck > 0.2 and g.deck < 4, engine.id .. " deck " .. g.deck)
		if g.isRotary then
			expect.equal(#g.rotors, engine.rotors, engine.id .. " rotors")
		else
			expect.equal(#g.cylinders, engine.cylinders, engine.id .. " cylinders")
			expect.equal(#g.banks, if engine.architecture == "Inline" then 1 else 2, engine.id .. " banks")
			expect.truthy(#g.journals >= 2, engine.id .. " journals")
			for j = 2, #g.journals do
				expect.truthy(g.journals[j] > g.journals[j - 1], engine.id .. " journals sorted")
			end
			for _, c in g.cylinders do
				expect.truthy(c.z > g.zFront and c.z < g.zRear, engine.id .. " cylinder inside block")
				-- Vector3 is single precision.
				expect.near(c.axis.Magnitude, 1, 1e-6, "unit axis")
				expect.near(c.axis:Dot(c.side), 0, 1e-6, "side is perpendicular")
			end
		end
	end
end)

T.it("each piston reaches firing TDC exactly at its slot in the firing order", function()
	for _, engine in EngineDefinitions.list do
		if engine.architecture ~= "Rotary" then
			local g = layoutOf(engine)
			local r, l = g.crankRadius, g.rodLength
			local seen = {}
			for _, c in g.cylinders do
				expect.near(
					EngineGeometry.pistonDistance(g, c, c.fire),
					r + l,
					1e-9,
					engine.id .. " TDC cyl " .. c.index
				)
				expect.near(
					EngineGeometry.pistonDistance(g, c, c.fire + math.pi),
					l - r,
					1e-9,
					engine.id .. " BDC cyl " .. c.index
				)
				expect.near(EngineGeometry.cyclePosition(c, c.fire), 0, 1e-9, "cycle starts at firing TDC")
				local key = math.floor(math.deg(c.fire) + 0.5)
				expect.falsy(seen[key], engine.id .. " two cylinders fire together")
				seen[key] = true
			end
			-- Even firing: N events spread across 720 degrees.
			local interval = 720 / engine.cylinders
			for position, cyl in engine.firingOrder do
				expect.near(
					math.deg(g.cylinders[cyl].fire),
					(position - 1) * interval,
					1e-6,
					engine.id .. " firing slot"
				)
			end
		end
	end
end)

T.it("pistons stay within the stroke, rods keep their length and crowns stay below the deck", function()
	for _, engine in EngineDefinitions.list do
		if engine.architecture ~= "Rotary" then
			local g = layoutOf(engine)
			for step = 0, 71 do
				local theta = step * TAU / 72 * 2
				for _, c in g.cylinders do
					local d = EngineGeometry.pistonDistance(g, c, theta)
					expect.between(d, g.rodLength - g.crankRadius - 1e-9, g.rodLength + g.crankRadius + 1e-9, "travel")
					local _, length = EngineGeometry.rodCFrame(g, c, theta)
					expect.near(length, g.rodLength, 1e-6, engine.id .. " rod length")
					local pin = EngineGeometry.wristPin(g, c, theta)
					local along = pin.X * c.axis.X + pin.Y * c.axis.Y
					expect.near(along, d, 1e-5, "wrist pin on the cylinder axis")
					expect.truthy(d + g.compressionHeight <= g.deck + 1e-9, engine.id .. " crown below deck")
				end
			end
		end
	end
end)

T.it("bores on the same bank never overlap and opposed rods are staggered", function()
	for _, engine in EngineDefinitions.list do
		if engine.architecture ~= "Rotary" then
			local g = layoutOf(engine)
			for _, bank in g.banks do
				for a = 1, #bank.cylinders do
					for b = a + 1, #bank.cylinders do
						local ca = g.cylinders[bank.cylinders[a]]
						local cb = g.cylinders[bank.cylinders[b]]
						expect.truthy(math.abs(ca.z - cb.z) >= g.bore, engine.id .. " bores overlap")
					end
				end
			end
			if #g.banks == 2 then
				for _, a in g.banks[1].cylinders do
					for _, b in g.banks[2].cylinders do
						expect.truthy(
							math.abs(g.cylinders[a].z - g.cylinders[b].z) > g.bore * 0.2,
							engine.id .. " opposed cylinders share a plane"
						)
					end
				end
			end
		end
	end
end)

T.it("valves open on the right strokes", function()
	local g = layoutOf(EngineDefinitions.byId.i4_na_20)
	local c = g.cylinders[1]
	local function at(deg)
		return c.fire + math.rad(deg)
	end
	expect.near(EngineGeometry.valveLift(c, at(0), true), 0, 1e-9, "exhaust closed at firing TDC")
	expect.near(EngineGeometry.valveLift(c, at(0), false), 0, 1e-9, "intake closed at firing TDC")
	expect.truthy(EngineGeometry.valveLift(c, at(255), true) > 0.95, "exhaust wide open mid exhaust stroke")
	expect.near(EngineGeometry.valveLift(c, at(255), false), 0, 1e-9, "intake shut on the exhaust stroke")
	expect.truthy(EngineGeometry.valveLift(c, at(465), false) > 0.95, "intake wide open mid intake stroke")
	expect.near(EngineGeometry.valveLift(c, at(465), true), 0, 1e-9, "exhaust shut on the intake stroke")
	local overlapEx = EngineGeometry.valveLift(c, at(360), true)
	local overlapIn = EngineGeometry.valveLift(c, at(360), false)
	expect.truthy(overlapEx > 0 and overlapIn > 0, "both valves cracked open at overlap TDC")
	expect.near(EngineGeometry.valveLift(c, at(620), false), 0, 1e-9, "compression stroke sealed")
	expect.truthy(
		EngineGeometry.valveLift(c, at(345), false, 1.25) > EngineGeometry.valveLift(c, at(345), false, 1),
		"longer duration opens earlier"
	)
end)

T.it("rotary rotors orbit at the eccentricity, turn at a third of shaft speed and stay in the housing", function()
	for _, id in { "r2_13", "r3_20" } do
		local engine = EngineDefinitions.byId[id]
		local g = layoutOf(engine)
		local e, R = g.eccentricity, g.rotorRadius
		for _, rotor in g.rotors do
			for step = 0, 89 do
				local theta = step * TAU / 30
				local centre, angle = EngineGeometry.rotorPose(g, rotor, theta)
				expect.near(Vector3.new(centre.X, centre.Y, 0).Magnitude, e, 1e-5, id .. " orbit radius")
				expect.near(angle, (theta + rotor.phase) / 3, 1e-9, id .. " one-third speed")
				-- Apexes lie on the epitrochoid |p| <= R + e (housing major radius).
				for k = 0, 2 do
					local apex = angle + k * TAU / 3
					local p = Vector3.new(centre.X + math.sin(apex) * R, centre.Y + math.cos(apex) * R, 0)
					expect.truthy(p.Magnitude <= R + e + 1e-5, id .. " apex inside the housing")
				end
			end
		end
		local phases = {}
		for _, rotor in g.rotors do
			table.insert(phases, math.deg(rotor.phase))
		end
		table.sort(phases)
		for i = 2, #phases do
			expect.near(phases[i] - phases[i - 1], 360 / #phases, 1e-6, id .. " lobes evenly phased")
		end
	end
end)

T.it("a stroker crank lengthens the stroke and shortens the rods to keep the deck", function()
	local engine = EngineDefinitions.byId.i4_na_20
	local stock = EngineGeometry.layout(engine, F.spec("i4_na_20"))
	local stroker = EngineGeometry.layout(engine, F.spec("i4_na_20", { Crankshaft = "crank_stroker" }))
	expect.truthy(stroker.stroke > stock.stroke, "longer stroke")
	expect.truthy(stroker.rodLength < stock.rodLength, "shorter rods")
	expect.near(stroker.crankRadius + stroker.rodLength, stock.crankRadius + stock.rodLength, 1e-9, "same TDC height")
end)
