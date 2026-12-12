--!strict
-- Packs engine snapshots into a compact buffer for the unreliable state
-- stream (about 40 bytes per engine instead of a Luau table).

local StateCodec = {}

-- name, scale (stored = value * scale + offset as u16), offset
local FIELDS: { { any } } = {
	{ "rpm", 4, 0 }, -- 0..16383 RPM at 0.25 RPM
	{ "throttle", 60000, 0 },
	{ "map", 100, 0 }, -- kPa abs, 0..655
	{ "boostTarget", 100, 20000 }, -- kPa gauge, -200..455
	{ "torque", 10, 30000 }, -- Nm, -3000..3553
	{ "lambda", 10000, 0 }, -- 0..6.5
	{ "timing", 100, 10000 }, -- deg, -100..555
	{ "knock", 10000, 0 },
	{ "knockRetard", 1000, 0 },
	{ "egt", 40, 2000 }, -- C, -50..1588
	{ "coolant", 200, 10000 }, -- C, -50..277
	{ "oil", 200, 10000 },
	{ "oilPressure", 5000, 0 }, -- bar, 0..13
	{ "chargeTemp", 200, 10000 },
	{ "turboSpeed", 30000, 0 },
	{ "surge", 60000, 0 },
	{ "cutFraction", 60000, 0 },
	{ "injectorDuty", 30000, 0 },
	{ "fan", 60000, 0 },
	{ "loadFraction", 30000, 0 },
}
StateCodec.FIELDS = FIELDS

local FLAG_RUNNING = 1
local FLAG_CRANKING = 2
local FLAG_LIMITER = 4
local FLAG_LAUNCH = 8
local FLAG_FAILED = 16
local FLAG_TURBO = 32

local HEADER = 8 + 1 -- userId f64, flags u8
local PER_TURBO = 2 -- u16 speed
local TURBO_EXTRA = 1 + 2 + 2 -- count u8, wastegate u16, bov u16

local function sizeOf(snap: any): number
	local size = HEADER + #FIELDS * 2
	if snap.turbos then
		size += TURBO_EXTRA + #snap.turbos * PER_TURBO
	end
	return size
end

local function q(value: any, scale: number, offset: number): number
	if type(value) ~= "number" or value ~= value then
		return offset
	end
	local stored = math.floor(value * scale + offset + 0.5)
	if stored < 0 then
		return 0
	elseif stored > 65535 then
		return 65535
	end
	return stored
end

-- entries: { { userId: number, snap: table } }
function StateCodec.encode(entries: { { userId: number, snap: any } }): buffer
	local total = 1
	for _, entry in entries do
		total += sizeOf(entry.snap)
	end
	local b = buffer.create(total)
	buffer.writeu8(b, 0, #entries)
	local offset = 1
	for _, entry in entries do
		local snap = entry.snap
		buffer.writef64(b, offset, entry.userId)
		local flags = 0
		if snap.running then
			flags += FLAG_RUNNING
		end
		if snap.cranking then
			flags += FLAG_CRANKING
		end
		if snap.limiter then
			flags += FLAG_LIMITER
		end
		if snap.launch then
			flags += FLAG_LAUNCH
		end
		if snap.failed then
			flags += FLAG_FAILED
		end
		if snap.turbos then
			flags += FLAG_TURBO
		end
		buffer.writeu8(b, offset + 8, flags)
		offset += HEADER
		for _, field in FIELDS do
			buffer.writeu16(b, offset, q(snap[field[1]], field[2], field[3]))
			offset += 2
		end
		if snap.turbos then
			buffer.writeu8(b, offset, #snap.turbos)
			buffer.writeu16(b, offset + 1, q(snap.wastegate, 60000, 0))
			buffer.writeu16(b, offset + 3, q(snap.bov, 60000, 0))
			offset += TURBO_EXTRA
			for _, speed in snap.turbos do
				buffer.writeu16(b, offset, q(speed, 50000, 0))
				offset += PER_TURBO
			end
		end
	end
	return b
end

-- Defensive decode: returns nil on any malformed input.
function StateCodec.decode(b: any): { { userId: number, snap: any } }?
	if typeof(b) ~= "buffer" then
		return nil
	end
	local len = buffer.len(b)
	if len < 1 then
		return nil
	end
	local ok, result = pcall(function()
		local count = buffer.readu8(b, 0)
		local offset = 1
		local out = {}
		for _ = 1, count do
			local userId = buffer.readf64(b, offset)
			local flags = buffer.readu8(b, offset + 8)
			offset += HEADER
			local snap: { [string]: any } = {
				running = bit32.btest(flags, FLAG_RUNNING),
				cranking = bit32.btest(flags, FLAG_CRANKING),
				limiter = bit32.btest(flags, FLAG_LIMITER),
				launch = bit32.btest(flags, FLAG_LAUNCH),
				failed = bit32.btest(flags, FLAG_FAILED),
			}
			for _, field in FIELDS do
				snap[field[1]] = (buffer.readu16(b, offset) - field[3]) / field[2]
				offset += 2
			end
			snap.boost = snap.map - 101.325
			if bit32.btest(flags, FLAG_TURBO) then
				local n = buffer.readu8(b, offset)
				snap.wastegate = buffer.readu16(b, offset + 1) / 60000
				snap.bov = buffer.readu16(b, offset + 3) / 60000
				offset += TURBO_EXTRA
				local speeds = {}
				for i = 1, math.min(n, 4) do
					speeds[i] = buffer.readu16(b, offset) / 50000
					offset += PER_TURBO
				end
				snap.turbos = speeds
			end
			table.insert(out, { userId = userId, snap = snap })
		end
		return out
	end)
	if ok then
		return result
	end
	return nil
end

return StateCodec
