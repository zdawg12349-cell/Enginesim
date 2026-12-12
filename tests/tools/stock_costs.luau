--!nocheck
-- Prints the value of every engine's stock parts and its full upgrade cost.
local F = require("../Fixtures")
local M = F.M
for _, engine in M.EngineDefinitions.list do
	local stock, maxed = 0, 0
	for _, partId in engine.stock do
		stock += M.PartCatalog.priceFor(M.PartCatalog.byId[partId], engine)
	end
	for _, slot in M.PartSlots.list do
		local best = 0
		for _, part in M.Compatibility.optionsFor(engine, slot.key) do
			best = math.max(best, M.PartCatalog.priceFor(part, engine))
		end
		maxed += best
	end
	print(string.format("%-12s price %7d stock parts %6d top parts %7d", engine.id, engine.price, stock, maxed))
end
