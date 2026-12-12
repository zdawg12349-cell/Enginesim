--!strict
-- Numeric helpers shared by the simulation, audio, animation and UI.

local MathUtil = {}

function MathUtil.clamp(x: number, lo: number, hi: number): number
	if x < lo then
		return lo
	elseif x > hi then
		return hi
	end
	return x
end

function MathUtil.lerp(a: number, b: number, t: number): number
	return a + (b - a) * t
end

function MathUtil.invLerp(a: number, b: number, x: number): number
	if a == b then
		return 0
	end
	return (x - a) / (b - a)
end

-- Linear remap with clamping to the output range.
function MathUtil.remap(x: number, inA: number, inB: number, outA: number, outB: number): number
	local t = MathUtil.clamp(MathUtil.invLerp(inA, inB, x), 0, 1)
	return outA + (outB - outA) * t
end

function MathUtil.smoothstep(edge0: number, edge1: number, x: number): number
	local t = MathUtil.clamp((x - edge0) / (edge1 - edge0), 0, 1)
	return t * t * (3 - 2 * t)
end

-- Frame-rate independent exponential approach: returns the new value after dt
-- seconds when chasing `target` with time constant `tau` seconds.
function MathUtil.expApproach(current: number, target: number, tau: number, dt: number): number
	if tau <= 0 then
		return target
	end
	return target + (current - target) * math.exp(-dt / tau)
end

-- Move `current` toward `target` by at most `maxDelta`.
function MathUtil.moveToward(current: number, target: number, maxDelta: number): number
	local delta = target - current
	if math.abs(delta) <= maxDelta then
		return target
	end
	return current + math.sign(delta) * maxDelta
end

function MathUtil.isFinite(x: any): boolean
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

-- Piecewise-linear lookup in an ascending axis. Values outside the axis clamp.
function MathUtil.interp1(axis: { number }, values: { number }, x: number): number
	local n = #axis
	if x <= axis[1] then
		return values[1]
	elseif x >= axis[n] then
		return values[n]
	end
	-- Binary search for the bracketing interval.
	local lo, hi = 1, n
	while hi - lo > 1 do
		local mid = (lo + hi) // 2
		if axis[mid] <= x then
			lo = mid
		else
			hi = mid
		end
	end
	local t = (x - axis[lo]) / (axis[hi] - axis[lo])
	return values[lo] + (values[hi] - values[lo]) * t
end

-- Returns lower index and fraction for an ascending axis (clamped).
function MathUtil.axisPosition(axis: { number }, x: number): (number, number)
	local n = #axis
	if x <= axis[1] then
		return 1, 0
	elseif x >= axis[n] then
		return n - 1, 1
	end
	local lo, hi = 1, n
	while hi - lo > 1 do
		local mid = (lo + hi) // 2
		if axis[mid] <= x then
			lo = mid
		else
			hi = mid
		end
	end
	return lo, (x - axis[lo]) / (axis[hi] - axis[lo])
end

-- Bilinear lookup in a table stored row-major: cells[row][col] where rows follow
-- `rowAxis` (load) and cols follow `colAxis` (rpm).
function MathUtil.bilinear(
	rowAxis: { number },
	colAxis: { number },
	cells: { { number } },
	row: number,
	col: number
): number
	local r, rt = MathUtil.axisPosition(rowAxis, row)
	local c, ct = MathUtil.axisPosition(colAxis, col)
	local a = cells[r][c]
	local b = cells[r][c + 1]
	local d = cells[r + 1][c]
	local e = cells[r + 1][c + 1]
	local top = a + (b - a) * ct
	local bottom = d + (e - d) * ct
	return top + (bottom - top) * rt
end

function MathUtil.round(x: number, step: number?): number
	local s = step or 1
	return math.floor(x / s + 0.5) * s
end

function MathUtil.sum(list: { number }): number
	local total = 0
	for _, v in list do
		total += v
	end
	return total
end

return MathUtil
