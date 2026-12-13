--!strict
-- Display formatting with the player's unit setting ("Metric" or
-- "Imperial"). Power is always shown in horsepower (hp = lb-ft x RPM / 5252)
-- with kW alongside in metric.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Units = require(Shared.Engine.Units)
local Format = require(Shared.Util.Format)

local Fmt = {}

local function finite(n: any): number
	if type(n) ~= "number" or n ~= n or n == math.huge or n == -math.huge then
		return 0
	end
	return n
end

Fmt.money = function(n: number): string
	return Format.money(finite(n))
end

Fmt.thousands = function(n: number): string
	return Format.thousands(finite(n))
end

Fmt.duration = function(seconds: number): string
	return Format.duration(finite(seconds))
end

function Fmt.rpm(rpm: number): string
	return Format.thousands(finite(rpm)) .. " RPM"
end

function Fmt.power(hp: number, units: string?): string
	hp = finite(hp)
	if units == "Imperial" then
		return string.format("%.1f hp", hp)
	end
	return string.format("%.1f hp (%.0f kW)", hp, hp / Units.KW_TO_HP)
end

function Fmt.torque(nm: number, units: string?): string
	nm = finite(nm)
	if units == "Imperial" then
		return string.format("%.0f lb-ft", Units.lbft(nm))
	end
	return string.format("%.0f Nm", nm)
end

-- Torque value in the display unit (for graphs).
function Fmt.torqueValue(nm: number, units: string?): number
	return if units == "Imperial" then Units.lbft(finite(nm)) else finite(nm)
end

function Fmt.torqueUnit(units: string?): string
	return if units == "Imperial" then "lb-ft" else "Nm"
end

function Fmt.temp(c: number, units: string?): string
	c = finite(c)
	if units == "Imperial" then
		return string.format("%.0f °F", c * 9 / 5 + 32)
	end
	return string.format("%.0f °C", c)
end

-- Gauge pressure (kPa above atmospheric).
function Fmt.boost(kpa: number, units: string?): string
	kpa = finite(kpa)
	if units == "Imperial" then
		return string.format("%.1f psi", kpa * Units.KPA_TO_PSI)
	end
	return string.format("%.2f bar", kpa * Units.KPA_TO_BAR)
end

function Fmt.pressureBar(bar: number, units: string?): string
	bar = finite(bar)
	if units == "Imperial" then
		return string.format("%.0f psi", bar * 100 * Units.KPA_TO_PSI)
	end
	return string.format("%.1f bar", bar)
end

-- Lambda with the gasoline AFR equivalent.
function Fmt.lambda(lambda: number, diesel: boolean?): string
	lambda = finite(lambda)
	if diesel then
		return string.format("λ %.2f", lambda)
	end
	return string.format("λ %.2f (%.1f:1)", lambda, lambda * 14.7)
end

function Fmt.percent(f: number, decimals: number?): string
	return string.format("%." .. (decimals or 0) .. "f%%", finite(f) * 100)
end

function Fmt.signed(n: number, decimals: number?): string
	return Format.signed(finite(n), decimals)
end

function Fmt.displacement(litres: number): string
	return string.format("%.1f L", finite(litres))
end

return Fmt
