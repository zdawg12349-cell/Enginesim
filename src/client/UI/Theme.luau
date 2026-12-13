--!strict
-- Visual constants of the interface: a dark workshop palette with an
-- orange accent, status colours and type sizes.

local Theme = {}

Theme.colors = {
	background = Color3.fromRGB(16, 18, 22),
	panel = Color3.fromRGB(24, 27, 33),
	raised = Color3.fromRGB(33, 37, 45),
	hover = Color3.fromRGB(43, 48, 58),
	stroke = Color3.fromRGB(56, 62, 74),
	text = Color3.fromRGB(234, 236, 240),
	muted = Color3.fromRGB(150, 157, 168),
	faint = Color3.fromRGB(98, 105, 117),
	accent = Color3.fromRGB(255, 138, 31),
	accentDark = Color3.fromRGB(184, 92, 12),
	good = Color3.fromRGB(60, 207, 122),
	warn = Color3.fromRGB(242, 178, 51),
	danger = Color3.fromRGB(239, 77, 77),
	info = Color3.fromRGB(77, 163, 255),
	torque = Color3.fromRGB(77, 163, 255),
	power = Color3.fromRGB(255, 138, 31),
	boost = Color3.fromRGB(160, 120, 255),
	previous = Color3.fromRGB(120, 126, 136),
}

Theme.status = {
	Installed = Theme.colors.good,
	Ready = Theme.colors.info,
	Blocked = Theme.colors.faint,
	Missing = Theme.colors.warn,
	NotRequired = Theme.colors.faint,
	Incompatible = Theme.colors.danger,
	Danger = Theme.colors.danger,
	Warning = Theme.colors.warn,
	Info = Theme.colors.info,
	Error = Theme.colors.danger,
	Money = Theme.colors.good,
	Purchase = Theme.colors.good,
	Achievement = Theme.colors.accent,
	Challenge = Theme.colors.accent,
	Failure = Theme.colors.danger,
}

Theme.font = Font.new("rbxasset://fonts/families/GothamSSm.json", Enum.FontWeight.Regular)
Theme.fontMedium = Font.new("rbxasset://fonts/families/GothamSSm.json", Enum.FontWeight.Medium)
Theme.fontBold = Font.new("rbxasset://fonts/families/GothamSSm.json", Enum.FontWeight.Bold)
Theme.fontMono = Font.new("rbxasset://fonts/families/RobotoMono.json", Enum.FontWeight.Regular)

Theme.text = { small = 12, body = 14, label = 15, title = 18, heading = 22, big = 30 }
Theme.radius = 8
Theme.gap = 8
Theme.rowHeight = 34
Theme.panelWidth = 460

function Theme.statusColor(status: string?): Color3
	return status and Theme.status[status] or Theme.colors.muted
end

-- Green -> amber -> red for a 0..1 health value.
function Theme.healthColor(health: number): Color3
	if health >= 0.7 then
		return Theme.colors.good
	elseif health >= 0.35 then
		return Theme.colors.warn
	end
	return Theme.colors.danger
end

return Theme
