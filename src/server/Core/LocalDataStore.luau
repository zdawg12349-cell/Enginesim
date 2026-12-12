--!strict
-- In-memory stand-in for a GlobalDataStore (UpdateAsync / GetAsync /
-- SetAsync / RemoveAsync). Values are deep-copied on every read and write,
-- like the real service serialises them.
--
-- Used in two places:
--   * Studio sessions of an unpublished place or without "Enable Studio
--     Access to API Services": the game still runs, but nothing persists
--     after the session (a warning says so). Live servers never use it.
--   * Automated tests, which also use `failNext` to simulate outages.

local LocalDataStore = {}
LocalDataStore.__index = LocalDataStore

local function deepCopy(value: any): any
	if type(value) ~= "table" then
		return value
	end
	local out = {}
	for k, v in value do
		out[deepCopy(k)] = deepCopy(v)
	end
	return out
end
LocalDataStore.deepCopy = deepCopy

function LocalDataStore.new()
	return setmetatable({ _data = {}, failNext = 0, calls = 0 }, LocalDataStore)
end

local function maybeFail(self: any)
	self.calls += 1
	if self.failNext > 0 then
		self.failNext -= 1
		error("502: simulated DataStore outage", 0)
	end
end

function LocalDataStore.GetAsync(self: any, key: string): any
	maybeFail(self)
	return deepCopy(self._data[key])
end

function LocalDataStore.SetAsync(self: any, key: string, value: any)
	maybeFail(self)
	self._data[key] = deepCopy(value)
end

function LocalDataStore.RemoveAsync(self: any, key: string): any
	maybeFail(self)
	local old = self._data[key]
	self._data[key] = nil
	return old
end

-- transform(current) returns the new value, or nil to cancel the write.
function LocalDataStore.UpdateAsync(self: any, key: string, transform: (any) -> any): any
	maybeFail(self)
	local new = transform(deepCopy(self._data[key]))
	if new == nil then
		return nil
	end
	self._data[key] = deepCopy(new)
	return deepCopy(new)
end

return LocalDataStore
