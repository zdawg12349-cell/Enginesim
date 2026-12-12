--!nocheck
-- Test runner: lune run tests/run.luau [suiteName ...]
-- Requires a fresh build: rojo build -o build/test.rbxl

local fs = require("@lune/fs")
local process = require("@lune/process")
local TestLib = require("./TestLib")

local filter = {}
for _, arg in process.args do
	filter[arg] = true
end

local names = {}
for _, file in fs.readDir("tests/suites") do
	local name = file:match("^(.-)%.luau$")
	if name and (next(filter) == nil or filter[name]) then
		table.insert(names, name)
	end
end
table.sort(names)

local start = os.clock()
for _, name in names do
	require("./suites/" .. name)
end

local results = TestLib.results()
print(string.format("\n%d passed, %d failed (%.1f s)", results.passed, results.failed, os.clock() - start))
if results.failed > 0 then
	print("\nFailures:")
	for _, failure in results.failures do
		print(string.format(" - [%s] %s", failure.suite, failure.name))
	end
	process.exit(1)
end
