--!nocheck
-- Minimal test framework for Lune: describe/it blocks, expectations and a
-- summary. Failures report the suite, test name and message.

local TestLib = {}

local results = { passed = 0, failed = 0, failures = {} }
local currentSuite = "?"

function TestLib.suite(name: string)
	currentSuite = name
	print("\n== " .. name)
end

function TestLib.it(name: string, fn: () -> ())
	local start = os.clock()
	local ok, err = xpcall(fn, function(e)
		return tostring(e) .. "\n" .. debug.traceback(nil, 2)
	end)
	local ms = (os.clock() - start) * 1000
	if ok then
		results.passed += 1
		print(string.format("  ok   %s (%.0f ms)", name, ms))
	else
		results.failed += 1
		table.insert(results.failures, { suite = currentSuite, name = name, err = err })
		print(string.format("  FAIL %s\n       %s", name, (tostring(err):gsub("\n", "\n       "))))
	end
end

local function fmt(v: any): string
	if type(v) == "number" then
		return string.format("%.6g", v)
	end
	return tostring(v)
end

local function fail(message: string, level: number?)
	error(message, (level or 1) + 2)
end

local expect = {}

function expect.truthy(v: any, message: string?)
	if not v then
		fail((message or "expected truthy") .. ", got " .. fmt(v))
	end
end

function expect.falsy(v: any, message: string?)
	if v then
		fail((message or "expected falsy") .. ", got " .. fmt(v))
	end
end

function expect.equal(actual: any, expected: any, message: string?)
	if actual ~= expected then
		fail(string.format("%sexpected %s, got %s", message and (message .. ": ") or "", fmt(expected), fmt(actual)))
	end
end

function expect.near(actual: number, expected: number, tolerance: number, message: string?)
	if type(actual) ~= "number" or math.abs(actual - expected) > tolerance then
		fail(
			string.format(
				"%sexpected %s +/- %s, got %s",
				message and (message .. ": ") or "",
				fmt(expected),
				fmt(tolerance),
				fmt(actual)
			)
		)
	end
end

function expect.greater(actual: number, threshold: number, message: string?)
	if type(actual) ~= "number" or not (actual > threshold) then
		fail(string.format("%sexpected > %s, got %s", message and (message .. ": ") or "", fmt(threshold), fmt(actual)))
	end
end

function expect.less(actual: number, threshold: number, message: string?)
	if type(actual) ~= "number" or not (actual < threshold) then
		fail(string.format("%sexpected < %s, got %s", message and (message .. ": ") or "", fmt(threshold), fmt(actual)))
	end
end

function expect.between(actual: number, lo: number, hi: number, message: string?)
	if type(actual) ~= "number" or actual < lo or actual > hi then
		fail(
			string.format(
				"%sexpected in [%s, %s], got %s",
				message and (message .. ": ") or "",
				fmt(lo),
				fmt(hi),
				fmt(actual)
			)
		)
	end
end

function expect.finite(actual: any, message: string?)
	if type(actual) ~= "number" or actual ~= actual or actual == math.huge or actual == -math.huge then
		fail((message or "expected a finite number") .. ", got " .. fmt(actual))
	end
end

-- Expects fn to return false/nil as the first value (validator rejection).
function expect.rejects(ok: any, reason: any, message: string?)
	if ok then
		fail((message or "expected rejection") .. " but it was accepted")
	end
	if type(reason) ~= "string" or #reason == 0 then
		fail((message or "rejection") .. " must carry a readable reason")
	end
end

TestLib.expect = expect

function TestLib.results()
	return results
end

return TestLib
