--!strict
-- Line graph drawn with frames (dyno power/torque/boost curves). Series can
-- use a left or right axis. Redraws when its size changes.

local Theme = require(script.Parent.Theme)
local Kit = require(script.Parent.Kit)

local Graph = {}

local colors = Theme.colors

export type Series = {
	points: { { number } }, -- { x, y }
	color: Color3,
	axis: string?, -- "left" (default) or "right"
	thickness: number?,
	transparency: number?,
	label: string?,
}

-- Rounded tick step and ticks covering [min, max] with about `count` steps.
function Graph.ticks(min: number, max: number, count: number): { number }
	if not (max > min) then
		return { min }
	end
	local raw = (max - min) / math.max(count, 1)
	local magnitude = 10 ^ math.floor(math.log10(raw))
	local step = magnitude
	for _, m in { 1, 2, 2.5, 5, 10 } do
		if m * magnitude >= raw then
			step = m * magnitude
			break
		end
	end
	local out = {}
	local v = math.ceil(min / step - 1e-9) * step
	while v <= max + 1e-9 do
		table.insert(out, v)
		v += step
	end
	return out
end

-- A "nice" upper bound for a data maximum.
function Graph.niceMax(value: number): number
	if not (value > 0) then
		return 1
	end
	local magnitude = 10 ^ math.floor(math.log10(value))
	for _, m in { 1, 1.2, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10 } do
		if m * magnitude >= value * 1.05 then
			return m * magnitude
		end
	end
	return 10 * magnitude
end

-- Pixel geometry of a segment: centre, length and rotation in degrees.
function Graph.segment(x1: number, y1: number, x2: number, y2: number): (number, number, number, number)
	local dx, dy = x2 - x1, y2 - y1
	local length = math.sqrt(dx * dx + dy * dy)
	local angle = math.deg(math.atan2(dy, dx))
	return (x1 + x2) / 2, (y1 + y2) / 2, length, angle
end

export type Options = {
	height: number?,
	xLabel: string?,
	leftLabel: string?,
	rightLabel: string?,
}

function Graph.new(options: Options?)
	local opts: Options = options or ({} :: Options)
	local frame = Kit.new("Frame", {
		Name = "Graph",
		BackgroundColor3 = colors.background,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, opts.height or 220),
		ClipsDescendants = true,
	}, { Kit.corner(6) })
	local plot = Kit.new("Frame", {
		Name = "Plot",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 44, 0, 10),
		Size = UDim2.new(1, -88, 1, -34),
		Parent = frame,
	})
	local grid = Kit.new("Folder", { Name = "Grid", Parent = frame })
	local lines = Kit.new("Folder", { Name = "Lines", Parent = plot })

	local self = {
		frame = frame,
		plot = plot,
		series = {} :: { Series },
		xRange = { 0, 1 },
		leftMax = 1,
		rightMax = 0,
		xLabel = opts.xLabel or "",
		leftLabel = opts.leftLabel or "",
		rightLabel = opts.rightLabel or "",
		segments = 0,
	}

	local function size(): (number, number)
		local ok, s = pcall(function()
			return plot.AbsoluteSize
		end)
		if ok and s and s.X > 4 and s.Y > 4 then
			return s.X, s.Y
		end
		return 380, 186 -- before the first layout (and in tests)
	end

	local function axisLabel(text: string, x: UDim, y: UDim, align: Enum.TextXAlignment, color: Color3)
		Kit.label(text, {
			Position = UDim2.new(x, y),
			Size = UDim2.new(0, 40, 0, 14),
			AutomaticSize = Enum.AutomaticSize.None,
			TextSize = 11,
			TextColor3 = color,
			TextXAlignment = align,
			Parent = grid,
		})
	end

	function self.redraw()
		Kit.clear(grid)
		lines:ClearAllChildren()
		local width, height = size()
		local x0, x1 = self.xRange[1], self.xRange[2]
		local xSpan = math.max(x1 - x0, 1e-9)
		-- Grid and labels.
		for _, tick in Graph.ticks(x0, x1, 6) do
			local px = (tick - x0) / xSpan
			Kit.new("Frame", {
				BackgroundColor3 = colors.stroke,
				BackgroundTransparency = 0.6,
				BorderSizePixel = 0,
				Position = UDim2.new(px, 0, 0, 0),
				Size = UDim2.new(0, 1, 1, 0),
				Parent = lines,
			})
			axisLabel(
				if tick >= 1000 then string.format("%.1fk", tick / 1000) else tostring(math.floor(tick)),
				UDim.new(0, 44 + px * width - 20),
				UDim.new(1, -22),
				Enum.TextXAlignment.Center,
				colors.muted
			)
		end
		for _, tick in Graph.ticks(0, self.leftMax, 4) do
			local py = 1 - tick / math.max(self.leftMax, 1e-9)
			Kit.new("Frame", {
				BackgroundColor3 = colors.stroke,
				BackgroundTransparency = 0.6,
				BorderSizePixel = 0,
				Position = UDim2.new(0, 0, py, 0),
				Size = UDim2.new(1, 0, 0, 1),
				Parent = lines,
			})
			axisLabel(
				tostring(math.floor(tick + 0.5)),
				UDim.new(0, 0),
				UDim.new(0, 10 + py * height - 7),
				Enum.TextXAlignment.Right,
				colors.power
			)
		end
		if self.rightMax > 0 then
			for _, tick in Graph.ticks(0, self.rightMax, 4) do
				local py = 1 - tick / self.rightMax
				axisLabel(
					tostring(math.floor(tick + 0.5)),
					UDim.new(1, -40),
					UDim.new(0, 10 + py * height - 7),
					Enum.TextXAlignment.Left,
					colors.torque
				)
			end
		end
		axisLabel(self.leftLabel, UDim.new(0, 2), UDim.new(0, 0), Enum.TextXAlignment.Left, colors.power)
		axisLabel(self.rightLabel, UDim.new(1, -42), UDim.new(0, 0), Enum.TextXAlignment.Right, colors.torque)
		axisLabel(self.xLabel, UDim.new(0.5, -20), UDim.new(1, -12), Enum.TextXAlignment.Center, colors.faint)

		-- Curves.
		local count = 0
		for _, series in self.series do
			local yMax = if series.axis == "right" then self.rightMax else self.leftMax
			if yMax <= 0 then
				continue
			end
			local last: { number }? = nil
			for _, point in series.points do
				local px = (point[1] - x0) / xSpan * width
				local py = (1 - math.clamp(point[2] / yMax, 0, 1)) * height
				if last then
					local cx, cy, length, angle = Graph.segment(last[1], last[2], px, py)
					if length > 0.5 then
						Kit.new("Frame", {
							BackgroundColor3 = series.color,
							BackgroundTransparency = series.transparency or 0,
							BorderSizePixel = 0,
							AnchorPoint = Vector2.new(0.5, 0.5),
							Position = UDim2.new(0, cx, 0, cy),
							Size = UDim2.new(0, length + 1, 0, series.thickness or 2),
							Rotation = angle,
							Parent = lines,
						})
						count += 1
					end
				end
				last = { px, py }
			end
		end
		self.segments = count
	end

	-- Replaces the curves; xRange and axis maxima are chosen by the caller.
	function self.set(series: { Series }, xRange: { number }, leftMax: number, rightMax: number?)
		self.series = series
		self.xRange = xRange
		self.leftMax = math.max(leftMax, 1e-6)
		self.rightMax = rightMax or 0
		self.redraw()
	end

	function self.setLabels(xLabel: string, leftLabel: string, rightLabel: string)
		self.xLabel = xLabel
		self.leftLabel = leftLabel
		self.rightLabel = rightLabel
	end

	Kit.onChanged(plot, "AbsoluteSize", function()
		self.redraw()
	end)
	return self
end

export type Graph = typeof(Graph.new())

return Graph
