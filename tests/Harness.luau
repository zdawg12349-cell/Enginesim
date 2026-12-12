--!nocheck
-- Test harness: loads the Rojo-built place file with Lune and runs the game's
-- ModuleScripts against the real instance tree (script.Parent paths, Rojo
-- mapping), with a fresh module cache per environment.

local roblox = require("@lune/roblox")
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local task = require("@lune/task")

local Harness = {}

-- Lune's instance model has no yielding; everything already exists after the
-- place is deserialised, so WaitForChild is FindFirstChild that must succeed.
roblox.implementMethod("Instance", "WaitForChild", function(instance: any, name: string): any
	local child = instance:FindFirstChild(name)
	if not child then
		error(string.format("WaitForChild: %s has no child named %s", instance:GetFullName(), tostring(name)), 2)
	end
	return child
end)

Harness.PLACE_PATH = "build/test.rbxl"

function Harness.loadPlace(path: string?): any
	local file = path or Harness.PLACE_PATH
	if not fs.isFile(file) then
		error("Place file not found: " .. file .. " (run `rojo build -o build/test.rbxl` first)")
	end
	return roblox.deserializePlace(fs.readFile(file))
end

local DATATYPES = {}
for key, value in roblox do
	if type(key) == "string" and key:match("^%u") then
		DATATYPES[key] = value
	end
end

-- Returns a require(Instance) function bound to `game`. `extraGlobals` lets a
-- test inject mocks (e.g. a fake DataStoreService via `game`).
function Harness.newRequire(game: any, extraGlobals: { [string]: any }?): (any) -> any
	local cache = {}
	local loading = {}
	local function req(module: any): any
		if typeof(module) ~= "Instance" then
			error("require expects a ModuleScript instance, got " .. typeof(module), 2)
		end
		local cached = cache[module]
		if cached ~= nil then
			return cached
		end
		if loading[module] then
			error("cyclic require: " .. module:GetFullName(), 2)
		end
		loading[module] = true
		local env = {
			script = module,
			require = req,
			game = game,
			workspace = game:GetService("Workspace"),
			task = task,
			tick = os.clock,
			time = os.clock,
		}
		for key, value in DATATYPES do
			env[key] = value
		end
		for key, value in extraGlobals or {} do
			env[key] = value
		end
		local chunk = luau.load(module.Source, { debugName = module:GetFullName(), environment = env })
		local result = chunk()
		cache[module] = result
		loading[module] = nil
		return result
	end
	return req
end

-- Resolves "ReplicatedStorage/Shared/Engine/Dyno" to an instance.
function Harness.find(game: any, path: string): any
	local node = game
	for part in path:gmatch("[^/]+") do
		local child = node:FindFirstChild(part)
		if not child then
			error("Instance not found: " .. path .. " (missing " .. part .. ")")
		end
		node = child
	end
	return node
end

-- Convenience: a loader for shared modules by short path ("Engine/Dyno").
function Harness.sharedLoader(game: any, extraGlobals: { [string]: any }?): (string) -> any
	local req = Harness.newRequire(game, extraGlobals)
	return function(path: string): any
		return req(Harness.find(game, "ReplicatedStorage/Shared/" .. path))
	end
end

return Harness
