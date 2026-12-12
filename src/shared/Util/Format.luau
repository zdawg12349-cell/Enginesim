--!strict
-- Display formatting helpers (UI only; never used for simulation maths).

local Format = {}

function Format.thousands(n: number): string
	local negative = n < 0
	local s = tostring(math.floor(math.abs(n) + 0.5))
	local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	if out:sub(1, 1) == "," then
		out = out:sub(2)
	end
	return (negative and "-" or "") .. out
end

function Format.money(n: number): string
	return "$" .. Format.thousands(n)
end

function Format.fixed(n: number, decimals: number): string
	return string.format("%." .. decimals .. "f", n)
end

function Format.duration(seconds: number): string
	seconds = math.max(0, math.floor(seconds))
	local h = seconds // 3600
	local m = (seconds % 3600) // 60
	local s = seconds % 60
	if h > 0 then
		return string.format("%dh %02dm", h, m)
	elseif m > 0 then
		return string.format("%dm %02ds", m, s)
	end
	return string.format("%ds", s)
end

function Format.signed(n: number, decimals: number?): string
	local d = decimals or 0
	local text = string.format("%." .. d .. "f", n)
	if n > 0 then
		return "+" .. text
	end
	return text
end

return Format
