--!strict
-- Token-bucket rate limiting per key (player + action). Requests beyond the
-- budget are rejected without doing any work.

local RateLimiter = {}
RateLimiter.__index = RateLimiter

export type RateLimiter = typeof(setmetatable(
	{} :: { _rate: number, _burst: number, _buckets: { [any]: { tokens: number, last: number } }, _clock: () -> number },
	RateLimiter
))

-- rate: tokens per second, burst: bucket size.
function RateLimiter.new(rate: number, burst: number, clock: (() -> number)?): RateLimiter
	return setmetatable({ _rate = rate, _burst = burst, _buckets = {}, _clock = clock or os.clock }, RateLimiter)
end

function RateLimiter.allow(self: RateLimiter, key: any, cost: number?): boolean
	local now = self._clock()
	local bucket = self._buckets[key]
	if not bucket then
		bucket = { tokens = self._burst, last = now }
		self._buckets[key] = bucket
	end
	bucket.tokens = math.min(self._burst, bucket.tokens + (now - bucket.last) * self._rate)
	bucket.last = now
	local c = cost or 1
	if bucket.tokens < c then
		return false
	end
	bucket.tokens -= c
	return true
end

function RateLimiter.forget(self: RateLimiter, key: any)
	self._buckets[key] = nil
end

return RateLimiter
