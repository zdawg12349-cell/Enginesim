--!strict
-- Small deterministic PRNG (Marsaglia xorshift32 with a seed scrambler).
-- Used where reproducibility matters: daily challenge selection and cosmetic
-- event timing (exhaust pops). Engine damage NEVER uses randomness.

local Rng = {}
Rng.__index = Rng

export type Rng = typeof(setmetatable({} :: { _state: number }, Rng))

local function scramble(seed: number): number
	-- Fold arbitrary (possibly huge / negative / fractional) seeds into 32 bits.
	local s = math.floor(math.abs(seed)) % 4294967296
	s = bit32.bxor(s, 0x9E3779B9)
	s = bit32.bxor(s, bit32.lshift(s, 6))
	s = bit32.bxor(s, bit32.rshift(s, 11))
	if s == 0 then
		s = 0x1234567
	end
	return s
end

function Rng.new(seed: number): Rng
	local self = setmetatable({ _state = scramble(seed) }, Rng)
	-- Warm up so nearby seeds diverge quickly.
	for _ = 1, 4 do
		self:nextUInt()
	end
	return self
end

function Rng.nextUInt(self: Rng): number
	local x = self._state
	x = bit32.bxor(x, bit32.lshift(x, 13))
	x = bit32.bxor(x, bit32.rshift(x, 17))
	x = bit32.bxor(x, bit32.lshift(x, 5))
	self._state = x
	return x
end

-- Uniform float in [0, 1).
function Rng.next(self: Rng): number
	return self:nextUInt() / 4294967296
end

function Rng.range(self: Rng, lo: number, hi: number): number
	return lo + (hi - lo) * self:next()
end

function Rng.int(self: Rng, lo: number, hi: number): number
	return lo + math.floor(self:next() * (hi - lo + 1))
end

-- Fisher-Yates shuffle (in place) returning the list for chaining.
function Rng.shuffle<T>(self: Rng, list: { T }): { T }
	for i = #list, 2, -1 do
		local j = self:int(1, i)
		list[i], list[j] = list[j], list[i]
	end
	return list
end

return Rng
