--!nocheck
-- Exports the game data tables as JSON for the web port.
-- Usage: lune run tests/tools/export_web_data.luau <outdir>
local serde = require("@lune/serde")
local fs = require("@lune/fs")
local process = require("@lune/process")
local Harness = require("../Harness")
local game = Harness.loadPlace()
local load = Harness.sharedLoader(game)

local outDir = process.args[1] or "web/src/data/generated"

local function hex(c)
	local function b(v)
		return math.clamp(math.floor(v * 255 + 0.5), 0, 255)
	end
	return string.format("#%02x%02x%02x", b(c.R), b(c.G), b(c.B))
end

local function isArray(t)
	local n = #t
	local count = 0
	for _ in t do
		count += 1
	end
	return count == n and (n > 0 or next(t) == nil)
end

local function convert(v, seen)
	local kind = typeof(v)
	if kind == "table" then
		if seen[v] then
			return seen[v]
		end
		local out = {}
		seen[v] = out
		if isArray(v) and #v > 0 then
			for i, item in v do
				local c = convert(item, seen)
				if c ~= nil then
					out[i] = c
				end
			end
		else
			for k, item in v do
				local c = convert(item, seen)
				if c ~= nil then
					out[tostring(k)] = c
				end
			end
			if next(out) == nil then
				-- serde encodes an empty table as [], mark it as an object
				out.__empty = true
			end
		end
		return out
	elseif kind == "Color3" then
		return hex(v)
	elseif kind == "Vector3" then
		return { v.X, v.Y, v.Z }
	elseif kind == "EnumItem" then
		return v.Name
	elseif kind == "function" then
		return nil
	elseif kind == "number" then
		if v ~= v or v == math.huge or v == -math.huge then
			error("non-finite number in data")
		end
		return v
	elseif kind == "string" or kind == "boolean" then
		return v
	end
	error("cannot export value of type " .. kind)
end

local function dump(name, value)
	local text = serde.encode("json", convert(value, {}), true)
	text = text:gsub('"__empty": true', "")
	fs.writeFile(outDir .. "/" .. name .. ".json", text)
	print("wrote " .. name .. ".json (" .. #text .. " bytes)")
end

local EngineDefinitions = load("Data/EngineDefinitions")
local PartSlots = load("Data/PartSlots")
local PartCatalog = load("Data/PartCatalog")
local Progression = load("Data/Progression")

dump("engines", EngineDefinitions.list)
dump("slots", PartSlots.list)
dump("parts", PartCatalog.list)

local prog = {}
for k, v in Progression do
	if type(v) ~= "function" and not k:match("ById$") and k ~= "paintById" then
		prog[k] = v
	end
end
dump("progression", prog)
