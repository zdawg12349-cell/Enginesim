--!strict
-- Defensive validators for data that crosses the client/server boundary.
-- Every function returns (ok, valueOrReason). Nothing here trusts its input's
-- type: exploiters can send any Luau value (NaN, inf, huge strings, cyclic or
-- metatabled tables, Instances) through a RemoteEvent.

local Validate = {}

local function finite(x: any): boolean
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end
Validate.finite = finite

function Validate.number(x: any, lo: number, hi: number): (boolean, any)
	if not finite(x) then
		return false, "expected a finite number"
	end
	if x < lo or x > hi then
		return false, string.format("number out of range [%g, %g]", lo, hi)
	end
	return true, x
end

function Validate.integer(x: any, lo: number, hi: number): (boolean, any)
	local ok, reason = Validate.number(x, lo, hi)
	if not ok then
		return false, reason
	end
	if x % 1 ~= 0 then
		return false, "expected an integer"
	end
	return true, x
end

function Validate.boolean(x: any): (boolean, any)
	if type(x) ~= "boolean" then
		return false, "expected a boolean"
	end
	return true, x
end

-- Strings: length-limited, no control characters.
function Validate.string(x: any, maxLength: number): (boolean, any)
	if type(x) ~= "string" then
		return false, "expected a string"
	end
	if #x == 0 or #x > maxLength then
		return false, "string length out of range"
	end
	if x:find("[%c]") then
		return false, "string contains control characters"
	end
	return true, x
end

-- Identifiers used as table keys (engine ids, part ids, setting keys).
function Validate.id(x: any): (boolean, any)
	if type(x) ~= "string" or #x == 0 or #x > 48 then
		return false, "invalid id"
	end
	if not x:match("^[%w_%-|*]+$") then
		return false, "invalid id characters"
	end
	return true, x
end

function Validate.oneOf(x: any, allowed: { [any]: any }): (boolean, any)
	if allowed[x] == nil then
		return false, "value not allowed"
	end
	return true, x
end

-- A plain table: no metatable, bounded key count. (Remote-transmitted tables
-- lose metatables anyway; this guards server-internal callers too.)
function Validate.plainTable(x: any, maxKeys: number): (boolean, any)
	if type(x) ~= "table" then
		return false, "expected a table"
	end
	if getmetatable(x) ~= nil then
		return false, "unexpected metatable"
	end
	local count = 0
	for _ in x do
		count += 1
		if count > maxKeys then
			return false, "table too large"
		end
	end
	return true, x
end

-- Dense numeric array of exactly `length` finite numbers within [lo, hi].
function Validate.numberArray(x: any, length: number, lo: number, hi: number): (boolean, any)
	local ok, reason = Validate.plainTable(x, length)
	if not ok then
		return false, reason
	end
	for i = 1, length do
		local okN = Validate.number(x[i], lo, hi)
		if not okN then
			return false, "array element " .. i .. " invalid"
		end
	end
	return true, x
end

-- Build/preset names: printable, trimmed, 1..32 chars.
function Validate.displayName(x: any): (boolean, any)
	if type(x) ~= "string" then
		return false, "expected a name"
	end
	local trimmed = x:gsub("^%s+", ""):gsub("%s+$", "")
	if #trimmed == 0 or #trimmed > 32 then
		return false, "name must be 1-32 characters"
	end
	if trimmed:find("[%c<>]") then
		return false, "name contains invalid characters"
	end
	return true, trimmed
end

return Validate
