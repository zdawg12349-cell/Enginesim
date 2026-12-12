--!nocheck
-- Slots, catalog and compatibility rules: every rejection is explained, every
-- stock build is complete, and every slot has real choices.

local T = require("../TestLib")
local F = require("../Fixtures")
local expect = T.expect
local M = F.M
local Compatibility = M.Compatibility

T.suite("Parts and compatibility")

T.it("has 24 slots, each with an install order and prerequisites that exist", function()
	expect.equal(#M.PartSlots.list, 24, "slot count")
	for _, slot in M.PartSlots.list do
		for _, engine in M.EngineDefinitions.list do
			for _, prereq in M.PartSlots.prerequisitesFor(slot, engine) do
				expect.truthy(M.PartSlots.byKey[prereq] ~= nil, slot.key .. " prerequisite " .. prereq)
			end
		end
	end
end)

T.it("every stock build is complete, valid and startable", function()
	for _, engine in M.EngineDefinitions.list do
		local ok, blockers = Compatibility.canStart(engine, engine.stock)
		expect.truthy(ok, engine.id .. ": " .. table.concat(blockers, "; "))
		expect.equal(#Compatibility.validateBuild(engine, engine.stock), 0, engine.id .. " validate")
	end
end)

T.it("every slot offers at least two real options on every engine", function()
	for _, engine in M.EngineDefinitions.list do
		for _, slot in M.PartSlots.list do
			local options = Compatibility.optionsFor(engine, slot.key)
			local applicable = not (engine.fuel == "Diesel" and slot.key == "BlowOff")
			if applicable then
				expect.greater(#options, 1, engine.id .. " " .. slot.key .. " options")
			end
		end
	end
end)

T.it("every rejection carries a readable reason", function()
	for _, engine in M.EngineDefinitions.list do
		for _, part in M.PartCatalog.list do
			local fits, reason = Compatibility.fitsEngine(part, engine)
			if not fits then
				expect.truthy(type(reason) == "string" and #reason > 8, part.id .. " on " .. engine.id)
			end
			local ok, why = Compatibility.checkInstall(engine, engine.stock, part.slot, part.id)
			if not ok then
				expect.truthy(type(why) == "string" and #why > 8, "install " .. part.id .. " on " .. engine.id)
			end
		end
	end
end)

T.it("diesel, rotary and gasoline parts do not cross over", function()
	local gas = M.EngineDefinitions.byId.i4_na_20
	local diesel = M.EngineDefinitions.byId.d6_30
	local rotary = M.EngineDefinitions.byId.r2_13
	expect.rejects(Compatibility.checkInstall(gas, gas.stock, "FuelSystem", "dfuel_stock"))
	expect.rejects(Compatibility.checkInstall(diesel, diesel.stock, "Ignition", "ign_race"))
	expect.rejects(Compatibility.checkInstall(rotary, rotary.stock, "Pistons", "pistons_forged"))
	expect.rejects(Compatibility.checkInstall(gas, gas.stock, "Pistons", "rotors_race"))
end)

T.it("assembly order is enforced in both directions", function()
	local engine = M.EngineDefinitions.byId.i6_na_30
	local bare = { Block = engine.stock.Block }
	local ok, reason = Compatibility.checkInstall(engine, bare, "Pistons", engine.stock.Pistons)
	expect.rejects(ok, reason, "pistons before crank")
	ok, reason = Compatibility.checkRemove(engine, engine.stock, "Crankshaft")
	expect.rejects(ok, reason, "remove crank under the rest of the engine")
	expect.truthy(reason:find("Remove first") ~= nil, "names what to remove")
	ok, reason = Compatibility.checkRemove(engine, engine.stock, "Block")
	expect.rejects(ok, reason, "block cannot be removed")
	expect.truthy(Compatibility.checkRemove(engine, engine.stock, "Muffler"), "muffler is removable")
end)

T.it("turbo-only slots appear only on turbocharged builds", function()
	local engine = M.EngineDefinitions.byId.i4_na_20
	expect.equal(Compatibility.requirementState(engine, engine.stock, "Wastegate"), "NotApplicable", "NA wastegate")
	local turbo = table.clone(engine.stock)
	turbo.ExhaustManifold = "exman_turbo_cast"
	turbo.Turbo = "turbo_small"
	expect.equal(Compatibility.requirementState(engine, turbo, "Wastegate"), "Required", "turbo wastegate")
	local okStart, blockers = Compatibility.canStart(engine, turbo)
	expect.falsy(okStart, "turbo build without wastegate cannot start")
	expect.greater(#blockers, 0, "blockers listed")
end)

T.it("prices are finite and ownership keys are stable", function()
	for _, part in M.PartCatalog.list do
		for _, engine in M.EngineDefinitions.list do
			local price = M.PartCatalog.priceFor(part, engine)
			expect.finite(price, part.id)
			expect.truthy(price >= 0, part.id .. " price >= 0")
		end
		local key = M.PartCatalog.ownershipKey(part, "i4_na_20")
		expect.truthy(type(key) == "string" and key:find(part.id, 1, true) == 1, part.id .. " key")
	end
end)

T.it("every engine's derived spec is finite", function()
	for _, engine in M.EngineDefinitions.list do
		local spec = M.BuildModel.derive(engine.id, engine.stock)
		for key, value in spec do
			if type(value) == "number" then
				expect.finite(value, engine.id .. "." .. key)
			end
		end
	end
end)
