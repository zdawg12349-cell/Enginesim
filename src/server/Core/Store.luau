--!strict
-- Session-locked persistence on top of a DataStore-like object
-- (UpdateAsync / GetAsync). The lock stops two servers from editing the same
-- profile at once (e.g. a fast server hop) so progress is never overwritten
-- by stale data. Works with the real DataStoreService or a test double.
--
-- Record layout: { data = <profile>, lock = { jobId, time }?, savedAt }

local Store = {}
Store.__index = Store

Store.LOCK_TIMEOUT = 30 * 60 -- a lock older than this is considered abandoned
Store.LOAD_ATTEMPTS = 4
Store.LOCK_RETRY_SECONDS = 6
Store.MAX_RETRIES = 4

export type Options = {
	jobId: string,
	now: () -> number,
	wait: (number) -> (),
	log: ((string) -> ())?,
}

function Store.new(dataStore: any, options: Options)
	return setmetatable({ _ds = dataStore, _o = options }, Store)
end

-- Runs fn with retries on errors (throttling, outages). Returns ok, result.
function Store._retry(self: any, label: string, fn: () -> any): (boolean, any)
	local lastErr
	for attempt = 1, Store.MAX_RETRIES do
		local ok, result = pcall(fn)
		if ok then
			return true, result
		end
		lastErr = result
		if self._o.log then
			self._o.log(string.format("%s failed (attempt %d): %s", label, attempt, tostring(result)))
		end
		if attempt < Store.MAX_RETRIES then
			self._o.wait(2 ^ (attempt - 1))
		end
	end
	return false, lastErr
end

-- Loads and locks a profile. Returns ok, data (nil for a new player) or
-- ok=false with a reason ("locked" or an error message).
function Store.load(self: any, key: string): (boolean, any)
	local options = self._o
	for attempt = 1, Store.LOAD_ATTEMPTS do
		local lockedByOther = false
		local loaded = nil
		local ok, err = self:_retry("Load " .. key, function()
			lockedByOther = false
			return self._ds:UpdateAsync(key, function(record: any): any
				local now = options.now()
				if type(record) ~= "table" then
					record = { data = nil }
				end
				local lock = record.lock
				if
					type(lock) == "table"
					and lock.jobId ~= options.jobId
					and type(lock.time) == "number"
					and now - lock.time < Store.LOCK_TIMEOUT
				then
					lockedByOther = true
					return nil -- cancel the write
				end
				record.lock = { jobId = options.jobId, time = now }
				loaded = record.data
				return record
			end)
		end)
		if not ok then
			return false, tostring(err)
		end
		if not lockedByOther then
			return true, loaded
		end
		if attempt < Store.LOAD_ATTEMPTS then
			options.wait(Store.LOCK_RETRY_SECONDS)
		end
	end
	return false, "locked"
end

-- Saves a profile if this server still holds the lock. `release` clears the
-- lock (player left). Returns ok, reason.
function Store.save(self: any, key: string, data: any, release: boolean): (boolean, string?)
	local options = self._o
	local lostLock = false
	local ok, err = self:_retry("Save " .. key, function()
		lostLock = false
		return self._ds:UpdateAsync(key, function(record: any): any
			if type(record) == "table" and type(record.lock) == "table" and record.lock.jobId ~= options.jobId then
				lostLock = true
				return nil
			end
			local now = options.now()
			return {
				data = data,
				lock = if release then nil else { jobId = options.jobId, time = now },
				savedAt = now,
			}
		end)
	end)
	if not ok then
		return false, tostring(err)
	end
	if lostLock then
		return false, "Another server owns this profile; save skipped to avoid overwriting newer data."
	end
	return true, nil
end

return Store
